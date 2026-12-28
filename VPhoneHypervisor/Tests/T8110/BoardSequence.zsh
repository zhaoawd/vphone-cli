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
    rm -f "$out"/{console,storage,staged,smp,reopen,ap,handoff,batch,tree,wrap,route,four-batches,display,board}.json \
          "$out"/rejected.{json,err} "$out"/redraw-*.json(N)
    rmdir "$out"
}
trap cleanup_board_sequence EXIT
function board_field() { plutil -extract "$2" raw -o - "$out/$1.json"; }
function compare_board_field() {
    plutil -extract "$1" xml1 -o - "$out/board.json" | cmp - <(plutil -extract "$3" xml1 -o - "$out/$2.json")
}
function check_board_wake() {
    local count=$1 wake=$2 key value
    local -a expected
    local header=$(((((3 * count + 9) & 255) << 8) | 2)) trailing=5445272
    # Compare with the isolated wake mode reports, including the RX
    # wrap at the power status and TX wrap during the list queries.
    case $count in
        2) expected=(2560 1856 0 0) ;;
        6) expected=(4864 2880 0 0); header=$((header | 0x41000000)); trailing=56 ;;
        83) expected=(768 6400 3 1) ;;
        186) expected=(11712 384 6 3) ;;
        250) expected=(128 576 9 4) ;;
        *) print -u2 "Missing wake control for $count swaps"; return 1 ;;
    esac
    [[ $(board_field board "$wake.result") == 0 && $(board_field board "$wake.hpdHeader") == "$header" ]]
    [[ $(board_field board "$wake.modes.sequence") == "$((11 + 3 * count))" ]]
    for key in txCursor rxCursor txWraps rxWraps; do
        [[ $(board_field board "$wake.modes.$key") == "$expected[1]" ]]
        shift expected
    done
    for key value in result 0 connected true timingCount 1 colorCount 1; do
        [[ $(board_field board "$wake.modes.hpd.$key") == "$value" ]]
    done
    for key value in valid 1 width 1080 height 2340 fpsRaw 3932160 word5 0; do
        [[ $(board_field board "$wake.modes.timing.$key") == "$value" && $(board_field board "bootTiming.$key") == "$value" ]]
    done
    [[ $(board_field board bootTiming.word4) == 0 && $(board_field board "$wake.modes.timing.word4") == "$trailing" ]]
    for key value in valid 1 colorimetry 1 eotf 1 encoding 2 bpp 32; do
        [[ $(board_field board "$wake.modes.color.$key") == "$value" && $(board_field board "$wake.initialColor.$key") == "$value" ]]
    done
    [[ $(board_field board "$wake.initialColor.word5") == 4294967295 && $(board_field board "$wake.modes.color.word5") == 0 ]]
    if plutil -type "$wake.modes.redrawHeader" "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected post-redraw header in the wake reply"
        return 1
    fi
}
function check_board_redraw() {
    local first=liveDisplay.replies.2 last=liveDisplay.replies.$((frames - 1)) key value
    local -a expected
    # The AP counts submitted frames. DCP skips ID 3 across power-off.
    for key value in id 3 swapID 4 sequence 21 txCursor 3264 rxCursor 2176 endResult 0; do
        [[ $(board_field board "$first.$key") == "$value" ]]
    done
    [[ $(board_field board "$first.first") == $(board_field board liveDisplay.replies.0.first) ]]
    [[ $(board_field board "$first.first") != $(board_field board liveDisplay.replies.1.first) ]]
    for key value in sequence 13 offResult 0 txCursor 2048 rxCursor 1408 txWraps 0 rxWraps 0 \
            sleepTicks 1 hpd.connected false hpd.result 0 hpd.timingCount 0 hpd.colorCount 0; do
        [[ $(board_field board "$first.redraw.powerOff.$key") == "$value" ]]
    done
    check_board_wake 2 "$first.redraw.wake"
    for key value in sequence 18 txCursor 2688 rxCursor 1920 txWraps 0 rxWraps 0 \
            header 1610617346 word4 4161994183 word36 0 result 0; do
        [[ $(board_field board "$first.redraw.$key") == "$value" ]]
    done
    (( $(board_field board "$last.id") == frames && $(board_field board "$last.swapID") == frames + 1 ))
    (( $(board_field board "$last.sequence") == 12 + 3 * frames ))
    # TX, RX and their wrap counts at SWAP_END, then at the color
    # reply for lengths also covered by the isolated redraw queries.
    case $frames in
        3) expected=(3264 2176 0 0  3648 2560 0 0) ;;
        4) expected=(3840 2432 0 0  4224 2816 0 0) ;;
        5) expected=(4416 2688 0 0  4800 3072 0 0) ;;
        18) expected=(11904 6016 0 0  12288 6400 0 0) ;;
        26) expected=(448 8064 1 0  832 8448 1 0) ;;
        27) expected=(1024 8320 1 0  1408 8704 1 0) ;;
        53) expected=(16000 14976 1 0  256 15360 2 0) ;;
        57) expected=(2176 16000 2 0  2560 256 2 1) ;;
        58) expected=(2752 64 2 1  3136 448 2 1) ;;
        81) expected=(16000 5952 2 1  256 6336 3 1) ;;
        82) expected=(448 6208 3 1  832 6592 3 1) ;;
        120) expected=(6208 15936 4 1  6592 128 4 2) ;;
        121) expected=(6784 0 4 2  7168 384 4 2) ;;
        183) expected=(10240 15872 6 2  10624 128 6 3) ;;
        184) expected=(10816 16128 6 2  11200 384 6 3) ;;
        *) print -u2 "Missing redraw control for $frames swaps"; return 1 ;;
    esac
    for key in txCursor rxCursor txWraps rxWraps; do
        [[ $(board_field board "$last.$key") == "$expected[1]" ]]
        shift expected
    done
    if [[ $option == --display-redraw ]]; then
        if plutil -type liveDisplay.finalModes "$out/board.json" >/dev/null 2>&1; then
            print -u2 "Unexpected mode lists after the redraw control"
            return 1
        fi
        return 0
    fi
    local modes=liveDisplay.finalModes wake=$first.redraw.wake.modes
    local header=$(((((3 * frames + 13) & 255) << 8) | 2)) word4=0 word52=1 timing4=0 timing5=0
    case $frames in
        4) word52=$((0x10001)); timing4=$((0x41FDF128)); timing5=$((0xFFFFFFFF)) ;;
        5|18|26) header=$((header | 0x60000000)); word4=$((0xF812FDC7)); timing4=56 ;;
    esac
    [[ $(board_field board "$modes.sequence") == "$((15 + 3 * frames))" ]]
    for key in txCursor rxCursor txWraps rxWraps; do
        [[ $(board_field board "$modes.$key") == "$expected[1]" ]]
        shift expected
    done
    for key value in header "$header" word4 "$word4" word36 0 word52 "$word52"; do
        [[ $(board_field board "$modes.redrawHeader.$key") == "$value" ]]
    done
    for key in hpd color timing.valid timing.width timing.height timing.fpsRaw; do
        compare_board_field "$modes.$key" board "$wake.$key"
    done
    [[ $(board_field board "$modes.timing.word4") == "$timing4" && $(board_field board "$modes.timing.word5") == "$timing5" ]]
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
"$lab" storage-four-batches "$inputs" > "$out/four-batches.json"
if plutil -type frameRoute "$out/route.json" >/dev/null 2>&1; then
    print -u2 "Unexpected display route without a frame"
    exit 1
fi
for control role field supplied derived irq in \
        gfx gfx-asc first 66146 66148 612 \
        gfx gfx-asc bank 0x23b0c31d0 0x23b0c31cc 612 \
        gfx gfx-asc bit 0x4 0x10 612 \
        dcp dcp first 65991 65993 457 \
        dcp dcp bank 0x23b0c31bc 0x23b0c31b8 457 \
        dcp dcp bit 0x80 0x200 457; do
    option=--storage-route-$control-$field
    if "$lab" dcp-frames "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" 2 \
        --display-stream "$option" > "$out/rejected.json" 2> "$out/rejected.err"; then
        print -u2 "EL1 accepted the $role $field control"
        exit 1
    fi
    [[ ! -s "$out/rejected.json" ]]
    if [[ $field == first ]]; then
        grep -Fxq "vphone-t8110-lab: EL1 rejected $role event $supplied in place of $derived" "$out/rejected.err"
    else
        grep -Fxq "vphone-t8110-lab: EL1 rejected $role mask-clear $field $supplied in place of $derived for IRQ $irq" "$out/rejected.err"
    fi
    if "$lab" "${option#--}" "$inputs" > "$out/rejected.json" 2> "$out/rejected.err"; then
        print -u2 "Unexpected standalone frame control $option"
        exit 1
    fi
    grep -qx "vphone-t8110-lab: Frame interrupt control requires a display stream" "$out/rejected.err"
done
[[ $(board_field console console) == DITT && $(board_field storage console) == DITTN ]]
(( $(board_field console irqCount) == 1 && $(board_field storage irqCount) == 9 ))
(( $(board_field storage storage.queues.requestDW11) == 0x10003 ))
(( $(board_field storage storage.queues.setDW0) == 0 && $(board_field storage storage.queues.getDW0) == 0 ))
failed_pairs=0
redraw_controls=0
redraw_pairs=0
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
        dcp-frames-metal 83 --display-off route \
        dcp-frames 2 --display-wake tree dcp-frames 6 --display-wake route \
        dcp-frames-metal 83 --display-wake wrap dcp-frames-metal 186 --display-wake route \
        dcp-frames-metal 250 --display-wake tree \
        dcp-frames 3 --display-redraw route dcp-frames 4 --display-redraw tree dcp-frames 5 --display-redraw reopen \
        dcp-frames-metal 18 --display-redraw wrap dcp-frames-metal 26 --display-redraw route \
        dcp-frames-metal 58 --display-redraw tree dcp-frames-metal 82 --display-redraw route \
        dcp-frames-metal 121 --display-redraw route \
        dcp-frames 3 --display-redraw-modes storage dcp-frames 4 --display-redraw-modes staged \
        dcp-frames 5 --display-redraw-modes smp dcp-frames 3 --display-redraw-modes handoff \
        dcp-frames 4 --display-redraw-modes batch \
        dcp-frames 3 --display-redraw-modes route dcp-frames 4 --display-redraw-modes tree \
        dcp-frames 5 --display-redraw-modes reopen dcp-frames-metal 18 --display-redraw-modes wrap \
        dcp-frames-metal 26 --display-redraw-modes route dcp-frames-metal 27 --display-redraw-modes four-batches \
        dcp-frames-metal 53 --display-redraw-modes wrap dcp-frames-metal 57 --display-redraw-modes tree \
        dcp-frames-metal 81 --display-redraw-modes route dcp-frames-metal 120 --display-redraw-modes four-batches \
        dcp-frames-metal 183 --display-redraw-modes route dcp-frames-metal 184 --display-redraw-modes four-batches \
        dcp-frames 2 --display-stream four-batches dcp-frames 3 --display-modes four-batches \
        dcp-frames-metal 82 --display-resume four-batches dcp-frames-metal 83 --display-off four-batches \
        dcp-frames 6 --display-wake four-batches dcp-frames-metal 121 --display-redraw four-batches \
        dcp-frames-metal 58 --display-redraw-modes tree dcp-frames-metal 82 --display-redraw-modes route \
        dcp-frames-metal 121 --display-redraw-modes route dcp-frames-metal 121 --display-redraw-modes four-batches; do
    args=("$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames"
          "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm)
    if (( frames != 2 )); then args+=(--frame-compute); fi
    case $source in
        storage) storage_option=--storage-queues ;;
        staged) storage_option=--storage-stage ;;
        reopen) storage_option=--storage-smp-reopen ;;
        smp|handoff|batch|tree|wrap|route|four-batches) storage_option=--storage-$source ;;
        *) print -u2 "Missing storage control for $source"; exit 1 ;;
    esac
    # Both commands are independent. Keep the failing label, continue
    # the other cases and never compare a partial report or retry a run.
    complete=1
    if ! "$lab" "${args[@]}" > "$out/display.json"; then
        print -u2 "Display control failed for $mode $frames $option (paired with $storage_option)"
        complete=0
    fi
    if ! "$lab" "${args[@]}" "$storage_option" > "$out/board.json"; then
        print -u2 "Board run failed for $mode $frames $option $storage_option"
        complete=0
    fi
    if (( ! complete )); then
        (( ++failed_pairs ))
        continue
    fi
    display=$(board_field display guest.console)
    [[ $display == DITTGRP* && $(board_field board guest.console) == "$(board_field "$source" console)${display#DITT}" ]]
    (( $(board_field board guest.timerCount) == 2 && $(board_field board guest.displaySwap.id) == frames ))
    for field in irqCount mmio; do
        (( $(board_field board guest.$field) == $(board_field "$source" $field) + $(board_field display guest.$field) - $(board_field console $field) ))
    done
    compare_board_field guest.storage "$source" storage
    if [[ $source == (route|four-batches) ]]; then
        compare_board_field guest.ansRoute route ansRoute
        (( $(board_field board guest.ansRoute.uartIRQ) == 639 ))
        (( 65536 + $(board_field board guest.ansRoute.uartIRQ) == $(board_field console event) ))
        (( $(board_field board guest.frameRoute.graphicsIRQ) == 612 ))
        (( $(board_field board guest.frameRoute.displayIRQ) == 457 ))
        compare_board_field guest.frameRoute.displayIRQ display guest.displaySwap.irq
        (( $(board_field board guest.event) == 65536 + $(board_field board guest.frameRoute.displayIRQ) ))
        if [[ $source == route ]]; then
            compare_board_field guest.storage wrap storage
        else
            compare_board_field guest.storage.wrap.tags wrap storage.wrap.tags
            compare_board_field guest.storage.wrap.phases wrap storage.wrap.phases
            (( $(board_field board guest.storage.additionalBatches.1.batch.head) == 0 ))
        fi
        (( $(board_field board guest.ansRoute.irq) + 65536 == $(board_field wrap event) ))
    elif plutil -type guest.ansRoute "$out/board.json" >/dev/null 2>&1 ||
         plutil -type guest.frameRoute "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected interrupt route in $source control"
        exit 1
    fi
    if [[ $source == (tree|wrap|route|four-batches) ]]; then
        compare_board_field guest.treeCheck tree treeCheck
        if [[ $source == tree ]]; then
            compare_board_field guest.storage batch storage
        else
            compare_board_field guest.storage.wrap.batch.tags tree storage.batch.tags
            compare_board_field guest.storage.wrap.batch.invalidations tree storage.batch.invalidations
        fi
    elif plutil -type guest.treeCheck "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected DeviceTree walk in $source control"
        exit 1
    fi
    if [[ $source == (handoff|batch|tree|wrap|route|four-batches) ]]; then
        for field in checkedBytes checkedRegions handoff; do
            compare_board_field "guest.$field" ap "$field"
        done
        (( $(board_field board guest.comparedTreeBytes) == $(board_field handoff storage.blocks) * 4096 ))
    elif [[ $source != storage ]]; then
        for field in checkedBytes checkedRegions comparedTreeBytes; do
            compare_board_field "guest.$field" staged "$field"
        done
        (( $(board_field board guest.comparedTreeBytes) == $(board_field storage storage.blocks) * 4096 ))
    elif plutil -type guest.comparedTreeBytes "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected stage comparison in ANS control"
        exit 1
    fi
    if [[ $source != (handoff|batch|tree|wrap|route|four-batches) ]] && plutil -type guest.handoff "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected AP handoff in $source control"
        exit 1
    fi
    if [[ $source == (smp|reopen|handoff|batch|tree|wrap|route|four-batches) ]]; then
        (( $(board_field board guest.cluster.cores) == 6 && $(board_field board guest.cluster.acknowledged) == 192 ))
        for field in profile maxVCPUs rounds local global acknowledged; do
            compare_board_field "guest.cluster.$field" smp "cluster.$field"
        done
        for ((i=0;i<6;i++)); do
            for field in id mpidr received value storageBlocks; do
                compare_board_field "guest.cluster.cores.$i.$field" smp "cluster.cores.$i.$field"
            done
        done
    elif plutil -type guest.cluster "$out/board.json" >/dev/null 2>&1; then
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
    elif [[ $option == --display-stream ]] && plutil -type liveDisplay.finalModes "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected mode lists after ordinary display stream"
        exit 1
    fi
    if [[ $option == --display-wake ]]; then
        check_board_wake "$frames" liveDisplay.wake
    elif plutil -type liveDisplay.wake "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected wake status with $option"
        exit 1
    fi
    if [[ $option == --display-redraw || $option == --display-redraw-modes ]]; then
        check_board_redraw
    elif plutil -type liveDisplay.replies.2.redraw "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected redraw with $option"
        exit 1
    fi
    if [[ $option == --display-off || $option == --display-wake ]]; then
        last=liveDisplay.powerOff
        (( $(board_field board $last.sequence) == 7 + 3 * frames ))
        [[ $(board_field board $last.sleepTicks) == 1 ]]
        for field in offResult hpd.result hpd.timingCount hpd.colorCount; do
            [[ $(board_field board "$last.$field") == 0 ]]
        done
        [[ $(board_field board $last.hpd.connected) == false ]]
        if plutil -type liveDisplay.finalModes "$out/board.json" >/dev/null 2>&1; then
            print -u2 "Unexpected mode lists after shutdown"
            exit 1
        fi
        # Captured ring positions after the isolated power-off and HPD replies.
        case $frames in
            2) expected=(2048 1408 0 0) ;;
            3) expected=(2624 1664 0 0) ;;
            4) expected=(3200 1920 0 0) ;;
            6) expected=(4352 2432 0 0) ;;
            60) expected=(3136 128 2 1) ;;
            83) expected=(256 5952 3 1) ;;
            186) expected=(11200 16128 6 2) ;;
            250) expected=(15808 128 8 4) ;;
            *) print -u2 "Missing shutdown control for $frames swaps"; exit 1 ;;
        esac
        for field in txCursor rxCursor txWraps rxWraps; do
            [[ $(board_field board "$last.$field") == "$expected[1]" ]]
            shift expected
        done
    elif plutil -type liveDisplay.powerOff "$out/board.json" >/dev/null 2>&1; then
        print -u2 "Unexpected power-off status with $option"
        exit 1
    fi
    # Keep the completed controls until the corresponding list queries.
    # Compare only runs with the same renderer, frame count and storage.
    control=redraw-$mode-$frames-$source
    if [[ $option == --display-redraw ]]; then
        cp "$out/board.json" "$out/$control.json"
        (( ++redraw_controls ))
    elif [[ $option == --display-redraw-modes && -s "$out/$control.json" ]]; then
        for field in liveDisplay.firstFrame liveDisplay.checkedBytes liveDisplay.replies \
                guest.storage guest.event guest.displaySwap guest.mmio guest.irqCount guest.timerCount \
                frameChanges bufferVisits surfaceChecks maxReferenceError; do
            compare_board_field "$field" "$control" "$field"
        done
        (( ++redraw_pairs ))
    fi
    print "Verified $storage_option and $frames G14P/DCP swaps in one AP VM ($mode $option)"
done

# A crash or an unrelated input error must not count as option validation.
function expect_board_rejection() {
    local mode=$1 frames=$2 expected=$3 result=0
    shift 3
    "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" "$@" \
        > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    if (( result != 1 )) || [[ -s "$out/rejected.json" ]] ||
            ! grep -Eq "^vphone-t8110-lab: ($expected)$" "$out/rejected.err"; then
        print -r -u2 -- "Expected $expected for $mode $frames $* (exit $result)"
        head -n 1 "$out/rejected.err" >&2
        return 1
    fi
}
for option in --display-redraw --display-redraw-modes; do
    for flags in --display-stream --display-live --display-cycle --display-resume --display-modes \
            --display-off --display-wake --display-redraw --display-redraw-modes; do
        # The lab consumes options from the right. Check both orders,
        # counting the two redraw options only once per ordered pair.
        if [[ $flags == --display-live || $flags == --display-cycle ]]; then
            expected="Choose one DCP cycle mode"
            reverse=$expected
        else
            expected="Invalid frame option $option"
            reverse="Invalid frame option $flags"
        fi
        expect_board_rejection dcp-frames 5 "$expected" "$option" "$flags"
        if [[ $flags != --display-redraw && $flags != --display-redraw-modes ]]; then
            expect_board_rejection dcp-frames 5 "$reverse" "$flags" "$option"
        fi
    done
    for frames in 0 1 2 1025; do
        expected="Invalid DCP stream count"
        if (( frames == 2 )); then expected="Invalid DCP mode query sequence"; fi
        expect_board_rejection dcp-frames "$frames" "$expected" "$option"
    done
    expect_board_rejection dcp-frames 2 "Invalid DCP mode query sequence" "$option" --storage-queues
done
for mode flags in frames "--storage-queues" dcp-frames "--storage-queues" \
        frames "--display-redraw" frames "--display-redraw-modes" \
        frames "--storage-four-batches" dcp-frames "--storage-four-batches" \
        dcp-frames "--storage-route --display-stream --storage-four-batches" \
        dcp-frames "--storage-four-batches --display-stream --storage-four-batches" \
        frames "--storage-route" dcp-frames "--storage-route" dcp-frames "--storage-route --display-off --storage-wrap" \
        dcp-frames "--storage-route --display-modes --storage-route" dcp-frames "--storage-route-mailbox --display-stream" \
        dcp-frames "--storage-route-bank --display-stream" dcp-frames "--storage-route-bit --display-stream" \
        frames "--storage-wrap" dcp-frames "--storage-wrap" dcp-frames "--storage-wrap --display-off --storage-tree" \
        dcp-frames "--storage-wrap --display-modes --storage-wrap" \
        frames "--display-off" dcp-frames "--display-off --display-off" dcp-frames "--display-off --display-resume" \
        dcp-frames "--display-stream --display-off" dcp-frames "--display-off --display-modes" \
        frames "--display-wake" dcp-frames "--display-wake --display-wake" dcp-frames "--display-wake --display-off" \
        dcp-frames "--display-stream --display-wake" dcp-frames "--display-wake --display-modes" \
        dcp-frames "--display-wake --display-resume" dcp-frames "--display-wake --display-cycle" \
        dcp-frames "--display-live --display-wake" dcp-frames "--display-wake --storage-tree --storage-route" \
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
    if [[ $flags == *--display-live* || $flags == *--display-cycle* ]]; then
        expected="Choose one DCP cycle mode"
    elif [[ $mode == frames || $flags == *" "* ]]; then
        expected="Invalid frame option --[a-z-]+"
    elif [[ $flags == --storage-* ]]; then
        expected="Storage requires --display-.*"
    else
        expected="Invalid DCP mode query sequence"
    fi
    expect_board_rejection "$mode" 2 "$expected" ${=flags}
done
if (( failed_pairs )); then
    print -u2 "Incomplete board comparisons: $failed_pairs"
    exit 1
fi
if (( redraw_pairs != redraw_controls || redraw_pairs < 9 )); then
    print -u2 "Matched $redraw_pairs of $redraw_controls redraw controls, expected at least 9"
    exit 1
fi
print "Matched $redraw_pairs redraw controls through the last SWAP_END"
