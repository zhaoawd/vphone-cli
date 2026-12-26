#!/bin/zsh
set -euo pipefail

# Exercise the boot timing and an independently submitted G14P frame.
lab=${1:a}
inputs=${2:a}
shaders=${3:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-frame.XXXXXXXX")
function cleanup_dcp_frame_test() {
    rm -f "$out"/boot-{fill,tex}-{queue.json,render.json,frame.png}
    rmdir "$out"
}
trap cleanup_dcp_frame_test EXIT

for fragment in fill tex; do
    base="$out/boot-$fragment"
    "$lab" dcp-frame-sample "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_$fragment.gpulib" "$base-queue.json"
    "$lab" replay "$inputs" "$base-queue.json" "$base-frame.png" > "$base-render.json"
    [[ $(plutil -extract guest.console raw -o - "$base-render.json") == DITTGR ]]
    [[ $(plutil -extract guest.irqCount raw -o - "$base-render.json") == 3 ]]
    [[ $(plutil -extract guest.completion.event raw -o - "$base-render.json") == 67 ]]
    [[ $(plutil -extract guest.graphicsCompletion.0.event raw -o - "$base-render.json") == 17 ]]
    [[ $(plutil -extract guest.graphicsCompletion.1.event raw -o - "$base-render.json") == 73 ]]
    [[ $(plutil -extract width raw -o - "$base-render.json") == 1080 ]]
    [[ $(plutil -extract height raw -o - "$base-render.json") == 2340 ]]
    [[ $(plutil -extract pages raw -o - "$base-render.json") == 622 ]]
    [[ $(plutil -extract maxExportError raw -o - "$base-render.json") == 0 ]]
    error=$(plutil -extract maxReferenceError raw -o - "$base-render.json")
    [[ $error == 0 || $error == 1 ]]
    print "G14 $fragment matched the DCP timing on 622 pages, CPU difference $error"
done
