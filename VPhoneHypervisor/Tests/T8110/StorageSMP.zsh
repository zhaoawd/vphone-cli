#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-storage-smp.XXXXXXXX")
function cleanup_storage_smp() {
    rm -f "$out"/{storage-stage,smp,storage-smp,storage-smp-reopen}.json
    rmdir "$out"
}
trap cleanup_storage_smp EXIT
function smp_field() { plutil -extract "$2" raw -o - "$out/$1.json"; }
function check_smp_field() {
    plutil -extract "$1" xml1 -o - "$out/storage-smp.json" | cmp - <(plutil -extract "$3" xml1 -o - "$out/$2.json")
}
for mode in storage-stage smp storage-smp storage-smp-reopen; do
    "$lab" "$mode" "$inputs" > "$out/$mode.json"
done

for field in checkedRegions checkedBytes comparedTreeBytes storage irqCount event console mmio timerCount; do
    check_smp_field "$field" storage-stage "$field"
done
for field in maxVCPUs rounds local global acknowledged; do check_smp_field "cluster.$field" smp "$field"; done
(( $(smp_field storage-smp cluster.cores) == 6 && $(smp_field storage-smp cluster.acknowledged) == 192 ))
blocks=$(smp_field storage-smp storage.blocks)
(( blocks >= 35 && blocks <= 64 && $(smp_field storage-smp storage.blockSize) == 4096 ))
(( $(smp_field storage-smp comparedTreeBytes) == blocks * 4096 ))
for ((i=0;i<6;i++)); do
    core=cores.$i
    for field in id mpidr received value; do check_smp_field "cluster.$core.$field" smp "$core.$field"; done
    (( $(smp_field storage-smp cluster.$core.received) == 32 && $(smp_field storage-smp cluster.$core.value) == 187 + i ))
    (( $(smp_field storage-smp cluster.$core.storageBlocks) == (blocks + 5 - i) / 6 ))
    for ((block=i;block<blocks;block+=6)); do
        (( $(smp_field storage-smp cluster.$core.storageBlocks.$((block / 6))) == block ))
    done
    if plutil -extract "$core.storageBlocks" json -o - "$out/smp.json" >/dev/null 2>&1; then
        print -u2 "Unexpected storage in standalone SMP run"
        exit 1
    fi
done
print "Verified $blocks ANS2 blocks across six cores and 192 IPIs in one VM"

reopen=storage-smp-reopen
for key in checkedRegions checkedBytes comparedTreeBytes event console timerCount cluster.acknowledged; do
    check_smp_field "$key" "$reopen" "$key"
done
for ((i=0;i<6;i++)); do
    for key in id mpidr received value storageBlocks; do
        check_smp_field "cluster.cores.$i.$key" "$reopen" "cluster.cores.$i.$key"
    done
done
plutil -extract storage xml1 -o - "$out/$reopen.json" | plutil -remove reopen -o - - |
    cmp - <(plutil -extract storage xml1 -o - "$out/storage-smp.json")
(( $(smp_field "$reopen" irqCount) == $(smp_field storage-smp irqCount) + 4 ))
(( $(smp_field "$reopen" mmio) == $(smp_field storage-smp mmio) + 24 ))
for i opcode phase in 0 0 0 1 4 0 2 5 1 3 1 1; do
    (( $(smp_field "$reopen" storage.reopen.opcodes.$i) == opcode ))
    (( $(smp_field "$reopen" storage.reopen.phases.$i) == phase ))
done
for i sq length in 0 16384 32 1 40960 "$((blocks - 32))"; do
    (( $(smp_field "$reopen" storage.reopen.submissions.$i) == sq ))
    (( $(smp_field "$reopen" storage.reopen.completions.$i) == sq + 4096 ))
    (( $(smp_field "$reopen" storage.reopen.blocks.$i) == length ))
done
print "Verified ANS2 queue recreation between reads, second admin wrap and unchanged six-core payload"
