#!/bin/zsh
# Check the diagnostic fixture against the calibrated Home frame intervals.
set -euo pipefail
reg=${0:a:h}
round=${1:?Expected the recorded viewport round}
out=${2:?Expected a new output directory}
mkdir "$out"
rc=0
node "$reg/f5-duo-merge-gate.mjs" --diagnose-round "$round" > "$out/report.json" || rc=$?
[[ $rc == 1 ]]
jq -e '.mode=="diagnostic" and .reports[0].controlHits>0 and
    ([.reports[0].trials[]|select(.homeFrames)|(.homeFrames|length)]==[13,20,14])' "$out/report.json"
node "$reg/f5-safari-viewport-report.mjs" "$out/report.json" > "$out/timing.json"
jq -e 'length==3 and
    all(.[];.before.viewport=="382x580" and .after.viewport=="669x825") and
    all(.[].receivedDuringHome[];.visibility=="visible" and .viewport=="669x825" and .visual=="669x825") and
    ([.[].receivedDuringHome|map(.tick)]==[[49,50,51,52],[180,181,182,183,184],[312,313,314,315]])' "$out/timing.json"
