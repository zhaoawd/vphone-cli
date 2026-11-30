#!/bin/zsh
# Replay the four recorded phases of the second Safari opening on three B-arm boots.
set -euo pipefail
reg=${0:a:h}
lab=${1:A}
out=${2:A}
[[ $# == 2 ]]
mkdir "$out"
hash=5e23dea552ea009d66f4879f967ca1dc2f501dac32801f56da4f546e1f103b1b
swiftc -parse-as-library "$reg/F5AnimationFrames.swift" -o "$out/read-frames"
for n in 1 2 3; do
    run="$lab/runs/watch-recording-tree$n-B"
    round="$run/round-1"
    for receipt in environment environment-after; do
        jq -e --arg sha "$hash" '.result.root_read_only and
            ([.result.libraries[] | select(.name=="libvphonefolddisplay.dylib").sha256] == [$sha])' "$run/$receipt.json" >/dev/null
    done
    node "$reg/f5-inner-window-tree.mjs" "$round" > "$out/tree-$n.json"
    jq -e 'all(.phases[];
        any(.windows[]; .class=="SBMainSwitcherWindow" and .display==7 and .context>0) and
        any(.candidates[]; .contents=="CASlotProxy" and (.classes|index("SBContinuousFoldResizeMorphOverlayView"))!=null) and
        any(.candidates[]; .classes[0]=="SBSwitcherSnapshotImageView" and .presentationAlpha==0))' "$out/tree-$n.json" >/dev/null
    jq '{trials:[{name:.trial,repeatedMovieLuma:[.phases[] | select(.movieFrames|length>0) |
        {start:.movieFrames[0],end:.movieFrames[-1],containedGuestRequests:[],containedOutgoingRequests:[]}]}]}' \
        "$out/tree-$n.json" > "$out/windows-$n.json"
    "$out/read-frames" "$round" --report "$out/windows-$n.json" "$round"/motion/samples/0-2-open/guest-<->.png(n) > "$out/digits-$n.json"
    node "$reg/f5-opening-reversals.mjs" "$round" "$out/read-frames" > "$out/counters-$n.json"
    jq -e '.openings[] | select(.trial=="0-2-open") |
        .observation.readablePairs>0 and (.reversals|length)==0' "$out/counters-$n.json" >/dev/null
done
jq -es '[.[].boot]|unique|length==3' "$out"/tree-{1,2,3}.json >/dev/null
print 'Verified four local layer trees per opening on three distinct cold boots.'
