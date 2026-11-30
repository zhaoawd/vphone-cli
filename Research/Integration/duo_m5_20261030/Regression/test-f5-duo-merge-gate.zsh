#!/bin/zsh
# Replay the nine known Safari flashes. Keep the original native failure visible.
set -euo pipefail
reg=${0:a:h}
lab=${1:A}
out=${2:?Expected a new output directory}
mkdir "$out"
rounds=("$lab"/runs/watch-recording-c26-{1,2,3}/round-1)
rc=0
node "$reg/f5-duo-merge-gate.mjs" "${rounds[@]}" > "$out/report.json" || rc=$?
[[ $rc == 1 ]]
jq -e '
    .mode=="merge" and .total==18 and
    ([.reports[].trials[]|select((.failures - ["page_counter_reversed","page_counter_unverified"])==[])]|length)==9 and
    .passed==([.reports[].trials[]|select(.failures==[])]|length) and
    ([.reports[].controlHits]==[6,5,5]) and
    ([.reports[].trials[]|select(.homeFrames)|(.homeFrames|length)]==[16,20,11,14,19,11,14,16,13]) and
    all(.reports[].trials[]|select(.homeFrames); .failures|index("safari_home_screen_visible")!=null) and
    all(.reports[].trials[]; .pageCounter as $p |
        $p.frames==($p.readable+$p.unreadable) and
        ((.failures|index("page_counter_reversed")!=null)==(($p.reversals|length)>0)) and
        ((.failures|index("page_counter_unverified")!=null)==($p.readablePairs==0))) and
    ([.reports[].trials[]|.failures[]|select(.!="safari_home_screen_visible" and
        .!="page_counter_reversed" and .!="page_counter_unverified")]==["source_update_unverified"]) and
    (.reports[1].trials[]|select(.name=="0-2-open")|.failures|index("source_update_unverified")!=null)
' "$out/report.json"
if node "$reg/f5-duo-merge-gate.mjs" "$rounds[1]" "$rounds[1]" "$rounds[3]" > "$out/duplicate.log" 2>&1; then
    exit 1
fi
rg -q 'Repeated round directory' "$out/duplicate.log"

# A candidate can be installed and replaced again before the recorder starts.
# Check both guest receipts before processing any movie frames.
fixture="$out/hash-fixture"
mkdir -p "$fixture/round"
cp "$rounds[1]/../device.json" "$rounds[1]/../environment.json" "$fixture/"
expected=$(jq -er '.result.libraries[] | select(.name=="libvphonefolddisplay.dylib").sha256' "$fixture/environment.json")
different=$(print -n "$expected" | shasum -a 256 | cut -d' ' -f1)
for phase in before after; do
    hash=$different
    if [[ "$phase" == after ]]; then
        hash=$expected
        jq --arg sha "$different" '(.result.libraries[] | select(.name=="libvphonefolddisplay.dylib").sha256)=$sha' \
            "$fixture/environment.json" > "$fixture/environment-after.json"
    fi
    if node "$reg/f5-duo-merge-gate.mjs" --diagnose-round --expected-fold-hash "$hash" "$fixture/round" > "$out/hash-$phase.log" 2>&1; then
        exit 1
    fi
    rg -q "Unexpected FoldDisplay hash $phase recording" "$out/hash-$phase.log"
done
