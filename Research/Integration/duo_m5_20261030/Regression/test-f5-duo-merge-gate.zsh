#!/bin/zsh
# With no arguments, check receipt admission. With an archive, also replay the nine known Safari flashes.
set -euo pipefail
reg=${0:a:h}
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
rounds=("$fixture"/{1,2,3}/round)
mkdir -p "${rounds[@]}"
expected=$(print -n fixture-before | shasum -a 256 | cut -d' ' -f1)
different=$(print -n fixture-after | shasum -a 256 | cut -d' ' -f1)
jq -n --arg hash "$expected" '{result: {boot_session_uuid:"fixture-1", udid:"duo", ios_build:"test",
    agent:{binary_hash:$hash}}}' > "$fixture/1/device.json"
receipt() {
    jq -n --args '$ARGS.positional | {result:{libraries: map({name:"libvphonefolddisplay.dylib", sha256:.})}}' "$@"
}
check_failure() {
    local message=$1 rc=0
    shift
    node "$reg/f5-duo-merge-gate.mjs" "$@" > "$fixture/gate.log" 2>&1 || rc=$?
    if [[ $rc != 1 ]] || ! grep -Fq "$message" "$fixture/gate.log"; then
        cat "$fixture/gate.log" >&2
        return 1
    fi
}
receipt "$expected" > "$fixture/1/environment.json"
diagnostic=(--diagnose-round "$rounds[1]")
# Only receipt files exist. A request for clock.json means their checks passed.
check_failure 'environment-after.json' "${rounds[@]}"
check_failure 'clock.json' "${diagnostic[@]}"
check_failure 'environment-after.json' --expected-fold-hash "$expected" "${diagnostic[@]}"
check_failure 'Unexpected FoldDisplay hash before recording' --expected-fold-hash "$different" "${rounds[@]}"
receipt "$different" > "$fixture/1/environment-after.json"
check_failure 'Unexpected FoldDisplay hash after recording' "${rounds[@]}"
check_failure 'Unexpected FoldDisplay hash after recording' --expected-fold-hash "$expected" "${diagnostic[@]}"
receipt "$expected" "$expected" > "$fixture/1/environment-after.json"
check_failure 'Unexpected FoldDisplay hash after recording' "${rounds[@]}"
receipt "$expected" > "$fixture/1/environment-after.json"
check_failure 'clock.json' "${rounds[@]}"
check_failure 'clock.json' --expected-fold-hash "$expected" "${rounds[@]}"
print 'FoldDisplay recording receipt checks passed'
(( $# )) || exit 0

lab=${1:A}
out=${2:?Expected a new output directory}
mkdir "$out"
rounds=("$lab"/runs/watch-recording-c26-{1,2,3}/round-1)
for i in {1..3}; do
    rc=0
    node "$reg/f5-duo-merge-gate.mjs" --diagnose-round "$rounds[$i]" > "$out/round-$i.json" || rc=$?
    [[ $rc == 1 ]]
done
# These historical observations can be replayed without post-recording receipts.
jq -se '
    select(length==3 and all(.[]; .mode=="diagnostic" and .total==6) and
        ([.[].reports[].boot] | unique | length)==3 and ([.[].guest] | unique | length)==1) |
    {mode:"diagnostic", guest:.[0].guest, total:(map(.total)|add), passed:(map(.passed)|add), reports:[.[].reports[]]}
' "$out"/round-{1,2,3}.json > "$out/report.json"
jq -e '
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
