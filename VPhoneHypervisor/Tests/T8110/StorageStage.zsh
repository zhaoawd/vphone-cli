#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-storage-stage.XXXXXXXX")
function cleanup_storage_stage() {
    rm -f "$out"/{stage,storage-queues,storage-stage}.json "$out/padding.err"
    rmdir "$out"
}
trap cleanup_storage_stage EXIT
function stage_value() { plutil -extract "$2" raw -o - "$out/$1.json"; }
function stage_compare() {
    plutil -extract "$1" xml1 -o - "$out/storage-stage.json" | cmp - <(plutil -extract "$1" xml1 -o - "$out/$2.json")
}
for mode in stage storage-queues storage-stage; do
    "$lab" "$mode" "$inputs" > "$out/$mode.json"
done

[[ $(stage_value stage console) == DITTM && $(stage_value storage-stage console) == DITTMN ]]
[[ $(stage_value storage-stage checkedRegions.4.component) == DeviceTree ]]
(( $(stage_value storage-stage checkedRegions) == 5 && $(stage_value storage-stage timerCount) == 2 ))
(( $(stage_value storage-stage mmio) == 1 + $(stage_value storage-queues mmio) ))
for field in checkedRegions checkedBytes; do stage_compare "$field" stage; done
for field in storage irqCount event; do stage_compare "$field" storage-queues; done
payload=$(stage_value storage-stage storage.payloadBytes)
block=$(stage_value storage-stage storage.blockSize)
bytes=$(stage_value storage-stage comparedTreeBytes)
(( payload == $(stage_value storage-stage checkedRegions.4.payloadBytes) ))
(( bytes == $(stage_value storage-stage storage.blocks) * block && bytes == (payload + block - 1) / block * block ))
(( bytes <= $(stage_value storage-stage checkedRegions.4.length) ))
if (( payload < bytes )); then
    if "$lab" storage-stage-padding "$inputs" >/dev/null 2>"$out/padding.err"; then
        print -u2 "EL1 accepted different ANS padding"
        exit 1
    fi
    grep -Fxq "vphone-t8110-lab: ANS DeviceTree mismatch in word at byte $((bytes - 8))" "$out/padding.err"
fi
print "EL1 verified five staged regions and compared $bytes bytes against ANS2"
