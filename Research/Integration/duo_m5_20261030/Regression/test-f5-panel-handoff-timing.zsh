#!/bin/zsh
# Verify the saved single-variable cold boots against their gate reports, logs and receipts.
set -euo pipefail
reg=${0:a:h}
lab=${1:A}
out=${2:?Expected a new output directory}
mkdir "$out"
files=("$lab"/gate-timing{base,close1,close2,open1,open2,base2,close3,base3}.json)
node "$reg/f5-panel-handoff-timing.mjs" "${files[@]}" > "$out/actions.json"
jq -e '
    map(select(.hash=="47458b5a46bc507bd6929c5a966af16ba86fc6a75f541e0616523525dfce82b3" and
        (.name|endswith("closed")))) as $close |
    map(select(.hash=="bd1b6430bc025b4307f359d8b1750a3266b7e8c2ec788a62627d4dc9c446042b" and
        (.name|endswith("open")))) as $open |
    length==48 and (map(.boot)|unique|length)==8 and
    ($close|length)==9 and ($open|length)==6 and
    ([$close[]|select(.releaseMinusPostflightMs!=null and .releaseMinusPostflightMs<0)]|length)>=6 and
    all($open[];.confirmedDissolve) and
    ([$open[]|select(.reversals|length>0)]|length)==4 and
    all($open[].reversals[];.afterDissolveAtLeastMs>33) and
    any($open[];.name=="0-3-open" and any(.reversals[];.from==347 and .to==346))' "$out/actions.json"
round=$(jq -er '.reports[0].round' "$lab/gate-timingopen1.json")
folder="$round/motion/samples/0-3-open"
print '{"trials":[]}' > "$out/native-window.json"
swiftc -parse-as-library "$reg/F5AnimationFrames.swift" -o "$out/read-frames"
"$out/read-frames" "$round" --report "$out/native-window.json" "$folder"/guest-{19,20,21,22}.png > "$out/native.json"
jq -e '[.references[].tick]==[347,346,346,346]' "$out/native.json"
jq -e '[.[]|select(.file=="guest-19.png" or .file=="guest-20.png" or .file=="guest-21.png" or .file=="guest-22.png")|
    [.metadata.source.display_id,.metadata.source_after.display_id]]==[[1,1],[1,1],[7,7],[7,7]]' "$folder/guest-samples.json"
