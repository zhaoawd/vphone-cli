#!/bin/zsh
# Replay the three original cold boots against the provider and watchdog clocks.
set -euo pipefail
root=${0:a:h:h:h:h:h}
lab="${1:-$root/.build/live26}"
watchdog="${2:-$root/.build/inspect26/daemon-watchdog.log}"
report="${0:a:h}/f5-first-close-report.mjs"
for index in 1 2 3; do
    round="$lab/runs/watch-recording-morph-formal-$index/round-1"
    TZ=Asia/Shanghai node "$report" "$round" "$watchdog" | jq -e --argjson index "$index" '
        (.watchdog | length) == 1 and (.coordinator | length) == 1 and
        (.rpcMs < 50) and
        (if $index == 1 then
            (.watchdog[0].providerReceiptAfterRestartMs > 0) and
            (.coordinator[0].afterProviderReceiptMs > 1700)
        else
            (.watchdog[0].providerReceiptAfterRestartMs < 0) and
            (.coordinator[0].afterProviderReceiptMs | fabs) < 10
        end)' > /dev/null
done
print 'Three first-close receipts and watchdog events verified.'
