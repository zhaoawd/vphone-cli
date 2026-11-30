#!/bin/zsh
# Rebuild each timeline from the VM receipts, native PNGs, source grids and recorder pixels.
set -euo pipefail
src=${0:a:h}
lab=${1:A}
reader=${2:A}
out=${3:A}
[[ -d "$lab/runs" && -x "$reader" && ! -e "$out" ]]
mkdir "$out"
node "$src/test.mjs"
for tag in owned2 owned3 owned4 ownedpair{1,2,3} ownedrate{1,2,3} ownedtracked; do
    round="$lab/runs/watch-recording-$tag-ref1-B/round-1"
    node "$src/align.mjs" "$round" > "$out/$tag.json"
done
jq -se '[.[].boot]|unique|length==10' "$out"/owned*.json >/dev/null
jq -e '.rows[]|select(.name=="0-2-open")|
    any(.reversals[]; .afterRelease and .from==175 and .to==174) and
    ([.surfaces[]|select(.held)|.id]==[175]) and
    ([.native[]|select(.panel==7 and (.id==174 or .id==175))|.id]|index([174,175,174])!=null)' "$out/owned4.json" >/dev/null
for tag in ownedpair1 ownedrate1; do
    round="$lab/runs/watch-recording-$tag-ref1-B/round-1"
    node "$src/compare.mjs" "$round" "$out/$tag.json" 0-2-open > "$out/bits-$tag.json"
done
jq -e '.reversal.from==165 and .reversal.to==164 and
    any(.layers[];.role=="mask" and .sample==2 and .id==164) and
    any(.layers[];.role=="portal" and .sample==2 and .id==null and
      (.bits[0].normalAndInverse|all(.[];.>100 and .<145)))' "$out/bits-ownedpair1.json" >/dev/null
jq -e '.reversal.from==333 and .reversal.to==332 and any(.native[];.panel==7 and .id==332) and
    any(.layers[];.role=="mask" and .sample==3 and .id==332)' "$out/bits-ownedrate1.json" >/dev/null
round="$lab/runs/watch-recording-safaripair1-ref1-B/round-1"
node "$src/../f5-opening-layer-pixels.mjs" "$round" "$reader" "$out/safari-layers" --direct-cut-pair
node "$src/safari-source.mjs" "$round" "$out/safari-layers/aligned.json" > "$out/safari-source.json"
print 'Verified owned-app timelines and the separate Safari 193 to 192 source comparison.'
