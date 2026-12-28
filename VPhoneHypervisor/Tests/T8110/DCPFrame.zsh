#!/bin/zsh
set -euo pipefail

# Exercise the boot timing, G14P submission and DCP use of the same pages.
lab=${1:a}
inputs=${2:a}
shaders=${3:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-frame.XXXXXXXX")
function cleanup_dcp_frame_test() {
    rm -f "$out"/{boot,inset}-{fill,tex,fill-tex,tex-fill}-{queue.json,render.json,frame.png}
    rm -f "$out"/{boot,inset}-{fill,tex,fill-tex,tex-fill}-{dcp-frame,dcp-frame-reference}.{json,png}
    rm -f "$out"/vertices-{fill,tex,fill-tex,tex-fill}-{queue.json,dcp-frame.json,dcp-frame-reference.json,dcp-frame.png,dcp-frame-reference.png}
    rm -f "$out"/{dcp-frames,dcp-frames-metal,redraw}.json
    rm -f "$out"/indirect-{linked,called}-{fill,tex,fill-tex,tex-fill}-{queue.json,grids.json,report.json,frame.png}
    rmdir "$out"
}
trap cleanup_dcp_frame_test EXIT

function boot_sequence_field() { plutil -extract "$1" raw -o - "$report"; }
function expect_sequence_field() {
    local actual
    if ! actual=$(boot_sequence_field "$1") || [[ $actual != "$2" ]]; then
        print -u2 "Expected $1 = $2 for $option at $frames frames, received ${actual:-no value}"
        return 1
    fi
}
function no_sequence_field() {
    if plutil -type "$1" "$report" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $mode ($frames frames)"
        return 1
    fi
}
function check_replay_budget() {
    local timing=bootDisplay.displayTiming
    local elapsed thread vcpu layers credit wait_credit expected=0
    (( $(boot_sequence_field $timing.limitMilliseconds) == 1000 && $(boot_sequence_field $timing.layerNanoseconds) == $1 ))
    (( $(boot_sequence_field $timing.waitAllowanceNanoseconds) == 1000000000 && $(boot_sequence_field $timing.runs) > 0 ))
    elapsed=$(boot_sequence_field $timing.elapsedNanoseconds)
    thread=$(boot_sequence_field $timing.threadNanoseconds)
    vcpu=$(boot_sequence_field $timing.vcpuNanoseconds)
    layers=$(boot_sequence_field $timing.totalLayerNanoseconds)
    credit=$(boot_sequence_field $timing.creditedNanoseconds)
    wait_credit=$(boot_sequence_field $timing.waitCreditNanoseconds)
    (( thread > 0 && vcpu > 0 && elapsed > layers && layers > 0 && credit <= layers ))
    if (( elapsed >= 1000000000 + credit )); then
        expected=$((elapsed - thread - vcpu - layers))
        if (( expected > 1000000000 )); then expected=1000000000; fi
    fi
    (( expected == wait_credit && elapsed < 1000000000 + credit + wait_credit ))
}

if "$lab" dcp-frame-sample "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_fill.gpulib" \
    "$out/boot-fill-queue.json" --inset-viewport --inset-viewport >/dev/null 2>&1; then
    print -u2 "Unexpected acceptance of duplicate viewport options"
    exit 1
fi
for variant in {boot,inset}-{fill,tex,fill-tex,tex-fill}; do
    profile=${variant%%-*}
    fragment=${variant#*-}
    base="$out/$variant"
    viewport=()
    if [[ $profile == inset ]]; then viewport=(--inset-viewport); fi
    overlay=()
    if [[ $fragment == *-* ]]; then overlay=("$shaders/draw_${fragment#*-}.gpulib"); fi
    "$lab" dcp-frame-sample "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_${fragment%%-*}.gpulib" \
        "$base-queue.json" "${overlay[@]}" "${viewport[@]}"
    "$lab" replay "$inputs" "$base-queue.json" "$base-frame.png" > "$base-render.json"
    [[ $(plutil -extract guest.console raw -o - "$base-render.json") == DITTGR ]]
    [[ $(plutil -extract guest.irqCount raw -o - "$base-render.json") == 3 ]]
    [[ $(plutil -extract guest.completion.event raw -o - "$base-render.json") == 67 ]]
    [[ $(plutil -extract guest.graphicsCompletion.0.event raw -o - "$base-render.json") == 17 ]]
    [[ $(plutil -extract guest.graphicsCompletion.1.event raw -o - "$base-render.json") == 73 ]]
    [[ $(plutil -extract width raw -o - "$base-render.json") == 1080 ]]
    [[ $(plutil -extract height raw -o - "$base-render.json") == 2340 ]]
    [[ $(plutil -extract pages raw -o - "$base-render.json") == 622 ]]
    [[ $(plutil -extract privateDraws raw -o - "$base-render.json") == $((1 + ${#overlay})) ]]
    [[ $(plutil -extract pipelineHits raw -o - "$base-render.json") == 0 ]]
    [[ $(plutil -extract maxExportError raw -o - "$base-render.json") == 0 ]]
    error=$(plutil -extract maxReferenceError raw -o - "$base-render.json")
    [[ $error == 0 || $error == 1 ]]
    print "G14 $variant matched the DCP timing on 622 pages, CPU difference $error"

    for probe in dcp-frame-reference dcp-frame; do
        report="$base-$probe.json"
        "$lab" "$probe" "$inputs" "$base-queue.json" "$base-$probe.png" > "$report"
        [[ $(plutil -extract pages raw -o - "$report") == 622 ]]
        [[ $(plutil -extract bootDisplay.checkedBytes raw -o - "$report") == 10183680 ]]
        [[ $(plutil -extract bootDisplay.afk.phase raw -o - "$report") == endReply ]]
        [[ $(plutil -extract bootDisplay.afk.swapID raw -o - "$report") == 1 ]]
        check_replay_budget 1
        (( $(boot_sequence_field bootDisplay.displayTiming.creditedNanoseconds) == 0 ))
        for field in powerResult modeResult layerResult endResult; do
            [[ $(plutil -extract "bootDisplay.afk.$field" raw -o - "$report") == 0 ]]
        done
        for address in afk.layer.surface.address plane.firstAddress plane.secondAddress; do
            (( $(plutil -extract "bootDisplay.$address" raw -o - "$report") == 0x900010000 ))
        done
        for pair expected in width 1080 height 2340 stride 4352; do
            [[ $(plutil -extract "bootDisplay.plane.$pair" raw -o - "$report") == $expected ]]
        done
        for cursor in reader writer; do
            [[ $(plutil -extract "bootDisplay.progress.tx.$cursor" raw -o - "$report") == 1216 ]]
            [[ $(plutil -extract "bootDisplay.progress.rx.$cursor" raw -o - "$report") == 960 ]]
        done
    done
    [[ $(plutil -extract guest.console raw -o - "$base-dcp-frame.json") == DITTGR ]]
    [[ $(plutil -extract privateDraws raw -o - "$base-dcp-frame.json") == $((1 + ${#overlay})) ]]
    [[ $(plutil -extract maxReferenceError raw -o - "$base-dcp-frame.json") == $error ]]
    [[ $(plutil -extract maxExportError raw -o - "$base-dcp-frame.json") == 0 ]]
    cmp "$base-frame.png" "$base-dcp-frame.png"
    if [[ $fragment == *-* ]]; then
        for control in fill tex; do
            if cmp -s "$base-frame.png" "$out/$profile-$control-frame.png"; then
                print -u2 "$fragment produced the same frame as $control"
                exit 1
            fi
        done
    fi
    if [[ $error == 0 ]]; then cmp "$base-frame.png" "$base-dcp-frame-reference.png"; fi
    print "DCP accepted $variant layers over the scalar and Metal render pages and preserved the output"
    if [[ $profile == inset ]]; then
        if cmp -s "$base-frame.png" "$out/boot-$fragment-frame.png"; then
            print -u2 "The inset viewport did not change $fragment"
            exit 1
        fi
        continue
    fi

    generated="$out/vertices-$fragment"
    "$lab" dcp-frame-sample "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_${fragment%%-*}.gpulib" \
        "$generated-queue.json" "${overlay[@]}" --computed-vertices
    for probe field in dcp-frame-reference scalarCompute dcp-frame translatedCompute; do
        report="$generated-$probe.json"
        "$lab" "$probe" "$inputs" "$generated-queue.json" "$generated-$probe.png" > "$report"
        [[ $(plutil -extract "$field" raw -o - "$report") == 2 ]]
        [[ $(plutil -extract "$field.0.threads" raw -o - "$report") == 16384 ]]
        [[ $(plutil -extract "$field.1.threads" raw -o - "$report") == 12 ]]
        [[ $(plutil -extract "$field.1.outputBytes" raw -o - "$report") == 192 ]]
        [[ $(plutil -extract completion.event raw -o - "$report") == 67 ]]
        [[ $(plutil -extract bootDisplay.checkedBytes raw -o - "$report") == 10183680 ]]
        [[ $(plutil -extract bootDisplay.afk.endResult raw -o - "$report") == 0 ]]
        if [[ $probe == dcp-frame ]]; then
            [[ $(plutil -extract "$field.1.cacheHit" raw -o - "$report") == true ]]
            [[ $(plutil -extract guest.console raw -o - "$report") == DITTGR ]]
            [[ $(plutil -extract guest.graphicsCompletion.0.event raw -o - "$report") == 17 ]]
            [[ $(plutil -extract guest.graphicsCompletion.1.event raw -o - "$report") == 73 ]]
            [[ $(plutil -extract maxReferenceError raw -o - "$report") == $error ]]
            [[ $(plutil -extract maxExportError raw -o - "$report") == 0 ]]
        fi
        cmp "$generated-$probe.png" "$base-$probe.png"
    done
    print "CDM generated 12 $fragment vertices and both DCP frames matched the static position controls"

    for placement in linked called; do
        indirect="$out/indirect-$placement-$fragment"
        "$lab" dcp-frame-sample "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_${fragment%%-*}.gpulib" \
            "$indirect-queue.json" "${overlay[@]}" --computed-vertices --indirect-cdm "--$placement-vdm"
        "$lab" cdm "$inputs" "$indirect-queue.json" > "$indirect-grids.json"
        [[ $(plutil -extract 0.mode raw -o - "$indirect-grids.json") == 1 ]]
        [[ $(plutil -extract 1.mode raw -o - "$indirect-grids.json") == 2 ]]
        [[ $(plutil -extract 1.localSize raw -o - "$indirect-grids.json") == 4 ]]
        [[ $(plutil -extract 1.dispatch.threads raw -o - "$indirect-grids.json") == 12 ]]
        "$lab" dcp-frame "$inputs" "$indirect-queue.json" "$indirect-frame.png" > "$indirect-report.json"
        [[ $(plutil -extract guest.console raw -o - "$indirect-report.json") == DITTGR ]]
        [[ $(plutil -extract completion.event raw -o - "$indirect-report.json") == 67 ]]
        [[ $(plutil -extract bootDisplay.afk.endResult raw -o - "$indirect-report.json") == 0 ]]
        cmp "$generated-dcp-frame.png" "$indirect-frame.png"
        print "Indirect CDM grids and $placement VDM matched direct $fragment output through DCP"
    done
done

# These controls send only the last image from each buffer.
for mode switches in frames "--double-buffer --display-irq" dcp-frames "--display-irq" \
        frames "--inset-viewport" \
        dcp-frames "--double-buffer --display-irq --display-irq" \
        frames "--called-vdm --linked-vdm" frames "--linked-vdm --called-vdm" \
        frames "--called-vdm --called-vdm" frames "--linked-vdm --linked-vdm"; do
    if "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" 3 ${=switches} >/dev/null 2>&1; then
        print -u2 "Unexpected acceptance of $mode $switches"
        exit 1
    fi
done
for mode frames buffers positions delivery stream in \
        dcp-frames 6 1 inline none flat dcp-frames-metal 260 1 inline none flat \
        dcp-frames 3 2 inline none flat dcp-frames 6 2 inline none flat \
        dcp-frames-metal 259 2 inline none flat dcp-frames-metal 260 2 inline none flat \
        dcp-frames 3 2 generated none flat dcp-frames-metal 260 2 generated none flat \
        dcp-frames 3 2 inline irq flat dcp-frames 6 2 generated irq flat \
        dcp-frames-metal 259 2 generated irq flat dcp-frames-metal 260 2 inline irq flat \
        dcp-frames 3 2 generated irq linked dcp-frames-metal 260 2 generated irq linked \
        dcp-frames 3 2 generated irq indirect dcp-frames-metal 259 2 generated irq indirect; do
    report="$out/$mode.json"
    options_for_loop=()
    if (( buffers == 2 )); then options_for_loop=(--double-buffer); fi
    if [[ $positions == generated ]]; then options_for_loop+=(--computed-vertices); fi
    if [[ $delivery == irq ]]; then options_for_loop+=(--display-irq); fi
    if [[ $stream == linked ]]; then options_for_loop+=(--linked-vdm); fi
    if [[ $stream == indirect ]]; then options_for_loop+=(--linked-vdm --indirect-cdm); fi
    "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" \
        "$shaders/draw_fill.gpulib" "${options_for_loop[@]}" > "$report"
    (( $(boot_sequence_field frames) == frames && $(boot_sequence_field frameChanges) == frames - 1 ))
    if [[ $positions == generated ]]; then
        (( $(boot_sequence_field guest.submittedCompute) == 2 && $(boot_sequence_field guest.submittedCompute.1.threads) == 576 ))
        if [[ $mode == dcp-frames-metal ]]; then
            [[ $(boot_sequence_field guest.submittedCompute.1.cacheHit) == true ]]
        fi
    else
        (( $(boot_sequence_field guest.submittedCompute) == 1 ))
    fi
    (( $(boot_sequence_field guest.irqCount) == 2 + 2 * frames ))
    (( $(boot_sequence_field guest.displaySwap.id) == frames && $(boot_sequence_field guest.displaySwap.messages) == 2 + 3 * frames ))
    (( $(boot_sequence_field guest.graphicsCompletion.0.stamp) == 256 * (frames + 2) ))
    (( $(boot_sequence_field guest.graphicsCompletion.1.stamp) == 256 * (frames + 3) ))
    for component in bootTiming guest.displaySwap bootDisplay.afk.timing bootDisplay.plane; do
        (( $(boot_sequence_field "$component.width") == 1080 && $(boot_sequence_field "$component.height") == 2340 ))
    done
    (( $(boot_sequence_field guest.displaySwap.bytes) == 10183680 && $(boot_sequence_field bootDisplay.checkedBytes) == 10183680 ))
    (( $(boot_sequence_field bootDisplay.afk.swapID) == buffers && $(boot_sequence_field bootDisplay.afk.endResult) == 0 ))
    (( $(boot_sequence_field bufferVisits) == buffers && $(boot_sequence_field bootDisplay.submittedBytes) == buffers ))
    check_replay_budget "$buffers"
    first=$((frames % buffers))
    address=$((0x900010000 + first * 0x1000000))
    active=$first
    if [[ $delivery == irq ]]; then
        active=$((1 - first))
        (( $(boot_sequence_field bootDisplay.previousPlane.firstAddress) == address ))
        (( $(boot_sequence_field bootDisplay.previousPlane.secondAddress) == address ))
        (( $(boot_sequence_field bootDisplay.previousPlane.writes) == 35 && $(boot_sequence_field bootDisplay.plane.writes) == 34 ))
        (( $(boot_sequence_field bootDisplay.afk.endFields.word4) == 0 && $(boot_sequence_field bootDisplay.afk.endFields.word36) == 0 ))
        [[ $(boot_sequence_field bootDisplay.displayIRQ.input) == bit10 && $(boot_sequence_field bootDisplay.displayIRQ.pending) == false ]]
    else
        (( $(boot_sequence_field bootDisplay.plane.writes) == 35 ))
        if (( buffers == 2 )); then (( $(boot_sequence_field bootDisplay.afk.endFields.word4) == 1 )); fi
    fi
    active_address=$((0x900010000 + active * 0x1000000))
    (( $(boot_sequence_field bootDisplay.programmedBuffer) == active ))
    (( $(boot_sequence_field bootDisplay.plane.firstAddress) == active_address && $(boot_sequence_field bootDisplay.plane.secondAddress) == active_address ))
    for ((i = 0; i < buffers; i++)); do
        (( $(boot_sequence_field bufferVisits.$i) == (frames + buffers - i - 1) / buffers ))
        (( $(boot_sequence_field bootDisplay.submittedBuffers.$i) == (first + i) % buffers ))
        (( $(boot_sequence_field bootDisplay.submittedBytes.$i) == 10183680 ))
    done
    if (( buffers == 2 )); then
        (( $(boot_sequence_field bootDisplay.afk.previousSwap.id) == 1 ))
        (( $(boot_sequence_field bootDisplay.afk.previousSwap.layer.surface.address) == address ))
        (( $(boot_sequence_field bootDisplay.afk.layer.surface.address) == 0x900010000 + (1 - first) * 0x1000000 ))
        (( $(boot_sequence_field bootDisplay.progress.tx.reader) == 1792 && $(boot_sequence_field bootDisplay.progress.rx.reader) == 1216 ))
    fi
    if [[ $mode == dcp-frames-metal ]]; then
        (( $(boot_sequence_field surfaceChecks) == frames && $(boot_sequence_field privateDraws) == 2 * frames ))
        (( $(boot_sequence_field pipelineHits) == 2 * (frames - 1) ))
        (( $(boot_sequence_field comparisons) == 7 && $(boot_sequence_field maxReferenceError) <= 1 ))
    fi
    print "$mode completed $frames modeled swaps with $positions positions ($options_for_loop), checked $buffers DCP submissions with delivery=$delivery and plane on buffer $active"
done

for mode frames cycle_options in frames 8 --display-cycle dcp-frames 7 --display-cycle \
        dcp-frames 8 "--display-cycle --display-cycle" dcp-frames 8 "--chained-cdm --chained-cdm" \
        dcp-frames 2 "--frame-compute --frame-compute" dcp-frames 2 "--frame-compute --computed-vertices" \
        frames 8 --display-live dcp-frames 7 --display-live dcp-frames 8 "--display-live --display-live" \
        dcp-frames 8 "--display-cycle --display-live" frames 8 --display-stream \
        dcp-frames 1 --display-stream dcp-frames 1025 --display-stream \
        frames 8 --display-modes dcp-frames 1 --display-modes dcp-frames 1025 --display-modes \
        dcp-frames 8 "--display-modes --display-stream" dcp-frames 8 "--display-cycle --display-modes" \
        dcp-frames 8 "--display-modes --display-modes" dcp-frames 8 "--display-modes --display-live" \
        dcp-frames 8 "--display-stream --display-stream" dcp-frames 8 "--display-stream --display-live" \
        dcp-frames 8 "--display-cycle --display-stream"; do
    if "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" \
            ${=cycle_options} >/dev/null 2>&1; then
        print -u2 "Unexpected acceptance of $mode $frames $cycle_options"
        exit 1
    fi
done

# Replay eight distinct render inputs in the separate firmware VM.
for mode frames in dcp-frames 8 dcp-frames 9 dcp-frames-metal 259 dcp-frames-metal 260 \
        dcp-frames 11 dcp-frames-metal 261 dcp-frames 12 dcp-frames-metal 262; do
    report="$out/$mode.json"
    switches=(--display-cycle)
    if (( frames % 2 )); then switches+=(--computed-vertices --linked-vdm --indirect-cdm); fi
    if (( frames == 11 || frames == 261 )); then switches+=(--chained-cdm); fi
    submissions=1
    if (( frames == 12 || frames == 262 )); then
        switches+=(--frame-compute --linked-vdm --indirect-cdm --chained-cdm)
        submissions=$frames
    fi
    "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" \
        "$shaders/draw_fill.gpulib" "${switches[@]}" > "$report"
    (( $(boot_sequence_field frames) == frames && $(boot_sequence_field frameChanges) == frames - 1 ))
    (( $(boot_sequence_field guest.irqCount) == 1 + submissions + 2 * frames && $(boot_sequence_field guest.displaySwap.id) == frames ))
    (( $(boot_sequence_field guest.computeSubmissions) == submissions && $(boot_sequence_field guest.completion.stamp) == 256 * (submissions + 1) ))
    (( $(boot_sequence_field bootDisplay.afk.swapID) == 8 && $(boot_sequence_field bootDisplay.afk.sequence) == 29 ))
    (( $(boot_sequence_field bootDisplay.afk.endResult) == 0 && $(boot_sequence_field bootDisplay.afk.endFields.word4) == 256 ))
    (( $(boot_sequence_field bootDisplay.progress.tx.reader) == 5248 && $(boot_sequence_field bootDisplay.progress.rx.reader) == 2752 ))
    (( $(boot_sequence_field bootDisplay.replayedBytes) == 81469440 && $(boot_sequence_field bootDisplay.replayedPlanes) == 8 ))
    timing=bootDisplay.displayTiming
    check_replay_budget 8
    allowance=$(boot_sequence_field $timing.layerAllowanceNanoseconds)
    (( allowance == 350000000 ))
    layer_total=0
    credited=0
    for i in {0..7}; do
        duration=$(boot_sequence_field $timing.layerNanoseconds.$i)
        (( duration > 0 ))
        (( layer_total += duration ))
        (( credited += duration < allowance ? duration : allowance ))
    done
    (( $(boot_sequence_field $timing.totalLayerNanoseconds) == layer_total ))
    (( $(boot_sequence_field $timing.creditedNanoseconds) == credited ))
    (( $(boot_sequence_field bootDisplay.submittedBuffers) == 8 && $(boot_sequence_field bootDisplay.submittedBytes) == 8 ))
    if (( submissions > 1 )); then
        (( $(boot_sequence_field guest.lastVertexDispatch.threads) == 9 && $(boot_sequence_field guest.lastVertexDispatch.outputBytes) == 144 ))
    fi
    if (( frames == 11 || frames == 261 || submissions > 1 )); then
        (( $(boot_sequence_field guest.submittedCompute) == 3 && $(boot_sequence_field guest.submittedCompute.2.threads) == (submissions > 1 ? 9 : 576) ))
        (( $(boot_sequence_field guest.submittedCompute.0.outputBytes) == 262144 && $(boot_sequence_field guest.submittedCompute.1.outputBytes) == 262144 ))
        if [[ $mode == dcp-frames-metal ]]; then
            [[ $(boot_sequence_field guest.submittedCompute.1.cacheHit) == true && $(boot_sequence_field guest.submittedCompute.2.cacheHit) == true ]]
        fi
    fi
    for ((i = 0; i < 8; i++)); do
        buffer=$(( (frames + i) % 2 ))
        address=$(( 0x900010000 + buffer * 0x1000000 ))
        plane=bootDisplay.replayedPlanes.$i
        (( $(boot_sequence_field bootDisplay.submittedBuffers.$i) == buffer ))
        (( $(boot_sequence_field bootDisplay.submittedBytes.$i) == 10183680 ))
        (( $(boot_sequence_field $plane.firstAddress) == address && $(boot_sequence_field $plane.secondAddress) == address ))
        (( $(boot_sequence_field $plane.writes) == (i == 0 ? 35 : 34) ))
    done
    (( $(boot_sequence_field bootDisplay.programmedBuffer) == buffer ))
    if [[ $mode == dcp-frames-metal ]]; then
        (( $(boot_sequence_field surfaceChecks) == frames && $(boot_sequence_field maxReferenceError) <= 1 ))
    fi
    print "$mode redrew the last eight of $frames frames with two stable DCP mappings"
done

# The AP is still waiting for D589 during each of these eight swaps.
for mode frames in dcp-frames 8 dcp-frames 9 dcp-frames-metal 259 dcp-frames-metal 260; do
    report="$out/$mode.json"
    switches=(--display-live)
    submissions=1
    if (( frames != 8 )); then
        switches+=(--frame-compute --linked-vdm --indirect-cdm --chained-cdm)
        submissions=$frames
    fi
    "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" \
        "$shaders/draw_fill.gpulib" "${switches[@]}" > "$report"
    (( $(boot_sequence_field frames) == frames && $(boot_sequence_field frameChanges) == frames - 1 ))
    (( $(boot_sequence_field guest.irqCount) == 1 + submissions + 2 * frames && $(boot_sequence_field guest.displaySwap.id) == frames ))
    (( $(boot_sequence_field liveDisplay.firstFrame) == frames - 7 && $(boot_sequence_field liveDisplay.checkedBytes) == 81469440 ))
    (( $(boot_sequence_field liveDisplay.replies) == 8 ))
    for ((i = 0; i < 8; i++)); do
        reply=liveDisplay.replies.$i
        address=$(( 0x900010000 + ((frames + i) % 2) * 0x1000000 ))
        (( $(boot_sequence_field $reply.id) == i + 1 && $(boot_sequence_field $reply.sequence) == 8 + 3 * i ))
        (( $(boot_sequence_field $reply.first) == address && $(boot_sequence_field $reply.second) == address ))
        (( $(boot_sequence_field $reply.endResult) == 0 && $(boot_sequence_field $reply.writes) == (i == 0 ? 35 : 34) ))
    done
    if [[ $mode == dcp-frames-metal ]]; then
        (( $(boot_sequence_field surfaceChecks) == frames && $(boot_sequence_field maxReferenceError) <= 1 ))
    fi
    print "$mode verified eight live SWAP_END replies and plane readbacks before the last eight of $frames AP callbacks"
done

# Every AP callback waits for its own swap, even after the AFK sequence byte wraps.
for mode frames tx rx tx_cursor rx_cursor placement in \
        dcp-frames 2 0 0 1792 1216 linked dcp-frames 3 0 0 2368 1472 linked \
        dcp-frames-metal 84 3 1 576 6016 linked dcp-frames-metal 259 9 4 4608 2304 linked \
        dcp-frames 3 0 0 2368 1472 called dcp-frames-metal 84 3 1 576 6016 called; do
    report="$out/$mode.json"
    "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" \
        "$shaders/draw_fill.gpulib" --display-stream --frame-compute "--$placement-vdm" --indirect-cdm --chained-cdm > "$report"
    (( $(boot_sequence_field frames) == frames && $(boot_sequence_field frameChanges) == frames - 1 ))
    (( $(boot_sequence_field guest.irqCount) == 1 + 3 * frames && $(boot_sequence_field guest.computeSubmissions) == frames ))
    (( $(boot_sequence_field guest.displaySwap.id) == frames && $(boot_sequence_field liveDisplay.firstFrame) == 1 ))
    (( $(boot_sequence_field liveDisplay.checkedBytes) == frames * 10183680 && $(boot_sequence_field liveDisplay.replies) == frames ))
    for i in 0 $((frames - 2)) $((frames - 1)); do
        reply=liveDisplay.replies.$i
        address=$(( 0x900010000 + (i % 2) * 0x1000000 ))
        (( $(boot_sequence_field $reply.id) == i + 1 && $(boot_sequence_field $reply.sequence) == 8 + 3 * i ))
        (( $(boot_sequence_field $reply.first) == address && $(boot_sequence_field $reply.second) == address ))
        (( $(boot_sequence_field $reply.endResult) == 0 && $(boot_sequence_field $reply.writes) == (i == 0 ? 35 : 34) ))
    done
    (( $(boot_sequence_field $reply.txWraps) == tx && $(boot_sequence_field $reply.rxWraps) == rx ))
    (( $(boot_sequence_field $reply.txCursor) == tx_cursor && $(boot_sequence_field $reply.rxCursor) == rx_cursor ))
    no_sequence_field liveDisplay.finalModes
    no_sequence_field liveDisplay.powerOff
    no_sequence_field liveDisplay.wake
    if [[ $mode == dcp-frames-metal ]]; then
        (( $(boot_sequence_field surfaceChecks) == frames && $(boot_sequence_field maxReferenceError) <= 1 ))
    fi
    print "$mode verified all $frames synchronous swaps with $placement VDM, including $tx TX and $rx RX ring wraps"
done

# Query the powered mode lists again on the same worker. At 59 swaps
# RX ends at zero. At 83 and 168 the wire sequence wraps during a list.
for mode frames tx rx tx_cursor rx_cursor in \
        dcp-frames 2 0 0 2176 1600 dcp-frames 8 0 0 5632 3136 \
        dcp-frames-metal 59 2 1 2688 0 dcp-frames-metal 83 3 1 384 6144 dcp-frames-metal 168 6 2 960 11712; do
    report="$out/$mode.json"
    "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" \
        "$shaders/draw_fill.gpulib" --display-modes --frame-compute --called-vdm --indirect-cdm --chained-cdm > "$report"
    final=liveDisplay.finalModes
    no_sequence_field liveDisplay.powerOff
    no_sequence_field liveDisplay.wake
    (( $(boot_sequence_field frames) == frames && $(boot_sequence_field frameChanges) == frames - 1 ))
    (( $(boot_sequence_field guest.irqCount) == 1 + 3 * frames && $(boot_sequence_field guest.displaySwap.id) == frames ))
    (( $(boot_sequence_field liveDisplay.checkedBytes) == frames * 10183680 && $(boot_sequence_field liveDisplay.replies) == frames ))
    (( $(boot_sequence_field liveDisplay.replies.$((frames - 1)).sequence) == 5 + 3 * frames ))
    (( $(boot_sequence_field $final.sequence) == 8 + 3 * frames ))
    (( $(boot_sequence_field $final.txWraps) == tx && $(boot_sequence_field $final.rxWraps) == rx ))
    (( $(boot_sequence_field $final.txCursor) == tx_cursor && $(boot_sequence_field $final.rxCursor) == rx_cursor ))
    [[ $(boot_sequence_field $final.hpd.connected) == true ]]
    (( $(boot_sequence_field $final.hpd.timingCount) == 1 && $(boot_sequence_field $final.hpd.colorCount) == 1 ))
    (( $(boot_sequence_field $final.timing.width) == 1080 && $(boot_sequence_field $final.timing.height) == 2340 ))
    (( $(boot_sequence_field $final.timing.fpsRaw) == 3932160 && $(boot_sequence_field $final.color.bpp) == 32 ))
    if [[ $mode == dcp-frames-metal ]]; then
        (( $(boot_sequence_field surfaceChecks) == frames && $(boot_sequence_field maxReferenceError) <= 1 ))
    fi
    print "$mode verified HPD, timing and color after all $frames synchronous swaps"
done

# Isolate the final queries from storage and from the number of compute
# submissions. The three DCP commands leave the AP frame sequence intact.
mode=dcp-frames
for frames positions submissions in 3 inline 1 4 generated 1 5 per-frame 5; do
    options_for_loop=()
    case $positions in
        generated) options_for_loop=("$shaders/draw_fill.gpulib" --computed-vertices --linked-vdm) ;;
        per-frame) options_for_loop=("$shaders/draw_fill.gpulib" --frame-compute --linked-vdm --indirect-cdm) ;;
    esac
    for option in --display-redraw --display-redraw-modes; do
        report="$out/$mode.json"
        "$lab" "$mode" "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" "$frames" \
            "${options_for_loop[@]}" "$option" > "$report"
        no_sequence_field guest.storage
        no_sequence_field liveDisplay.powerOff
        no_sequence_field liveDisplay.wake
        expect_sequence_field guest.timerCount 2
        expect_sequence_field guest.computeSubmissions "$submissions"
        expect_sequence_field guest.irqCount "$((1 + submissions + 2 * frames))"
        expect_sequence_field liveDisplay.checkedBytes "$((frames * 10183680))"
        expect_sequence_field "liveDisplay.replies.$((frames - 1)).sequence" "$((12 + 3 * frames))"
        if [[ $option == --display-redraw ]]; then
            no_sequence_field liveDisplay.finalModes
            cp "$report" "$out/redraw.json"
        fi
    done
    for field in liveDisplay.replies guest.console guest.mmio guest.event guest.displaySwap frameChanges bufferVisits; do
        plutil -extract "$field" xml1 -o - "$report" | cmp - <(plutil -extract "$field" xml1 -o - "$out/redraw.json")
    done
    final=liveDisplay.finalModes
    expect_sequence_field "$final.sequence" "$((15 + 3 * frames))"
    expect_sequence_field "$final.hpd.connected" true
    for field in hpd color timing.valid timing.width timing.height timing.fpsRaw; do
        plutil -extract "$final.$field" xml1 -o - "$report" |
            cmp - <(plutil -extract "liveDisplay.replies.2.redraw.wake.modes.$field" xml1 -o - "$report")
    done
    print "$mode matched redraws with $positions positions before the final mode queries"
done
