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
    rm -f "$out"/{console,storage,display,board}.json
    rmdir "$out"
}
trap cleanup_board_sequence EXIT
function board_field() { plutil -extract "$2" raw -o - "$out/$1.json"; }
function compare_board_field() {
    plutil -extract "$1" xml1 -o - "$out/board.json" | cmp - <(plutil -extract "$3" xml1 -o - "$out/$2.json")
}

"$lab" smoke "$inputs" > "$out/console.json"
"$lab" storage-queues "$inputs" > "$out/storage.json"
[[ $(board_field console console) == DITT && $(board_field storage console) == DITTN ]]
(( $(board_field console irqCount) == 1 && $(board_field storage irqCount) == 9 ))
(( $(board_field storage storage.queues.requestDW11) == 0x10003 ))
(( $(board_field storage storage.queues.setDW0) == 0 && $(board_field storage storage.queues.getDW0) == 0 ))
for mode frames option in dcp-frames 2 --display-stream dcp-frames 3 --display-modes dcp-frames-metal 84 --display-modes; do
    args=("$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames"
          "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm)
    if (( frames != 2 )); then args+=(--frame-compute); fi
    "$lab" "${args[@]}" > "$out/display.json"
    "$lab" "${args[@]}" --storage-queues > "$out/board.json"
    display=$(board_field display guest.console)
    [[ $display == DITTGRP* && $(board_field board guest.console) == DITTN${display#DITT} ]]
    (( $(board_field board guest.timerCount) == 2 && $(board_field board guest.displaySwap.id) == frames ))
    for field in irqCount mmio; do
        (( $(board_field board guest.$field) == $(board_field storage $field) + $(board_field display guest.$field) - $(board_field console $field) ))
    done
    compare_board_field guest.storage storage storage
    for field in guest.event guest.displaySwap guest.completion guest.graphicsCompletion guest.computeSubmissions \
                 frameChanges bufferVisits surfaceChecks maxReferenceError liveDisplay; do
        compare_board_field "$field" display "$field"
    done
    (( $(board_field board frameChanges) == frames - 1 && $(board_field board liveDisplay.checkedBytes) == 10183680 * frames ))
    if [[ $option == --display-modes ]]; then
        (( $(board_field board liveDisplay.finalModes.sequence) == 8 + 3 * frames ))
    fi
    print "Verified ANS2 queue negotiation and $frames G14P/DCP swaps on one AP ($mode)"
done

for mode flags in frames "--storage-queues" dcp-frames "--storage-queues" \
        dcp-frames "--storage-queues --display-modes --storage-queues"; do
    if "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" 2 ${=flags} >/dev/null 2>&1; then
        print -u2 "Unexpected success for $mode $flags"
        exit 1
    fi
done
