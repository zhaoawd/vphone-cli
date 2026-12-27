#!/bin/zsh
set -euo pipefail

# Compare the synthetic AP with the standalone controls, including
# shared UART and timer traffic and the optional second SMP program.
lab=${1:a}
inputs=${2:a}
shaders=${3:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-board.XXXXXXXX")
function cleanup_board_sequence() {
    rm -f "$out"/{console,storage,staged,smp,reopen,ap,handoff,batch,tree,wrap,route,display,board}.json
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
"$lab" storage-smp "$inputs" > "$out/smp.json"
"$lab" storage-smp-reopen "$inputs" > "$out/reopen.json"
"$lab" ap-readback "$inputs" > "$out/ap.json"
"$lab" storage-handoff "$inputs" > "$out/handoff.json"
"$lab" storage-batch "$inputs" > "$out/batch.json"
"$lab" storage-tree "$inputs" > "$out/tree.json"
"$lab" storage-wrap "$inputs" > "$out/wrap.json"
"$lab" storage-route "$inputs" > "$out/route.json"
[[ $(board_field console console) == DITT && $(board_field storage console) == DITTN ]]
(( $(board_field console irqCount) == 1 && $(board_field storage irqCount) == 9 ))
(( $(board_field storage storage.queues.requestDW11) == 0x10003 ))
(( $(board_field storage storage.queues.setDW0) == 0 && $(board_field storage storage.queues.getDW0) == 0 ))
for mode frames option source in dcp-frames 2 --display-stream storage dcp-frames 3 --display-modes storage \
        dcp-frames-metal 84 --display-modes storage dcp-frames 8 --display-stream staged dcp-frames-metal 83 --display-modes staged \
        dcp-frames 3 --display-resume staged dcp-frames-metal 82 --display-resume staged \
        dcp-frames 2 --display-stream smp dcp-frames 3 --display-modes smp dcp-frames-metal 82 --display-resume smp \
        dcp-frames 2 --display-stream reopen dcp-frames 3 --display-modes reopen dcp-frames-metal 82 --display-resume reopen \
        dcp-frames 2 --display-stream handoff dcp-frames 3 --display-modes handoff dcp-frames-metal 82 --display-resume handoff \
        dcp-frames 2 --display-stream batch dcp-frames 3 --display-modes batch dcp-frames-metal 82 --display-resume batch \
        dcp-frames 2 --display-stream tree dcp-frames 3 --display-modes tree dcp-frames-metal 82 --display-resume tree \
        dcp-frames 2 --display-off tree dcp-frames 3 --display-off tree dcp-frames 4 --display-off tree \
        dcp-frames-metal 60 --display-off tree dcp-frames-metal 83 --display-off tree dcp-frames-metal 250 --display-off tree \
        dcp-frames 2 --display-stream wrap dcp-frames 3 --display-modes wrap dcp-frames-metal 82 --display-resume wrap \
        dcp-frames-metal 83 --display-off wrap \
        dcp-frames 2 --display-stream route dcp-frames 3 --display-modes route dcp-frames-metal 82 --display-resume route \
        dcp-frames-metal 83 --display-off route; do
    args=("$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames"
          "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm)
    if (( frames != 2 )); then args+=(--frame-compute); fi
    "$lab" "${args[@]}" > "$out/display.json"
    case $source in
        storage) storage_option=--storage-queues ;;
        staged) storage_option=--storage-stage ;;
        reopen) storage_option=--storage-smp-reopen ;;
        smp|handoff|batch|tree|wrap|route) storage_option=--storage-$source ;;
        *) print -u2 "Missing storage control for $source"; exit 1 ;;
    esac
    "$lab" "${args[@]}" "$storage_option" > "$out/board.json"
    display=$(board_field display guest.console)
    [[ $display == DITTGRP* && $(board_field board guest.console) == "$(board_field "$source" console)${display#DITT}" ]]
    (( $(board_field board guest.timerCount) == 2 && $(board_field board guest.displaySwap.id) == frames ))
    for field in irqCount mmio; do
        (( $(board_field board guest.$field) == $(board_field "$source" $field) + $(board_field display guest.$field) - $(board_field console $field) ))
    done
    compare_board_field guest.storage "$source" storage
    if [[ $source == route ]]; then
        compare_board_field guest.ansRoute route ansRoute
        compare_board_field guest.storage wrap storage
        (( $(board_field board guest.ansRoute.irq) + 65536 == $(board_field wrap event) ))
    elif plutil -extract guest.ansRoute xml1 -o - "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected ANS interrupt route in $source control"
        exit 1
    fi
    if [[ $source == (tree|wrap|route) ]]; then
        compare_board_field guest.treeCheck tree treeCheck
        if [[ $source == tree ]]; then
            compare_board_field guest.storage batch storage
        else
            compare_board_field guest.storage.wrap.batch.tags tree storage.batch.tags
            compare_board_field guest.storage.wrap.batch.invalidations tree storage.batch.invalidations
        fi
    elif plutil -extract guest.treeCheck xml1 -o - "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected DeviceTree walk in $source control"
        exit 1
    fi
    if [[ $source == (handoff|batch|tree|wrap|route) ]]; then
        for field in checkedBytes checkedRegions handoff; do
            compare_board_field "guest.$field" ap "$field"
        done
        (( $(board_field board guest.comparedTreeBytes) == $(board_field handoff storage.blocks) * 4096 ))
    elif [[ $source != storage ]]; then
        for field in checkedBytes checkedRegions comparedTreeBytes; do
            compare_board_field "guest.$field" staged "$field"
        done
        (( $(board_field board guest.comparedTreeBytes) == $(board_field storage storage.blocks) * 4096 ))
    elif plutil -extract guest.comparedTreeBytes raw -o - "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected stage comparison in ANS control"
        exit 1
    fi
    if [[ $source != (handoff|batch|tree|wrap|route) ]] && plutil -extract guest.handoff xml1 -o - "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected AP handoff in $source control"
        exit 1
    fi
    if [[ $source == (smp|reopen|handoff|batch|tree|wrap|route) ]]; then
        (( $(board_field board guest.cluster.cores) == 6 && $(board_field board guest.cluster.acknowledged) == 192 ))
        for field in profile maxVCPUs rounds local global acknowledged; do
            compare_board_field "guest.cluster.$field" smp "cluster.$field"
        done
        for ((i=0;i<6;i++)); do
            for field in id mpidr received value storageBlocks; do
                compare_board_field "guest.cluster.cores.$i.$field" smp "cluster.cores.$i.$field"
            done
        done
    elif plutil -extract guest.cluster xml1 -o - "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected SMP phase in $source control"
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
    if [[ $option == --display-off ]]; then
        last=liveDisplay.powerOff
        (( $(board_field board $last.sequence) == 7 + 3 * frames ))
        [[ $(board_field board $last.sleepTicks) == 1 ]]
        for field in offResult hpd.result hpd.timingCount hpd.colorCount; do
            [[ $(board_field board "$last.$field") == 0 ]]
        done
        [[ $(board_field board $last.hpd.connected) == false ]]
        if plutil -extract liveDisplay.finalModes xml1 -o - "$out/board.json" >/dev/null 2>&1; then
            print -u2 "Unexpected mode lists after shutdown"
            exit 1
        fi
        # Captured ring positions after the isolated power-off and HPD replies.
        case $frames in
            2) expected=(2048 1408 0 0) ;;
            3) expected=(2624 1664 0 0) ;;
            4) expected=(3200 1920 0 0) ;;
            60) expected=(3136 128 2 1) ;;
            83) expected=(256 5952 3 1) ;;
            250) expected=(15808 128 8 4) ;;
            *) print -u2 "Missing shutdown control for $frames swaps"; exit 1 ;;
        esac
        for field in txCursor rxCursor txWraps rxWraps; do
            [[ $(board_field board "$last.$field") == "$expected[1]" ]]
            shift expected
        done
    elif plutil -extract liveDisplay.powerOff xml1 -o - "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected power-off status with $option"
        exit 1
    fi
    print "Verified $storage_option and $frames G14P/DCP swaps in one AP VM ($mode)"
done

for mode flags in frames "--storage-queues" dcp-frames "--storage-queues" \
        frames "--storage-route" dcp-frames "--storage-route" dcp-frames "--storage-route --display-off --storage-wrap" \
        dcp-frames "--storage-route --display-modes --storage-route" dcp-frames "--storage-route-mailbox --display-stream" \
        frames "--storage-wrap" dcp-frames "--storage-wrap" dcp-frames "--storage-wrap --display-off --storage-tree" \
        dcp-frames "--storage-wrap --display-modes --storage-wrap" \
        frames "--display-off" dcp-frames "--display-off --display-off" dcp-frames "--display-off --display-resume" \
        dcp-frames "--display-stream --display-off" dcp-frames "--display-off --display-modes" \
        frames "--storage-tree" dcp-frames "--storage-tree" dcp-frames "--storage-tree --display-resume --storage-batch" \
        dcp-frames "--storage-tree --display-modes --storage-tree" \
        frames "--storage-batch" dcp-frames "--storage-batch" dcp-frames "--storage-batch --display-resume --storage-handoff" \
        dcp-frames "--storage-batch --display-modes --storage-batch" \
        frames "--storage-handoff" dcp-frames "--storage-handoff" dcp-frames "--storage-handoff-range --display-stream" \
        dcp-frames "--storage-handoff --display-resume --storage-smp-reopen" \
        dcp-frames "--storage-handoff --display-stream --storage-handoff" \
        frames "--storage-smp-reopen" dcp-frames "--storage-smp-reopen" \
        dcp-frames "--storage-smp-reopen --display-stream --storage-smp" \
        dcp-frames "--storage-smp-reopen --display-modes --storage-smp-reopen" \
        frames "--display-resume" dcp-frames "--display-resume" \
        frames "--storage-smp" dcp-frames "--storage-smp" dcp-frames "--storage-smp --display-stream --storage-smp" \
        dcp-frames "--storage-smp --display-modes --storage-stage" dcp-frames "--storage-queues --display-modes --storage-smp" \
        dcp-frames "--storage-stage-padding --display-stream" dcp-frames "--storage --display-stream" \
        frames "--storage-stage" dcp-frames "--storage-stage" dcp-frames "--storage-stage --display-modes --storage-stage" \
        dcp-frames "--storage-queues --display-modes --storage-stage" dcp-frames "--storage-stage --display-stream --storage-queues" \
        dcp-frames "--storage-queues --display-modes --storage-queues"; do
    if "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" 2 ${=flags} >/dev/null 2>&1; then
        print -u2 "Unexpected success for $mode $flags"
        exit 1
    fi
done
