#!/bin/zsh
set -euo pipefail

# Sourced by StorageMount.zsh with a newly generated read-only namespace.
function ans_frame_field() {
    plutil -extract "$1" raw -o - "$2"
}

function check_ans_display() {
    local kind=$1 result=$2 field end
    # Use the original display control for the graphics and display results.
    for field in guest.frameRoute guest.displaySwap guest.graphicsCompletion guest.console guest.event \
                 liveDisplay bufferVisits frameChanges surfaceChecks maxReferenceError bootTiming; do
        plutil -extract "$field" xml1 -o "$out/reference.plist" "$out/display.json"
        plutil -extract "$field" xml1 -o "$out/observed.plist" "$result"
        cmp "$out/reference.plist" "$out/observed.plist"
    done
    # The frame harness checks the entire linear readback in memory.
    for field in layout queues crc32 partitionBytes; do
        plutil -extract "volume.$field" xml1 -o "$out/reference.plist" "$out/control.json"
        plutil -extract "guest.volume.$field" xml1 -o "$out/observed.plist" "$result"
        cmp "$out/reference.plist" "$out/observed.plist"
    done
    end=$((7 + $(ans_frame_field guest.volume.ioReads "$result")))
    (( $(ans_frame_field guest.volume.native.interrupts "$result") == end - 1 ))
    (( $(ans_frame_field guest.deviceEvents.lastRead "$result") == end ))
    (( $(ans_frame_field guest.deviceEvents.firstCompute "$result") == end + 1 ))
    (( $(ans_frame_field guest.deviceEvents.firstDraw "$result") == end + 2 ))
    (( $(ans_frame_field guest.deviceEvents.firstSwap "$result") == end + 3 ))
    (( $(ans_frame_field guest.irqCount "$result") == end + 3 * frames ))
    (( $(ans_frame_field guest.computeSubmissions "$result") == frames ))
    (( $(ans_frame_field liveDisplay.replies "$result") == frames ))
    (( $(ans_frame_field surfaceChecks "$result") == frames && $(ans_frame_field maxReferenceError "$result") <= 1 ))
    print "Verified $kind last read at event $end, first compute/draw/swap at $((end + 1))/$((end + 2))/$((end + 3)), $frames frames"
}

function prepare_ans_display() {
    local option=--display-wake result=0
    if (( frames == 82 )); then option=--display-redraw-modes; fi
    frameArgs=(dcp-frames-metal "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib"
        "$frames" "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm --frame-compute)
    "$lab" "${frameArgs[@]}" "--storage-volume=$image" "--mount=$session" "$backend=$medium" \
        > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$session" ]]
    grep -Fxq 'vphone-t8110-lab: Native ANS display requires an endpoint volume and a namespace file' "$out/rejected.err"

    # Only the stepped controller accepts explicit delays. Reject invalid
    # arguments before publishing a session or starting the display loop.
    local steps=2,3,4 expected='Invalid frame option --steps=2,3,4'
    if [[ $backend == --native-stepped ]]; then
        steps=2,3,6
        expected='Expected --steps=boot,enable,read with values 0...5'
    fi
    result=0
    "$lab" "${frameArgs[@]}" "--storage-volume-endpoint=$image" "--steps=$steps" \
        "--mount=$session" "${rootOptions[@]}" "$backend=$medium" \
        > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$session" ]]
    grep -Fxq "vphone-t8110-lab: $expected" "$out/rejected.err"

    "$lab" "${frameArgs[@]}" --storage-timing > "$out/display.json"
    "$lab" "${frameArgs[@]}" "--storage-volume-endpoint=$image" "$backend=$medium" > "$out/direct.json"
    (( $(ans_frame_field guest.volume.ioReads "$out/direct.json") == linear ))
    if [[ $backend == --native-stepped ]]; then
        plutil -extract guest json -o "$out/linear.json" "$out/direct.json"
        check_ans_stepped "$out/linear.json" 2,3,4
    fi
    check_ans_display direct "$out/direct.json"
}
