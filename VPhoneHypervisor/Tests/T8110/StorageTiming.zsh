#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
if [[ -n ${T8110_SHADERS:-} ]]; then shaders=${T8110_SHADERS:a}; fi
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-ans-timing.XXXXXXXX")
function finish_storage_timing() {
    if (( $? != 0 )); then
        print -u2 "Retained storage timing reports in $out"
        return
    fi
    rm -f "$out"/{control,timed,rejected}.json "$out"/{control,timed,first}.plist "$out/rejected.err"
    rmdir "$out"
}
trap finish_storage_timing EXIT

function timing_field() { plutil -extract "$1" raw -o - "$out/timed.json"; }
function timing_values() {
    local key=$1 index=0 expected
    shift
    [[ $(timing_field "$key") == "$#" ]]
    for expected in "$@"; do
        [[ $(timing_field "$key.$index") == "$expected" ]]
        (( ++index ))
    done
}
"$lab" storage-readiness "$inputs" > "$out/control.json"
"$lab" storage-timing "$inputs" > "$out/timed.json"
if plutil -type timing "$out/control.json" >/dev/null 2>&1; then
    print -u2 "Unexpected timing report from immediate control"
    exit 1
fi
fields=(treeCheck handoff checkedBytes checkedRegions console timerCount event comparedTreeBytes
        storage irqCount ansRoute startup cluster.acknowledged)
for ((i=0; i<6; i++)); do fields+=("cluster.cores.$i.storageBlocks"); done
function compare_timing_fields() {
    local key mode
    for key in "$@"; do
        for mode in control timed; do
            plutil -extract "$key" xml1 -o "$out/$mode.plist" "$out/$mode.json"
        done
        if ! cmp -s "$out/control.plist" "$out/timed.plist"; then
            print -u2 "Different $key after delayed ANS startup"
            exit 1
        fi
    done
}
compare_timing_fields "${fields[@]}"
baseline=$(plutil -extract mmio raw -o - "$out/control.json")
(( $(timing_field mmio) == baseline + 5 && $(timing_field cluster.acknowledged) == 192 ))
timing_values timing.bootStatus 0 0 $((0xDE71CE55))
timing_values timing.csts 0 0 0 0 1 0
timing_values timing.adminOpcodes 6 6 9 10 5 1
timing_values timing.adminEvents 2 3 4 5 6 7
timing_values timing.steps 2 3 4
[[ $(timing_field timing.firstBlocks) == 32 && $(timing_field timing.firstEvent) == 8 ]]
[[ $(timing_field timing.firstHead) == 1 && $(timing_field timing.rearmed) == true ]]
(( $(timing_field timing.firstComparedBytes) == 32 * 4096 ))
print "Verified delayed boot, controller enable, six admin IRQs and 32 blocks before the first read IRQ"

# Use the original full comparison to locate the changed word independently.
for mode in storage-handoff-range storage-timing-range; do
    if "$lab" "$mode" "$inputs" > "$out/rejected.json" 2> "$out/rejected.err"; then
        print -u2 "EL1 accepted a different RAM range in $mode"
        exit 1
    fi
    [[ ! -s "$out/rejected.json" ]]
    if [[ $mode == storage-handoff-range ]]; then
        grep -Eqx 'vphone-t8110-lab: ANS DeviceTree mismatch in word at byte [0-9]+' "$out/rejected.err"
        offset=$(awk '{print $NF}' "$out/rejected.err")
        (( offset > 0 && offset % 8 == 0 && offset < 32 * 4096 ))
    else
        grep -Fxq "vphone-t8110-lab: ANS first read mismatch before queue deletion at byte $offset" "$out/rejected.err"
    fi
done
print "Verified first read rejection at byte $offset before queue deletion"

for phase in boot enable read; do
    if "$lab" "storage-timing-timeout-$phase" "$inputs" > "$out/rejected.json" 2> "$out/rejected.err"; then
        print -u2 "EL1 accepted an overdue ANS $phase"
        exit 1
    fi
    [[ ! -s "$out/rejected.json" ]]
    grep -Fxq "vphone-t8110-lab: EL1 ANS $phase timeout after 4 steps" "$out/rejected.err"
    print "Verified EL1 $phase timeout with no premature data or IRQ"
done

if [[ -z ${shaders:-} ]]; then exit 0; fi
plutil -extract timing xml1 -o "$out/first.plist" "$out/timed.json"
for frames option in 6 --display-wake 82 --display-redraw-modes; do
    args=(dcp-frames-metal "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib"
          "$frames" "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm --frame-compute)
    "$lab" "${args[@]}" --storage-readiness > "$out/control.json"
    "$lab" "${args[@]}" --storage-timing > "$out/timed.json"
    plutil -extract guest.timing xml1 -o - "$out/timed.json" | cmp - "$out/first.plist"
    compare_timing_fields "${(@)fields/#/guest.}" guest.frameRoute guest.displaySwap guest.graphicsCompletion \
        liveDisplay bufferVisits frameChanges surfaceChecks maxReferenceError bootTiming
    baseline=$(plutil -extract guest.mmio raw -o - "$out/control.json")
    (( $(timing_field guest.mmio) == baseline + 5 && $(timing_field guest.cluster.acknowledged) == 192 ))
    (( $(timing_field liveDisplay.replies) == frames && $(timing_field surfaceChecks) == frames ))
    (( $(timing_field maxReferenceError) <= 1 ))
    print "Verified the same first read and acknowledgment at $frames frames ($option)"
done
