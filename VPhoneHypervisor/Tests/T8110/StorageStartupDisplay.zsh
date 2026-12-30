#!/bin/zsh
set -euo pipefail

# Compare each live display sequence with and without the ANS window checks.
lab=${1:a}
inputs=${2:a}
shaders=${3:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-startup-display.XXXXXXXX")
function finish_startup_display() {
    if (( $? != 0 )); then
        print -u2 "Retained $option ($frames frames) reports in $out"
        return
    fi
    rm -f "$out"/{route,startup}.json "$out"/{route,startup}.plist "$out"/rejected.err
    rmdir "$out"
}
trap finish_startup_display EXIT

function startup_field() {
    plutil -extract "$1" raw -o - "$out/startup.json"
}
for frames option in 2 --display-stream 6 --display-wake 82 --display-redraw-modes; do
    args=(dcp-frames-metal "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib"
          "$frames" "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm)
    if (( frames > 2 )); then args+=(--frame-compute); fi
    if (( frames == 2 )); then
        for window in asc nvme; do
            flag=--storage-startup-wrong-$window
            if "$lab" "${args[@]}" "$flag" >/dev/null 2>"$out/rejected.err"; then
                print -u2 "Unexpected acceptance of $flag with a display stream"
                exit 1
            fi
            grep -Fxq "vphone-t8110-lab: Invalid frame option $flag" "$out/rejected.err"
        done
    fi
    # A failure in the control must not leave a startup report from the previous pair.
    : > "$out/startup.json"
    for mode in route startup; do
        "$lab" "${args[@]}" "--storage-$mode" > "$out/$mode.json"
    done
    if plutil -type guest.startup "$out/route.json" >/dev/null 2>&1; then
        print -u2 "Unexpected ANS startup report in the route control"
        exit 1
    fi
    (( $(startup_field guest.startup.ans.gate) == 102 ))
    (( $(startup_field guest.startup.ans.base) == 0x277400000 ))
    (( $(startup_field guest.startup.nvme) == 0x27bcc0000 ))
    (( $(startup_field guest.cluster.acknowledged) == 192 ))
    (( $(startup_field liveDisplay.replies) == frames ))
    (( $(startup_field guest.displaySwap.id) == frames ))
    (( $(startup_field surfaceChecks) == frames && $(startup_field maxReferenceError) <= 1 ))
    for field in guest.treeCheck guest.handoff guest.checkedRegions guest.checkedBytes guest.comparedTreeBytes \
            guest.ansRoute guest.frameRoute guest.storage guest.cluster.acknowledged guest.console guest.mmio \
            guest.irqCount guest.timerCount guest.event guest.displaySwap guest.graphicsCompletion \
            bufferVisits frameChanges surfaceChecks maxReferenceError bootTiming liveDisplay; do
        for mode in route startup; do
            plutil -extract "$field" xml1 -o "$out/$mode.plist" "$out/$mode.json"
        done
        if ! cmp -s "$out/route.plist" "$out/startup.plist"; then
            print -u2 "Different $field with --storage-startup"
            exit 1
        fi
    done
    print "Verified ANS startup against the route control at $frames frames ($option)"
done
