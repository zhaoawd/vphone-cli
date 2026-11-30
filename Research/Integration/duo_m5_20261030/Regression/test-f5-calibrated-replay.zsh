#!/bin/zsh
# Replay three cold boots of the November 30 early-capture candidate.
set -euo pipefail
reg=${0:a:h}
root=${1:?Expected the calibrated fold evidence directory}
out=${2:?Expected a new output directory}
mkdir "$out"
hash=b082e81a8b03ccf5a5646756db44f4a3dab775e1290e3a448cce6d4d1e1b63c9
jq -e --arg hash "$hash" '.expectedFoldHash == $hash and .passed == 16 and .total == 18 and
    ([.reports[].boot] | unique | length) == 3' "$root/acceptance.json" >/dev/null
swiftc -parse-as-library "$reg/F5AnimationFrames.swift" -o "$out/read-frames"
for n in 1 2 3; do
    round="$root/runs/watch-recording-calibrated-$n/round-1"
    for envFile in environment environment-after; do
        jq -e --arg hash "$hash" '[.result.libraries[] | select(.name=="libvphonefolddisplay.dylib").sha256] == [$hash]' \
            "$round/../$envFile.json" >/dev/null
    done
    boot=$(jq -er '.result.boot_session_uuid' "$round/../device.json")
    jq -e --arg boot "$boot" --argjson n "$n" '.reports[$n-1].boot==$boot' "$root/acceptance.json" >/dev/null
    refs=()
    if (( n == 3 )); then
        refs=("$round/motion/samples/0-3-open"/guest-{13,14,15,16,17,18}.png)
    fi
    node "$reg/f5-opening-reversals.mjs" "$round" "$out/read-frames" "${refs[@]}" > "$out/openings-$n.json"
    jq -e '.openings | length==3 and all(.[]; .readable>0)' "$out/openings-$n.json" >/dev/null
done
jq -es '[.[].openings[] | .trial as $name | .reversals[] | [$name,.from,.to]] ==
    [["0-2-open",193,192],["0-1-open",51,50],["0-3-open",342,341]]' "$out"/openings-{1,2,3}.json >/dev/null
jq -e '[.references[].tick] == [342,342,341,341,341,346]' "$out/openings-3.json" >/dev/null
jq -e '.openings[] | select(.trial=="0-3-open") | .observation.plateaus |
    ([.tick[].spanMs]|max|round)==935 and ([.luma[].spanMs]|max|round)==373' "$out/openings-3.json" >/dev/null
"$out/read-frames" "$round" --include-closes > "$out/repeats.json"
jq -e '.intervals[] | select(.trial=="0-1-closed") |
    [.samples[]|select(.source=="movie").tick]==[range(7)|122] and
    [.pageReceipts[].tick]==[124] and ([.samples[]|select(.source=="outgoing/guest-15.png")]|length)==1' \
    "$out/repeats.json" >/dev/null
jq -e '[.intervals[]|select(.trial=="0-3-open")|
    [[.samples[]|select(.source=="movie").tick],
     [.samples[]|select(.source|contains("/"))|[.source,.tick]], [.pageReceipts[].tick]]] ==
    [[[range(7)|342],[["outgoing/guest-14.png",342]],[346]],
     [[range(11)|341],[["target/guest-17.png",341]],[351,352,353,354]]]' "$out/repeats.json" >/dev/null
node "$reg/f5-opening-lcd-submissions.mjs" "$round" 0-3-open guest-{14,15,16}.png > "$out/lcd.json"
jq -e '([.samples[].matches|map([.surface,.source])] ==
    [[[29,"excluded_contexts"]],[[32,"display_clients"]],[[32,"display_clients"]]]) and
    .samples[0].matches[0].end < .swapEnd and .samples[0].end < .samples[1].matches[0].start and
    .swapEnd < .samples[1].matches[0].start and .samples[1].end < .firstInnerStart' "$out/lcd.json" >/dev/null
node "$reg/f5-closing-source.mjs" "$round" 0-1-closed --visible-grids > "$out/close.json"
jq -e '.intervals | length==1 and (.[0] | (.durationMs|round)==202 and .updates==3 and .distinctGrids==3 and
    .sources==["lcd_excluding_hold"] and (.surfaces|length)==3 and .targets==[])' "$out/close.json" >/dev/null
jq -e '.intervals[0].visible |
    .earlierMatches==[40,42,43] and (.frames|length)==8 and
    all(.frames[:7][]; [.errors[].surface]==[40,42,43] and .errors[0].meanAbsoluteRGB<3 and
        all(.errors[1:][]; .meanAbsoluteRGB>15) and .outgoing[0].meanAbsoluteRGB>15) and
    (.frames[7] | .pts==15.466667 and .errors[0].meanAbsoluteRGB>15 and
        .errors[2].meanAbsoluteRGB<3 and .outgoing[0].meanAbsoluteRGB<3)' "$out/close.json" >/dev/null
jq -e '
    .operations as $ops | .intervals[0] as $rep |
    $rep.visible.frames[:7] as $held |
    ($ops | map(select(.event=="swap")) | first) as $swap |
    ($ops | map(select(.event=="hold_close_dissolve")) | first) as $dissolve |
    (1/600) as $tick |
    .nativeRenders==37 and (.clockWidthMs>30 and .clockWidthMs<31) and
    ($ops|map(.event))==["hold_on_commit","swap","hold_close_dissolve","hold_follow_owner"] and
    $ops[0].latest+$tick<$held[0].pts and
    ([$held[] | select(.pts+$tick<$swap.earliest)]|length)==5 and
    $held[5].pts>$swap.earliest and $held[5].pts<$swap.latest and
    $held[6].pts>$swap.latest+$tick and
    $dissolve.surface==43 and $held[6].pts>$dissolve.earliest and $held[6].pts<$dissolve.latest and
    $rep.visible.frames[7].pts>$dissolve.latest+$tick and
    ($rep.overlappingHostSamples|length)==1 and
    ($rep.overlappingHostSamples[0]|.frame==53 and .sent<$held[0].pts and .received>$held[-1].pts)
' "$out/close.json" >/dev/null
print 'Verified the archived close and opening against submitted surfaces, native PNGs and MOV samples.'
