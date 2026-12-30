#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
if (( $# == 3 )); then shaders=${3:a}; fi
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-storage-readiness.XXXXXXXX")
function finish_readiness() {
    if (( $? != 0 )); then
        print -u2 "Retained ANS readiness reports in $out"
        return
    fi
    rm -f "$out"/{control,probe}.json "$out"/{control,probe}.plist
    rm -f "$out"/{storage-readiness,storage-readiness-late-iop}.plist
    rmdir "$out"
}
trap finish_readiness EXIT

function probe_field() { plutil -extract "$1" raw -o - "$out/probe.json"; }
function compare_readiness_fields() {
    local field run
    for field in "$@"; do
        for run in control probe; do
            plutil -extract "$field" xml1 -o "$out/$run.plist" "$out/$run.json"
        done
        if ! cmp -s "$out/control.plist" "$out/probe.plist"; then
            print -u2 "Different $field in $mode"
            exit 1
        fi
    done
}
function check_status() {
    local index=$1
    local key="readiness.boot.$index"
    [[ $(probe_field "$key.running") == "$2" ]]
    (( $(probe_field "$key.iopPower") == $3 ))
    (( $(probe_field "$key.version") == $4 ))
    [[ $(probe_field "$key.mapped") == "$5" ]]
    (( $(probe_field "$key.apPower") == $6 ))
    (( $(probe_field "$key.status") == $7 ))
}

"$lab" storage-startup "$inputs" > "$out/control.json"
if plutil -type readiness "$out/control.json" >/dev/null 2>&1; then
    print -u2 "Unexpected readiness samples in storage-startup"
    exit 1
fi
fields=(treeCheck handoff checkedBytes checkedRegions console timerCount event comparedTreeBytes
        storage irqCount ansRoute startup cluster.acknowledged)
for ((i=0; i<6; i++)); do fields+=("cluster.cores.$i.storageBlocks"); done
baseline=$(plutil -extract mmio raw -o - "$out/control.json")
for mode in storage-readiness storage-readiness-late-iop; do
    "$lab" "$mode" "$inputs" > "$out/probe.json"
    compare_readiness_fields "${fields[@]}"
    (( $(probe_field mmio) == baseline + 6 && $(probe_field cluster.acknowledged) == 192 ))
    (( $(probe_field readiness.boot) == 6 && $(probe_field readiness.csts) == 3 ))
    check_status 0 false 0 0 false 0 0
    check_status 1 true 0 0 false 0 0
    if [[ $mode == storage-readiness ]]; then
        check_status 2 true 32 0 false 0 0
        check_status 3 true 32 12 false 0 0
        check_status 4 true 32 12 true 0 0
    else
        check_status 2 true 0 12 false 0 0
        check_status 3 true 0 12 true 0 0
        check_status 4 true 0 12 true 32 0
    fi
    check_status 5 true 32 12 true 32 0xDE71CE55
    (( $(probe_field readiness.csts.0) == 0 && $(probe_field readiness.csts.1) == 1 ))
    (( $(probe_field readiness.csts.2) == 0 ))
    plutil -extract readiness xml1 -o "$out/$mode.plist" "$out/probe.json"
    print "Verified $mode with six boot samples, CSTS 0/1/0 and $(probe_field storage.blocks) blocks"
done

# An optional shader directory repeats the checks with a live display.
if (( $# != 3 )); then exit 0; fi
for frames option in 6 --display-wake 82 --display-redraw-modes; do
    args=(dcp-frames-metal "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib"
          "$frames" "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm --frame-compute)
    "$lab" "${args[@]}" --storage-startup > "$out/control.json"
    baseline=$(plutil -extract guest.mmio raw -o - "$out/control.json")
    for mode in storage-readiness storage-readiness-late-iop; do
        "$lab" "${args[@]}" "--$mode" > "$out/probe.json"
        plutil -extract guest.readiness xml1 -o - "$out/probe.json" | cmp - "$out/$mode.plist"
        compare_readiness_fields "${(@)fields/#/guest.}" guest.frameRoute guest.displaySwap guest.graphicsCompletion \
            bufferVisits frameChanges surfaceChecks maxReferenceError bootTiming liveDisplay
        (( $(probe_field guest.mmio) == baseline + 6 && $(probe_field guest.cluster.acknowledged) == 192 ))
        (( $(probe_field liveDisplay.replies) == frames && $(probe_field surfaceChecks) == frames ))
        (( $(probe_field maxReferenceError) <= 1 ))
        print "Verified $mode against storage-startup at $frames frames ($option)"
    done
done
