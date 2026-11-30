#!/bin/zsh
# Re-read timing, submitted surfaces, and MOV pixels for the two direct-cut candidates.
set -euo pipefail
reg=${0:a:h}
lab=${1:?Expected a directory containing direct-gate.json and direct-ready-gate.json}
out=${2:?Expected a new output directory}
mkdir "$out"
for candidate in direct direct-ready; do
    gate="$lab/$candidate-gate.json"
    jq -e '.mode=="merge" and .total==18 and .passed<.total and
        (.reports|length)==3 and all(.reports[]; .controlHits>0)' "$gate" >/dev/null
    node "$reg/f5-direct-cut-report.mjs" "$gate" > "$out/$candidate.json"
done
jq -se '(add|length)==36 and (add|map(.boot)|unique|length)==6' "$out/direct.json" "$out/direct-ready.json" >/dev/null
jq -e 'length==18 and all(.[];.installed and .released and .lastSurfaceMatches and
    .containedFrames>0 and .containedFrames==.framesMatchingLastGrid) and
    (map(select(.failures==[]))|length)==4 and (map(.containedFrames)|add)==303 and
    ([.[]|select(.name|endswith("open"))|.reversals[]]|length)==0 and
    ([.[].reversals[]|[.from,.to]]==[[266,265]]) and
    (map(.home)|add)==0 and (map(.dark)|add)==0 and (map(.scanned)|add)==2646' "$out/direct.json"
jq -e 'length==18 and all(.[];.installed and .released and .lastSurfaceMatches and
    .containedFrames==.framesMatchingLastGrid) and (map(.containedFrames)|add)==162 and
    (map(select(.failures==[]))|length)==1 and (map(.reversals|length)|add)==6 and
    (map(.reversalsAfterRelease|length)|add)==5 and (map(.scanned)|add)==2619 and
    (map(.home)|add)==0 and (map(.dark)|add)==0 and any(.[];.name=="0-1-open" and any(.reversalsAfterRelease[]?;.from==51 and .to==50)) and
    any(.[];.name=="0-3-open" and any(.reversalsAfterRelease[]?;.from==347 and .to==346))' "$out/direct-ready.json"
