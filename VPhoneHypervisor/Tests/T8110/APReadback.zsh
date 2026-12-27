#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-ap-readback.XXXXXXXX")
function cleanup_ap_readback() {
    rm -f "$out"/{ap-map,stage,ap-readback,ap-tree}.json "$out"/{short,order}.err
    rmdir "$out"
}
trap cleanup_ap_readback EXIT
function ap_value() { plutil -extract "$2" raw -o - "$out/$1.json"; }
for mode in ap-map stage ap-readback; do "$lab" "$mode" "$inputs" > "$out/$mode.json"; done

for key in console event mmio timerCount irqCount; do
    [[ $(ap_value ap-readback "$key") == "$(ap_value stage "$key")" ]]
done
[[ $(ap_value ap-readback console) == DITTM && $(ap_value stage checkedRegions) == 5 ]]
for key in bootArgs ramBase ramBytes top deviceTree treeBytes; do
    [[ $(ap_value ap-readback "handoff.$key") == "$(ap_value ap-map "$key")" ]]
done
count=$(ap_value ap-map regions)
(( count == 18 && $(ap_value ap-readback checkedRegions) == count ))
cursor=$(ap_value ap-map regions.0.address)
start=$cursor
for ((i=0;i<count;i++)); do
    name=$(ap_value ap-map "regions.$i.name")
    [[ $(ap_value ap-readback "checkedRegions.$i.component") == "$name" ]]
    for key in address length payloadBytes; do
        [[ $(ap_value ap-readback "checkedRegions.$i.$key") == "$(ap_value ap-map "regions.$i.$key")" ]]
    done
    (( $(ap_value ap-readback "checkedRegions.$i.address") == cursor ))
    (( cursor += $(ap_value ap-readback "checkedRegions.$i.length") ))
done
(( cursor == $(ap_value ap-map top) && cursor - start == $(ap_value ap-readback checkedBytes) ))
(( $(ap_value ap-readback handoff.treeBytes) > $(ap_value stage checkedRegions.4.payloadBytes) ))
if "$lab" ap-readback-short "$inputs" >/dev/null 2>"$out/short.err"; then
    print -u2 "Unexpected success with the final AP extent omitted"
    exit 1
fi
grep -qFx "vphone-t8110-lab: Incomplete synthetic AP handoff at $((cursor - 16384))" "$out/short.err"
print "Verified boot_args and $count read-only AP regions in EL1, rejected the short descriptor list"

"$lab" ap-tree "$inputs" > "$out/ap-tree.json"
for key in console event mmio timerCount irqCount checkedBytes; do
    [[ $(ap_value ap-tree "$key") == "$(ap_value ap-readback "$key")" ]]
done
for key in handoff checkedRegions; do
    [[ $(plutil -extract "$key" xml1 -o - "$out/ap-tree.json") == "$(plutil -extract "$key" xml1 -o - "$out/ap-readback.json")" ]]
done
if ap_value ap-readback treeCheck >/dev/null 2>&1; then exit 1; fi
(( $(ap_value ap-tree treeCheck.properties) == count + 3 ))
(( $(ap_value ap-tree treeCheck.bytes) == 24 + count * 16 ))
offset=$(ap_value ap-tree treeCheck.memoryMapOffset)
(( offset > 0 && offset % 4 == 0 && offset + 8 <= $(ap_value ap-map treeBytes) ))
if "$lab" ap-tree-order "$inputs" >/dev/null 2>"$out/order.err"; then
    print -u2 "Unexpected success with the first two diagnostic region names exchanged"
    exit 1
fi
grep -qFx 'vphone-t8110-lab: Synthetic AP DeviceTree mismatch after 3 properties' "$out/order.err"
print "EL1 checked the RAM range, chip, board and $count DeviceTree ranges and rejected reordered names"
