#!/bin/zsh
set -euo pipefail
lab=${1:A}
inputs=${2:A}
shaders=${3:A}
here=${0:a:h}
out=$(mktemp -d "${TMPDIR:-/tmp}/t8110-dcp-timing.XXXXXXXX")
out=${out:A}
trap 'print -ru2 -- "Retained DCP timing reports in $out"' EXIT
cd "$out"
# Keep the six-frame control and compare all display fields before reading the timing log.
args=(dcp-frames-metal "$inputs" "$shaders/vphone_scale.gpulib" "$shaders/draw_tex.gpulib" 6 "$shaders/draw_fill.gpulib"
      --display-wake --called-vdm --indirect-cdm --chained-cdm --frame-compute --storage-timing)
T8110_DCP_TIMING=0 "$lab" "${args[@]}" > default.json 2> default.err
T8110_DCP_TIMING=1 "$lab" "${args[@]}" > timed.json 2> timed.err
[[ ! -s default.err ]]
for f in liveDisplay guest.frameRoute guest.displaySwap guest.graphicsCompletion guest.console guest.event \
         frameChanges bufferVisits surfaceChecks maxReferenceError bootTiming; do
    plutil -extract "$f" xml1 -o default.plist default.json
    plutil -extract "$f" xml1 -o timed.plist timed.json
    cmp default.plist timed.plist
done
print "Verified default and traced six-frame reports"
awk 'sub(/^DCP setup /, "") {print > ("setup" ++s ".json"); next}
     sub(/^DCP stream /, "") {print > "stream.json"; t++}
     END {print "setup count", s+0, "stream count", t+0; exit !(s==2 && t==1 && NR==3)}' timed.err
function get_field() { plutil -extract "$2" raw -o - "$1.json"; }
for n in 1 2; do
    (( $(get_field "setup$n" limitMilliseconds) == 1000 && $(get_field "setup$n" waitAllowanceNanoseconds) == 1000000000 ))
    (( $(get_field "setup$n" layerAllowanceNanoseconds) == 0 && $(get_field "setup$n" runs) > 0 ))
    (( $(get_field "setup$n" elapsedNanoseconds) < 1000000000 + $(get_field "setup$n" waitCreditNanoseconds) ))
done
(( $(get_field stream limitMilliseconds) == 15000 && $(get_field stream runs) > 0 ))
(( $(get_field stream sleepTicks) == $(get_field timed liveDisplay.powerOff.sleepTicks) && $(get_field stream sleepTicks) == 1 ))
for f in layers replies; do
    slowest=$(get_field stream "$f.slowestFrame")
    maximum=$(get_field stream "$f.maximumNanoseconds")
    (( $(get_field stream "$f.count") == 6 && slowest > 0 && slowest <= 6 ))
    (( $(get_field stream "$f.totalNanoseconds") >= maximum && maximum > 0 ))
done
(( $(get_field stream elapsedNanoseconds) >= $(get_field stream layers.totalNanoseconds) + $(get_field stream replies.totalNanoseconds) ))
count=$(get_field stream timerSamples)
(( count >= 6 ))
previous=0
steps=()
for ((i=0; i<count; i++)); do
    key="timerSamples.$i"
    step=$(get_field stream "$key.step")
    elapsed=$(get_field stream "$key.elapsedNanoseconds")
    (( elapsed >= previous && elapsed <= $(get_field stream elapsedNanoseconds) ))
    previous=$elapsed
    if [[ $step == wait || $step == claim ]]; then
        plutil -extract "$key.remainingTicks" raw -o - stream.json >/dev/null
        plutil -extract "$key.compareTicksFromStart" raw -o - stream.json >/dev/null
    fi
    if [[ $step == program ]]; then continue; fi
    if [[ $step == wait ]]; then start=$i; fi
    steps+=("$step")
done
[[ "$steps" == "firstReply lastReply wait claim disable sleep" ]]
for f in claims disables; do
    (( $(get_field stream "timerSamples.$((count-1)).$f") - $(get_field stream "timerSamples.$start.$f") == 1 ))
done
print "Verified independent setup timing, layer and reply callbacks and the sleep timer boundaries"
rm "$out"/{default,timed}.{json,err,plist} "$out"/{setup1,setup2,stream}.json
cd "$here"
rmdir "$out"
trap - EXIT
