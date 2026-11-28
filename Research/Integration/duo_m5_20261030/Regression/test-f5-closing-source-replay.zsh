#!/bin/zsh
set -euo pipefail
reg=${0:a:h}
runs="${1:-$reg/../../../../.build/live26/runs}"
node "$reg/f5-closing-source.mjs" "$runs/watch-recording-query28-controlled-diagnostic/round-1" | jq -e '
    .intervals | any((.durationMs - 400 | fabs) < 1 and .updates == 7 and
    (.surfaces|length) == 3 and .sources == [] and .maxRGB == [210] and
    (.targets|length) == 2 and all(.targets[]; .maxRGB8 == 210 and .precedingExactMatches == 0))' >/dev/null
node "$reg/f5-closing-source.mjs" "$runs/watch-recording-cover28-source/round-1" | jq -e '
    .intervals | any((.durationMs - 467 | fabs) < 1 and .updates == 3 and
    .sources == ["display_clients"] and .distinctGrids == 1 and
    any(.targets[]; .precedingExactMatches == 3 and .matchingSources == ["display_clients"]))' >/dev/null
print 'Verified archived first-close submissions and native LCD samples in both boots.'
node "$reg/f5-closing-visibility.mjs" "$runs/watch-recording-cover28-visible/round-1" | jq -e '
    (.phases|map(.opacity)) == [1,0,1] and (.marked|length)==11 and
    .marked[0].afterRequestMs > .repetitions[-1].endMs and .repetitions[-1].frames == 14 and
    (.nearBlackMovieMs|length) == 4 and (.nearBlackCoverPNGs|length) == 2' >/dev/null
print 'Verified the visible hold marker and the near-black interval after hiding it.'
