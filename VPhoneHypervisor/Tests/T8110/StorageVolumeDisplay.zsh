#!/bin/zsh
set -euo pipefail

# Run only from StorageVolume.zsh with its freshly created fixture.
lab=${1:a}
inputs=${2:a}
shaders=${3:a}
out=${4:a}
cd "${0:a:h}"

for flag in --storage-volume --storage-volume-endpoint= --storage-volume-ap-first --storage-timing="$out/test.img"; do
    result=0
    "$lab" dcp-frames-metal "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" 6 \
        --display-wake "$flag" > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    [[ $result == 1 && ! -s "$out/rejected.json" ]]
    grep -Fxq "vphone-t8110-lab: Invalid frame option $flag" "$out/rejected.err"
done
print "Verified missing or misplaced volume arguments"

function read_joint_field() { plutil -extract "$1" raw -o - "$out/joined.json"; }
function compare_joint_field() {
    plutil -extract "$1" xml1 -o "$out/volume.plist" "$out/$2.json"
    plutil -extract "$3" xml1 -o "$out/control.plist" "$out/joined.json"
    cmp "$out/volume.plist" "$out/control.plist"
}

# Compare the common fields against the first endpoint run after checking
# the mask observations, IPI counts and per-core slices separately.
function check_volume_sequence() {
    local variant=$1 run=$2 field program
    local reference="$out/sequence.plist" candidate="$out/volume.plist"
    (( $(read_joint_field gpuMilliseconds.samples) == frames ))
    (( $(read_joint_field warmFrameMilliseconds.samples) == frames - $(read_joint_field comparisons) ))
    plutil -convert xml1 -o "$candidate" "$out/joined.json"
    for field in elapsedSeconds gpuMilliseconds warmFrameMilliseconds; do plutil -remove "$field" "$candidate"; done
    if (( run == 1 )); then
        [[ $variant == endpoint ]]
        cp "$candidate" "$reference"
    fi
    local mmio=$(plutil -extract guest.mmio raw -o - "$reference")
    if [[ $variant == masked ]]; then
        (( $(read_joint_field guest.mmio) == mmio + 3 ))
        plutil -replace guest.mmio -integer "$mmio" "$candidate"
        plutil -remove guest.timing.eventsAtMask "$candidate"
        plutil -remove guest.timing.firstPolledBytes "$candidate"
    elif [[ $variant == smp ]]; then
        program=$(plutil -extract guest.program raw -o - "$reference")
        [[ $(read_joint_field guest.program) == "$program with SMP readback" ]]
        plutil -replace guest.program -string "$program" "$candidate"
        plutil -remove guest.cluster "$candidate"
    fi
    diff -u "$reference" "$candidate"
    print "Sequence $run $variant events=$(read_joint_field guest.irqCount) mmio=$(read_joint_field guest.mmio)" \
          "samples=$(read_joint_field warmFrameMilliseconds.samples) p50ms=$(read_joint_field warmFrameMilliseconds.p50)" \
          "p95ms=$(read_joint_field warmFrameMilliseconds.p95) elapsed=$(read_joint_field elapsedSeconds)"
}

cases=(6 --display-wake 82 --display-redraw-modes)
if [[ ${5:-} == --sequence ]]; then cases+=(1024 --display-redraw-modes); fi
for frames option in "${cases[@]}"; do
    args=(dcp-frames-metal "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib"
          "$frames" "$shaders/draw_fill.gpulib" "$option" --called-vdm --indirect-cdm --chained-cdm --frame-compute)
    "$lab" "${args[@]}" --storage-timing > "$out/display.json"
    profiles=(volume endpoint ap-first masked smp)
    if (( frames == 1024 )); then
        # Each profile runs once in each position across three rounds.
        profiles=(endpoint masked smp   masked smp endpoint   smp endpoint masked)
    fi
    index=0
    for profile in "${profiles[@]}"; do
        (( ++index ))
        flag=--storage-volume
        if [[ $profile != volume ]]; then flag+="-$profile"; fi
        "$lab" "${args[@]}" "$flag=$out/test.img" > "$out/joined.json"
        for field in volume timing ansRoute startup treeCheck checkedBytes handoff; do
            compare_joint_field "$field" "$profile" "guest.$field"
        done
        if [[ $profile == smp ]]; then
            for field in acknowledged rounds local global; do
                compare_joint_field "cluster.$field" smp "guest.cluster.$field"
            done
            for ((i=0; i<6; i++)); do
                compare_joint_field "cluster.cores.$i.volume" smp "guest.cluster.cores.$i.volume"
                (( $(read_joint_field "guest.cluster.cores.$i.received") == 32 ))
            done
        fi
        for field in guest.frameRoute guest.displaySwap guest.graphicsCompletion guest.console guest.event \
                     liveDisplay bufferVisits frameChanges surfaceChecks maxReferenceError bootTiming; do
            compare_joint_field "$field" display "$field"
        done
        end=$(plutil -extract irqCount raw -o - "$out/$profile.json")
        (( $(read_joint_field guest.deviceEvents.lastRead) == end ))
        (( $(read_joint_field guest.deviceEvents.firstCompute) == end + 1 ))
        (( $(read_joint_field guest.deviceEvents.firstDraw) == end + 2 ))
        (( $(read_joint_field guest.deviceEvents.firstSwap) == end + 3 ))
        (( $(read_joint_field guest.irqCount) == end + 3 * frames ))
        (( $(read_joint_field guest.computeSubmissions) == frames && $(read_joint_field liveDisplay.replies) == frames ))
        (( $(read_joint_field surfaceChecks) == frames && $(read_joint_field maxReferenceError) <= 1 ))
        if (( frames == 1024 )); then check_volume_sequence "$profile" "$index"; fi
        print "Verified $flag through the first G14 compute/draw and DCP swap, then $frames frames ($option)"
    done
done
