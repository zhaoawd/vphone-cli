#!/bin/zsh
set -euo pipefail

# Compare one fresh guest submission to the scalar path. Pre-existing
# traces and user machines are never opened for writing by this test.
here=${0:a:h}
lab=${1:a}
inputs=${2:a}
shader=${3:a}
draw=${4:a}
cd "$here"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-g14.XXXXXXXX")
function cleanup_submission_test() {
    rm -f "$out"/{queue.json,scalar.png,metal.png,guest.json,display.json,display.png}
    rm -f "$out"/indirect-{queue.json,grid.json,report.json,frame.png}
    rm -f "$out"/chain-{queue.json,grid.json,report.json,scalar.png,frame.png}
    rm -f "$out"/{geometry.json,graphics.json,graphics-guest.json,graphics-metal.json,raw.png,ref.png,present.png}
    rm -f "$out"/{fill,read,tex,fade,tint,mix,wash,pre,reverse,cap}-{geometry.json,queues.json,report.json,frame.png}
    rm -f "$out"/{gpu,twiddled}-{geometry.json,queues.json,report.json,frame.png}
    rm -f "$out"/{fill,tex}-{multi,restart32,indirectRestart}-{linked,called}-{geometry.json,queues.json,report.json,frame.png}
    rm -f "$out"/{fill,tex}-{quads,u8,u16,u32,strip,strip8,strip16,strip32,restart8,restart16,restart32,indirect,indirect16,indirectRestart,multi,rebind}-{geometry.json,queues.json,report.json,frame.png}
    rmdir "$out"
}
trap cleanup_submission_test EXIT

"$lab" submission-sample "$inputs" "$shader" "$out/queue.json"
"$lab" submit "$inputs" "$out/queue.json" > "$out/guest.json"
[[ $(plutil -extract console raw -o - "$out/guest.json") == DITTG ]]
[[ $(plutil -extract irqCount raw -o - "$out/guest.json") == 2 ]]
[[ $(plutil -extract completion.event raw -o - "$out/guest.json") == 67 ]]
"$lab" reference "$inputs" "$out/queue.json" "$out/scalar.png"
"$lab" replay "$inputs" "$out/queue.json" "$out/metal.png"
cmp "$out/scalar.png" "$out/metal.png"
"$lab" display "$inputs" "$out/queue.json" > "$out/display.json"
[[ $(plutil -extract console raw -o - "$out/display.json") == DITTGP ]]
[[ $(plutil -extract irqCount raw -o - "$out/display.json") == 3 ]]
[[ $(plutil -extract displaySwap.irq raw -o - "$out/display.json") == 457 ]]
[[ $(plutil -extract displaySwap.messages raw -o - "$out/display.json") == 5 ]]
[[ $(plutil -extract displaySwap.width raw -o - "$out/display.json") == 1125 ]]
[[ $(plutil -extract displaySwap.height raw -o - "$out/display.json") == 2436 ]]
"$lab" present "$inputs" "$out/queue.json" "$out/display.png"
cmp "$out/scalar.png" "$out/display.png"
print "Queued HVF/Metal replay matched the CPU image"

if "$lab" submission-sample "$inputs" "$shader" "$out/indirect-queue.json" --indirect-cdm --indirect-cdm >/dev/null 2>&1; then
    print -u2 "Unexpected acceptance of duplicate --indirect-cdm"
    exit 1
fi
"$lab" submission-sample "$inputs" "$shader" "$out/indirect-queue.json" --indirect-cdm
"$lab" cdm "$inputs" "$out/indirect-queue.json" > "$out/indirect-grid.json"
[[ $(plutil -extract 0.mode raw -o - "$out/indirect-grid.json") == 1 ]]
[[ $(plutil -extract 0.localSize raw -o - "$out/indirect-grid.json") == 64 ]]
[[ $(plutil -extract 0.dispatch.threads raw -o - "$out/indirect-grid.json") == 16384 ]]
"$lab" present "$inputs" "$out/indirect-queue.json" "$out/indirect-frame.png" > "$out/indirect-report.json"
[[ $(plutil -extract guest.console raw -o - "$out/indirect-report.json") == DITTGP ]]
[[ $(plutil -extract guest.irqCount raw -o - "$out/indirect-report.json") == 3 ]]
[[ $(plutil -extract completion.event raw -o - "$out/indirect-report.json") == 67 ]]
[[ $(plutil -extract maxExportError raw -o - "$out/indirect-report.json") == 0 ]]
cmp "$out/scalar.png" "$out/indirect-frame.png"
print "Indirect CDM global dimensions matched the direct CPU image"

"$lab" submission-sample "$inputs" "$shader" "$out/chain-queue.json" --chained-cdm
"$lab" cdm "$inputs" "$out/chain-queue.json" > "$out/chain-grid.json"
[[ $(plutil -extract 0.barrierAfter raw -o - "$out/chain-grid.json") == true ]]
[[ $(plutil -extract 1.barrierAfter raw -o - "$out/chain-grid.json") == false ]]
(( $(plutil -extract 1.callSite raw -o - "$out/chain-grid.json") == $(plutil -extract 0.address raw -o - "$out/chain-grid.json") + 36 ))
(( $(plutil -extract 1.address raw -o - "$out/chain-grid.json") == 0x1e7ff4 ))
[[ $(plutil -extract 0.dispatch.outputAddress raw -o - "$out/chain-grid.json") == $(plutil -extract 1.dispatch.inputAddress raw -o - "$out/chain-grid.json") ]]
"$lab" reference "$inputs" "$out/chain-queue.json" "$out/chain-scalar.png" >/dev/null
"$lab" present "$inputs" "$out/chain-queue.json" "$out/chain-frame.png" > "$out/chain-report.json"
[[ $(plutil -extract guest.console raw -o - "$out/chain-report.json") == DITTGP ]]
[[ $(plutil -extract guest.irqCount raw -o - "$out/chain-report.json") == 3 ]]
[[ $(plutil -extract translatedCompute raw -o - "$out/chain-report.json") == 2 ]]
[[ $(plutil -extract translatedCompute.1.cacheHit raw -o - "$out/chain-report.json") == true ]]
[[ $(plutil -extract completion.event raw -o - "$out/chain-report.json") == 67 ]]
cmp "$out/chain-scalar.png" "$out/chain-frame.png"
if cmp -s "$out/scalar.png" "$out/chain-frame.png"; then
    print -u2 "Second CDM launch did not change the gradient"
    exit 1
fi
print "A dependent CDM call changed the gradient and matched the CPU image"

"$lab" geometry-sample "$inputs" "$out/queue.json" "$draw" "$out/geometry.json"
"$lab" graphics-sample "$inputs" "$out/geometry.json" "$out/graphics.json"
"$lab" submit "$inputs" "$out/graphics.json" > "$out/graphics-guest.json"
[[ $(plutil -extract console raw -o - "$out/graphics-guest.json") == DITTGR ]]
"$lab" reference "$inputs" "$out/geometry.json" "$out/ref.png"
"$lab" reference "$inputs" "$out/graphics.json" "$out/raw.png"
cmp "$out/ref.png" "$out/raw.png"
"$lab" present "$inputs" "$out/graphics.json" "$out/present.png" > "$out/graphics-metal.json"
[[ $(plutil -extract guest.console raw -o - "$out/graphics-metal.json") == DITTGRP ]]
[[ $(plutil -extract guest.irqCount raw -o - "$out/graphics-metal.json") == 4 ]]
[[ $(plutil -extract guest.graphicsCompletion.0.event raw -o - "$out/graphics-metal.json") == 17 ]]
[[ $(plutil -extract guest.graphicsCompletion.1.event raw -o - "$out/graphics-metal.json") == 73 ]]
[[ $(plutil -extract privateDraws raw -o - "$out/graphics-metal.json") == 1 ]]
cmp "$out/ref.png" "$out/present.png"
print "TA and 3D queues matched direct VDM replay through DCP"

# The CPU check inside present includes interpolation and sampling. Filtering
# may differ by one UNORM8 level. IOSurface export must always be exact.
for fragment in fill read tex fade tint mix wash pre reverse cap; do
    base="$out/$fragment"
    "$lab" geometry-sample "$inputs" "$out/queue.json" "${draw:h}/draw_$fragment.gpulib" "$base-geometry.json"
    "$lab" graphics-sample "$inputs" "$base-geometry.json" "$base-queues.json"
    "$lab" present "$inputs" "$base-queues.json" "$base-frame.png" > "$base-report.json"
    [[ $(plutil -extract guest.console raw -o - "$base-report.json") == DITTGRP ]]
    [[ $(plutil -extract guest.graphicsCompletion.0.event raw -o - "$base-report.json") == 17 ]]
    [[ $(plutil -extract guest.graphicsCompletion.1.event raw -o - "$base-report.json") == 73 ]]
    [[ $(plutil -extract privateDraws raw -o - "$base-report.json") == 1 ]]
    [[ $(plutil -extract maxExportError raw -o - "$base-report.json") == 0 ]]
    error=$(plutil -extract maxReferenceError raw -o - "$base-report.json")
    [[ $error == 0 || $error == 1 ]]
    print "G14 $fragment DCP swap and export passed, CPU difference $error"
done

for layout in gpu twiddled; do
    base="$out/$layout"
    "$lab" geometry-sample "$inputs" "$out/queue.json" "${draw:h}/draw_tex.gpulib" "$base-geometry.json" "$layout"
    "$lab" graphics-sample "$inputs" "$base-geometry.json" "$base-queues.json"
    "$lab" present "$inputs" "$base-queues.json" "$base-frame.png" > "$base-report.json"
    [[ $(plutil -extract guest.console raw -o - "$base-report.json") == DITTGRP ]]
    [[ $(plutil -extract maxExportError raw -o - "$base-report.json") == 0 ]]
    cmp "$out/tex-frame.png" "$base-frame.png"
    print "G14 $layout and linear texture PNGs matched through DCP"
done

for fragment in fill tex; do
    layout=linear
    if [[ $fragment == tex ]]; then layout=gpu; fi
    for shape in quads u8 u16 u32 strip strip8 strip16 strip32 restart8 restart16 restart32 indirect indirect16 indirectRestart multi rebind; do
        base="$out/$fragment-$shape"
        "$lab" geometry-sample "$inputs" "$out/queue.json" "${draw:h}/draw_$fragment.gpulib" "$base-geometry.json" "$layout" "$shape"
        "$lab" graphics-sample "$inputs" "$base-geometry.json" "$base-queues.json"
        "$lab" present "$inputs" "$base-queues.json" "$base-frame.png" > "$base-report.json"
        [[ $(plutil -extract guest.console raw -o - "$base-report.json") == DITTGRP ]]
        [[ $(plutil -extract guest.irqCount raw -o - "$base-report.json") == 4 ]]
        [[ $(plutil -extract guest.graphicsCompletion raw -o - "$base-report.json") == 2 ]]
        [[ $(plutil -extract guest.graphicsCompletion.0.event raw -o - "$base-report.json") == 17 ]]
        [[ $(plutil -extract guest.graphicsCompletion.1.event raw -o - "$base-report.json") == 73 ]]
        [[ $(plutil -extract privateDraws raw -o - "$base-report.json") == 1 ]]
        [[ $(plutil -extract maxExportError raw -o - "$base-report.json") == 0 ]]
        error=$(plutil -extract maxReferenceError raw -o - "$base-report.json")
        [[ $error == 0 || $error == 1 ]]
        if [[ $shape != quads ]]; then cmp "$out/$fragment-quads-frame.png" "$base-frame.png"; fi
        print "G14 $fragment $shape matched expanded quad output through DCP, CPU difference $error"
    done
    for shape placement in multi linked restart32 linked indirectRestart linked \
            multi called restart32 called indirectRestart called; do
        base="$out/$fragment-$shape-$placement"
        "$lab" geometry-sample "$inputs" "$out/queue.json" "${draw:h}/draw_$fragment.gpulib" "$base-geometry.json" "$layout" "$shape" "--$placement-vdm"
        "$lab" graphics-sample "$inputs" "$base-geometry.json" "$base-queues.json"
        "$lab" present "$inputs" "$base-queues.json" "$base-frame.png" > "$base-report.json"
        cmp "$out/$fragment-$shape-frame.png" "$base-frame.png"
        [[ $(plutil -extract guest.console raw -o - "$base-report.json") == DITTGRP ]]
        [[ $(plutil -extract guest.graphicsCompletion.0.event raw -o - "$base-report.json") == 17 ]]
        [[ $(plutil -extract guest.graphicsCompletion.1.event raw -o - "$base-report.json") == 73 ]]
        [[ $(plutil -extract maxExportError raw -o - "$base-report.json") == 0 ]]
        error=$(plutil -extract maxReferenceError raw -o - "$base-report.json")
        [[ $error == 0 || $error == 1 ]]
        print "G14 $fragment $shape with $placement VDM matched contiguous output, CPU difference $error"
    done
done
