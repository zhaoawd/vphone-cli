#!/bin/zsh
set -euo pipefail

# Exercise the boot timing, G14P submission and DCP use of the same pages.
lab=${1:a}
inputs=${2:a}
shaders=${3:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-frame.XXXXXXXX")
function cleanup_dcp_frame_test() {
    rm -f "$out"/boot-{fill,tex,fill-tex,tex-fill}-{queue.json,render.json,frame.png}
    rm -f "$out"/boot-{fill,tex,fill-tex,tex-fill}-{dcp-frame,dcp-frame-reference}.{json,png}
    rmdir "$out"
}
trap cleanup_dcp_frame_test EXIT

for fragment in fill tex fill-tex tex-fill; do
    base="$out/boot-$fragment"
    overlay=()
    if [[ $fragment == *-* ]]; then overlay=("$shaders/draw_${fragment#*-}.gpulib"); fi
    "$lab" dcp-frame-sample "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_${fragment%%-*}.gpulib" "$base-queue.json" "${overlay[@]}"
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
    print "G14 $fragment matched the DCP timing on 622 pages, CPU difference $error"

    for probe in dcp-frame-reference dcp-frame; do
        report="$base-$probe.json"
        "$lab" "$probe" "$inputs" "$base-queue.json" "$base-$probe.png" > "$report"
        [[ $(plutil -extract pages raw -o - "$report") == 622 ]]
        [[ $(plutil -extract bootDisplay.checkedBytes raw -o - "$report") == 10183680 ]]
        [[ $(plutil -extract bootDisplay.afk.phase raw -o - "$report") == endReply ]]
        [[ $(plutil -extract bootDisplay.afk.swapID raw -o - "$report") == 1 ]]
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
            if cmp -s "$base-frame.png" "$out/boot-$control-frame.png"; then
                print -u2 "$fragment produced the same frame as $control"
                exit 1
            fi
        done
    fi
    if [[ $error == 0 ]]; then cmp "$base-frame.png" "$base-dcp-frame-reference.png"; fi
    print "DCP accepted $fragment layers over the scalar and Metal render pages and preserved the output"
done
