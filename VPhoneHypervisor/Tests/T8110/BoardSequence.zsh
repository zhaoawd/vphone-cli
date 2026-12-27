#!/bin/zsh
set -euo pipefail

# One synthetic EL1 program, one AIC and one bus. Compare it with both
# standalone controls, including the UART and timer traffic common to each.
lab=${1:a}
inputs=${2:a}
shaders=${3:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-board.XXXXXXXX")
function cleanup_board_sequence() {
    rm -f "$out"/{console,storage,staged,display,board}.json
    rmdir "$out"
}
trap cleanup_board_sequence EXIT
function board_field() { plutil -extract "$2" raw -o - "$out/$1.json"; }
function compare_board_field() {
    plutil -extract "$1" xml1 -o - "$out/board.json" | cmp - <(plutil -extract "$3" xml1 -o - "$out/$2.json")
}

"$lab" smoke "$inputs" > "$out/console.json"
"$lab" storage-queues "$inputs" > "$out/storage.json"
"$lab" storage-stage "$inputs" > "$out/staged.json"
[[ $(board_field console console) == DITT && $(board_field storage console) == DITTN ]]
(( $(board_field console irqCount) == 1 && $(board_field storage irqCount) == 9 ))
(( $(board_field storage storage.queues.requestDW11) == 0x10003 ))
(( $(board_field storage storage.queues.setDW0) == 0 && $(board_field storage storage.queues.getDW0) == 0 ))
for mode frames option source in dcp-frames 2 --display-stream storage dcp-frames 3 --display-modes storage \
        dcp-frames-metal 84 --display-modes storage dcp-frames 8 --display-stream staged dcp-frames-metal 83 --display-modes staged \
        dcp-frames 3 --display-resume staged dcp-frames-metal 82 --display-resume staged; do
    args=("$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames"
          "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm)
    if (( frames != 2 )); then args+=(--frame-compute); fi
    "$lab" "${args[@]}" > "$out/display.json"
    storage_option=--storage-queues
    if [[ $source == staged ]]; then storage_option=--storage-stage; fi
    "$lab" "${args[@]}" "$storage_option" > "$out/board.json"
    display=$(board_field display guest.console)
    [[ $display == DITTGRP* && $(board_field board guest.console) == "$(board_field "$source" console)${display#DITT}" ]]
    (( $(board_field board guest.timerCount) == 2 && $(board_field board guest.displaySwap.id) == frames ))
    for field in irqCount mmio; do
        (( $(board_field board guest.$field) == $(board_field "$source" $field) + $(board_field display guest.$field) - $(board_field console $field) ))
    done
    compare_board_field guest.storage storage storage
    if [[ $source == staged ]]; then
        for field in checkedBytes checkedRegions comparedTreeBytes; do
            compare_board_field "guest.$field" staged "$field"
        done
        (( $(board_field board guest.comparedTreeBytes) == $(board_field storage storage.blocks) * 4096 ))
    elif plutil -extract guest.comparedTreeBytes raw -o - "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected stage comparison in ANS control"
        exit 1
    fi
    for field in guest.event guest.displaySwap guest.completion guest.graphicsCompletion guest.computeSubmissions \
                 frameChanges bufferVisits surfaceChecks maxReferenceError liveDisplay; do
        compare_board_field "$field" display "$field"
    done
    (( $(board_field board frameChanges) == frames - 1 && $(board_field board liveDisplay.checkedBytes) == 10183680 * frames ))
    if [[ $option == --display-resume ]]; then
        first=liveDisplay.replies.2.pairModes
        last=liveDisplay.finalModes
        (( $(board_field board liveDisplay.replies.1.sequence) == 11 && $(board_field board $first.sequence) == 14 ))
        (( $(board_field board $first.txCursor) == 2176 && $(board_field board $first.rxCursor) == 1600 ))
        (( $(board_field board liveDisplay.replies.2.sequence) == 17 && $(board_field board $last.sequence) == 11 + 3 * frames ))
        for field in hpd timing color; do compare_board_field "$first.$field" board "$last.$field"; done
        if (( frames == 82 )); then
            (( $(board_field board $last.txCursor) == 256 && $(board_field board $last.rxCursor) == 6272 ))
            (( $(board_field board $last.txWraps) == 3 && $(board_field board $last.rxWraps) == 1 ))
        fi
    elif [[ $option == --display-modes ]]; then
        (( $(board_field board liveDisplay.finalModes.sequence) == 8 + 3 * frames ))
    fi
    print "Verified $storage_option and $frames G14P/DCP swaps on one AP ($mode)"
done

for mode flags in frames "--storage-queues" dcp-frames "--storage-queues" \
        frames "--display-resume" dcp-frames "--display-resume" \
        frames "--storage-stage" dcp-frames "--storage-stage" dcp-frames "--storage-stage --display-modes --storage-stage" \
        dcp-frames "--storage-queues --display-modes --storage-stage" dcp-frames "--storage-stage --display-stream --storage-queues" \
        dcp-frames "--storage-queues --display-modes --storage-queues"; do
    if "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" 2 ${=flags} >/dev/null 2>&1; then
        print -u2 "Unexpected success for $mode $flags"
        exit 1
    fi
done
