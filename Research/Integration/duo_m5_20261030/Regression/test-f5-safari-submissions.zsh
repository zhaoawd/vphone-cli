#!/bin/zsh
# Replay the cold-boot diagnostic and the retained-frame motion counter control.
set -euo pipefail
reg=${0:a:h}
lab=${1:?Expected the safari26 archive}
node "$reg/f5-safari-submission-report.mjs" "$lab/trace1.json" | jq -e '
    map(.homeFrames) == [11,10,8] and
    all(.[]; .departing.blue >= 32 and .firstInnerHold.blue == 0 and
        .firstInnerHold.upperMs < .firstCanvasPage.lowerMs and
        .dissolve.upperMs < .firstHomeMs and .firstHomeMs < .firstCanvasPage.lowerMs) and
    map(.firstTarget.blue) == [0,52,0]'
node "$reg/f5-safari-submission-report.mjs" "$lab/retain.json" | jq -e '
    length == 3 and all(.[]; .homeFrames == 0 and
        (.failures|index("source_update_unverified") != null))'
jq -e 'any(.intervals[]; .trial=="0-2-open" and .end-.start>=0.79 and
    ([.samples[]|select(.source=="movie")|.tick]|unique)==[180] and
    [.pageReceipts[].tick]==[185,186,187,188,189,190,191])' "$lab/retain-ticks.json"
