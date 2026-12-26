#!/bin/zsh
set -euo pipefail

# Compare one fresh guest submission to the scalar path. Pre-existing
# traces and user machines are never opened for writing by this test.
here=${0:a:h}
lab=${1:a}
inputs=${2:a}
shader=${3:a}
cd "$here"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-g14.XXXXXXXX")
trap 'rm -f "$out"/{queue.json,scalar.png,metal.png,guest.json,display.json,display.png}; rmdir "$out"' EXIT

"$lab" submission-sample "$inputs" "$shader" "$out/queue.json"
"$lab" submit "$inputs" "$out/queue.json" > "$out/guest.json"
[[ $(plutil -extract console raw -o - "$out/guest.json") == DITTG ]]
[[ $(plutil -extract irqCount raw -o - "$out/guest.json") == 2 ]]
[[ $(plutil -extract completion.event raw -o - "$out/guest.json") == 67 ]]
"$lab" reference "$inputs" "$out/queue.json" "$out/scalar.png"
"$lab" replay "$inputs" "$out/queue.json" "$out/metal.png"
cmp "$out/scalar.png" "$out/metal.png"
"$lab" display "$inputs" "$out/queue.json" > "$out/display.json"
[[ $(plutil -extract console raw -o - "$out/display.json") == DITTGP ]]
[[ $(plutil -extract irqCount raw -o - "$out/display.json") == 3 ]]
[[ $(plutil -extract displaySwap.irq raw -o - "$out/display.json") == 457 ]]
"$lab" present "$inputs" "$out/queue.json" "$out/display.png"
cmp "$out/scalar.png" "$out/display.png"
print "Queued HVF/Metal replay matched the CPU image"
