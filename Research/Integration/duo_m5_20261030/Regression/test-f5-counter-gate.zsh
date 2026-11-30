#!/bin/zsh
# Exercise the formal entry point on the three calibrated November 30 movies.
set -euo pipefail
reg=${0:a:h}
archive=${1:?Expected calibrated fold evidence root}
out=${2:?Expected a new output directory}
mkdir "$out"
hash=b082e81a8b03ccf5a5646756db44f4a3dab775e1290e3a448cce6d4d1e1b63c9
rounds=("$archive"/runs/watch-recording-calibrated-{1,2,3}/round-1)
rc=0
node "$reg/f5-duo-merge-gate.mjs" --expected-fold-hash "$hash" "${rounds[@]}" > "$out/report.json" || rc=$?
[[ $rc == 1 ]]
jq -se '
    .[0] as $old | .[1] as $new |
    $old.passed==16 and $new.passed==14 and $new.total==18 and
    [$old.reports[].boot]==[$new.reports[].boot] and
    [$old.reports[].trials[]|[.name,.failures,.homeFrames]]==
      [$new.reports[].trials[]|[.name,.failures-["page_counter_reversed"],.homeFrames]] and
    [$new.reports[].controlHits]==[14,12,12] and
    ([$new.reports[].trials[] | select(.failures|index("page_counter_reversed")) |
       [.name,(.pageCounter.reversals|map([.from,.to]))]]==
       [["0-2-open",[[193,192]]],["0-1-open",[[51,50]]],["0-3-open",[[342,341]]]]) and
    all($new.reports[].trials[];.pageCounter |
        .readablePairs>0 and .frames==(.unreadable+.readable) and
        .longestPlateauMs==([0,.plateaus[].spanMs]|max)) and
    ($new.reports[2].trials[]|select(.name=="0-3-open")|
        .pageCounter.unreadable==0 and (.pageCounter.longestPlateauMs|round)==935)
' "$archive/acceptance.json" "$out/report.json"

# Use the real first boot but remove every possible positive page receipt.
# Leave the movie, timestamps and frame-by-frame home detection intact.
fixture="${out:A}/no-matching-page"
base="${rounds[1]:A}"
mkdir -p "$fixture/round/motion"
for item in device environment environment-after; do ln -s "${base:h}/$item.json" "$fixture/$item.json"; done
for item in "$base"/*; do
    [[ ${item:t} == motion ]] || ln -s "$item" "$fixture/round/${item:t}"
done
for item in "$base"/motion/*; do
    [[ ${item:t} == ticks.tsv ]] || ln -s "$item" "$fixture/round/motion/${item:t}"
done
awk -F '\t' 'BEGIN {OFS="\t"} {print $1,$2+1000000}' "$base/motion/ticks.tsv" > "$fixture/round/motion/ticks.tsv"
rc=0
node "$reg/f5-duo-merge-gate.mjs" --diagnose-round --expected-fold-hash "$hash" "$fixture/round" > "$fixture/report.json" || rc=$?
[[ $rc == 1 ]]
jq -e '.passed==0 and .total==6 and all(.reports[0].trials[];
    .failures==["page_counter_unverified"] and .pageCounter.readable==0 and
    .pageCounter.unreadable==.pageCounter.frames and .pageCounter.reversals==[])' "$fixture/report.json"
