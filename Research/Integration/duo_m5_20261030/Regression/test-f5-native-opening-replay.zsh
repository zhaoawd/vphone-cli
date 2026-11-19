#!/bin/zsh
# Replay the original pair of failed openings from the unmarked FoldDisplay build.
set -euo pipefail
reg=${0:a:h}
round=${1:?Expected original recording round}
out=${2:?Expected a new output directory}
mkdir "$out"
for trial in 2 3; do
    node "$reg/f5-native-opening.mjs" "$round" "0-$trial-open" > "$out/open-$trial.json"
done
jq -e '. as $t | [.samples[] | select(.before=="VPhone Duo Inner")] as $target |
    ($target|length)==1 and $target[0].identityStable and $target[0].attempts==2 and
    $target[0].sentMs < $t.observationEndMs and $target[0].renderStartMs > $t.observationEndMs and
    ([.samples[] | select(.receivedMs < $target[0].sentMs) | .after] | unique)==["LCD"]' "$out/open-2.json"
jq -e '. as $t | [.samples[] | select(.state=="dark" and .identityStable)] as $black |
    ($black|length)==1 and $black[0].before=="VPhone Duo Inner" and $black[0].displayID==7 and
    $black[0].attempts==1 and
    ([.frames[] | select(.possibleNativeRenders|index($black[0].file)) | [.pts,.dark]] ==
        [[35.666667,false],[35.701667,false]]) and
    ([.events[] | select(.event=="inner_hold_page")][0].before > $black[0].renderFinishedUptime) and
    ([.samples[] | select(.file=="guest-22.png")][0] | .before=="VPhone Duo Inner" and
        .state=="visible" and .renderStartedUptime > $black[0].renderFinishedUptime)' "$out/open-3.json"
node "$reg/f5-png-pixels.mjs" "$round/motion/samples/0-3-open/guest-21.png" > "$out/black-pixels.json"
jq -e '.[0] | .pixels==5725971 and .minAlpha==255 and .maxAlpha==255 and .maxRGB==0' "$out/black-pixels.json"
