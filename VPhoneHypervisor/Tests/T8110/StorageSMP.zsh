#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-storage-smp.XXXXXXXX")
function cleanup_storage_smp() {
    rm -f "$out"/{storage-stage,smp,storage-smp,storage-smp-reopen,ap-readback,ap-tree,storage-handoff,storage-batch,storage-tree,storage-wrap,storage-route,storage-four-batches,mailbox,range}.json \
          "$out"/storage-startup.json "$out"/{range,mailbox}.err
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
    if plutil -type "$core.storageBlocks" "$out/smp.json" >/dev/null 2>&1; then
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

for mode in ap-readback storage-handoff; do
    "$lab" "$mode" "$inputs" > "$out/$mode.json"
done
function compare_handoff() {
    plutil -extract "$1" xml1 -o - "$out/storage-handoff.json" | cmp - <(plutil -extract "$1" xml1 -o - "$out/$2.json")
}
for key in checkedRegions checkedBytes handoff; do compare_handoff "$key" ap-readback; done
for key in console timerCount irqCount event mmio comparedTreeBytes storage.queues storage.reopen storage.blocks \
           storage.irq storage.component storage.namespace storage.blockSize cluster.acknowledged cluster.local cluster.global; do
    compare_handoff "$key" "$reopen"
done
for ((i=0;i<6;i++)); do
    for key in id mpidr received value storageBlocks; do compare_handoff "cluster.cores.$i.$key" "$reopen"; done
done
bytes=$(smp_field storage-handoff handoff.treeBytes)
(( $(smp_field storage-handoff checkedRegions) == 18 && $(smp_field storage-handoff storage.payloadBytes) == bytes ))
(( $(smp_field storage-handoff storage.handoffRAMBytes) == $(smp_field ap-readback handoff.ramBytes) ))
(( bytes > $(smp_field "$reopen" storage.payloadBytes) && (bytes + 4095) / 4096 == blocks ))
(( $(smp_field storage-handoff storage.crc32) != $(smp_field "$reopen" storage.crc32) ))
if "$lab" storage-handoff-range "$inputs" >"$out/range.json" 2>"$out/range.err"; then
    print -u2 "EL1 accepted a different AP RAM range"
    exit 1
fi
[[ ! -s "$out/range.json" ]]
grep -qEx 'vphone-t8110-lab: ANS DeviceTree mismatch in word at byte [0-9]+' "$out/range.err"
offset=$(awk '{print $NF}' "$out/range.err")
(( offset > 0 && offset < bytes && offset % 8 == 0 ))
print "Verified AP handoff and six-core ANS2 readback, different memory range rejected at word offset $offset"

"$lab" storage-batch "$inputs" > "$out/storage-batch.json"
for field in console event irqCount timerCount checkedRegions checkedBytes comparedTreeBytes handoff \
             storage.crc32 storage.payloadBytes storage.blocks storage.queues storage.reopen cluster.acknowledged; do
    compare_handoff "$field" storage-batch
done
for ((i=0;i<6;i++)); do
    for key in id mpidr received value storageBlocks; do compare_handoff "cluster.cores.$i.$key" storage-batch; done
done
if plutil -type storage.batch "$out/storage-handoff.json" >/dev/null 2>&1; then
    print -u2 "Unexpected batch in control"
    exit 1
fi
(( $(smp_field storage-batch mmio) == $(smp_field storage-handoff mmio) + 9 ))
(( $(smp_field storage-batch storage.batch.tags) == 3 && $(smp_field storage-batch storage.batch.invalidations) == 3 ))
[[ $(smp_field storage-batch storage.batch.unmasked) == true ]]
(( $(smp_field storage-batch storage.batch.head) == 3 ))
(( $(smp_field storage-batch storage.batch.before) == 12 && $(smp_field storage-batch storage.batch.after) == 13 ))
for i tag start length in 0 2 32 "$((blocks - 36))" 1 0 "$((blocks - 4))" 2 2 1 "$((blocks - 2))" 2; do
    (( $(smp_field storage-batch storage.batch.tags.$i) == tag ))
    (( $(smp_field storage-batch storage.batch.invalidations.$i) == tag ))
    (( $(smp_field storage-batch storage.batch.firstLBA.$i) == start ))
    (( $(smp_field storage-batch storage.batch.blocks.$i) == length ))
done
print "Verified three masked ANS2 reads on the new queue, one completion IRQ and ordered invalidations"

"$lab" ap-tree "$inputs" > "$out/ap-tree.json"
"$lab" storage-tree "$inputs" > "$out/storage-tree.json"
function compare_storage_tree() {
    plutil -extract "$1" xml1 -o - "$out/storage-tree.json" | cmp - <(plutil -extract "$1" xml1 -o - "$out/$2.json")
}
if plutil -type treeCheck "$out/storage-batch.json" >/dev/null 2>&1; then
    print -u2 "Unexpected DeviceTree walk in storage-batch"
    exit 1
fi
for field in treeCheck handoff checkedBytes checkedRegions; do compare_storage_tree "$field" ap-tree; done
for field in console mmio timerCount event irqCount storage comparedTreeBytes cluster.acknowledged; do
    compare_storage_tree "$field" storage-batch
done
for ((i=0;i<6;i++)); do
    for key in id mpidr received value storageBlocks; do compare_storage_tree "cluster.cores.$i.$key" storage-batch; done
done
print "Verified the EL1 DeviceTree walk before ANS2 batch reads and all six core comparisons"

"$lab" storage-wrap "$inputs" > "$out/storage-wrap.json"
if plutil -type storage.wrap "$out/storage-tree.json" >/dev/null 2>&1; then
    print -u2 "Unexpected wrapped CQ in storage-tree"
    exit 1
fi
for field in treeCheck handoff checkedBytes checkedRegions console timerCount event comparedTreeBytes \
             storage.crc32 storage.payloadBytes storage.blocks storage.queues storage.reopen cluster.acknowledged; do
    compare_storage_tree "$field" storage-wrap
done
for ((i=0;i<6;i++)); do
    for key in id mpidr received value storageBlocks; do compare_storage_tree "cluster.cores.$i.$key" storage-wrap; done
done
(( $(smp_field storage-wrap mmio) == $(smp_field storage-tree mmio) + 15 ))
(( $(smp_field storage-wrap irqCount) == $(smp_field storage-tree irqCount) + 1 ))
for group head before after in storage.batch 3 12 13 storage.wrap.batch 2 13 14; do
    [[ $(smp_field storage-wrap $group.unmasked) == true && $(smp_field storage-wrap $group.head) == "$head" ]]
    [[ $(smp_field storage-wrap $group.before) == "$before" && $(smp_field storage-wrap $group.after) == "$after" ]]
    for field in tags invalidations firstLBA blocks; do [[ $(smp_field storage-wrap "$group.$field") == 3 ]]; done
    for i tag in 0 2 1 0 2 1; do
        [[ $(smp_field storage-wrap "$group.tags.$i") == "$tag" && $(smp_field storage-wrap "$group.invalidations.$i") == "$tag" ]]
    done
done
for i start count in 0 32 "$((blocks - 42))" 1 "$((blocks - 10))" 2 2 "$((blocks - 8))" 2; do
    [[ $(smp_field storage-wrap storage.batch.firstLBA.$i) == "$start" && $(smp_field storage-wrap storage.batch.blocks.$i) == "$count" ]]
    [[ $(smp_field storage-wrap storage.wrap.batch.firstLBA.$i) == "$((blocks - 6 + 2*i))" ]]
    [[ $(smp_field storage-wrap storage.wrap.batch.blocks.$i) == 2 ]]
done
for i tag phase in 0 0 0 1 1 0 2 1 1 3 2 1; do
    [[ $(smp_field storage-wrap storage.wrap.tags.$i) == "$tag" && $(smp_field storage-wrap storage.wrap.phases.$i) == "$phase" ]]
done
print "Verified two ANS2 batches with tag reuse and a completion phase change in the second IRQ"

"$lab" storage-route "$inputs" > "$out/storage-route.json"
if plutil -type ansRoute "$out/storage-wrap.json" >/dev/null 2>&1; then
    print -u2 "Unexpected ANS interrupt route in the control"
    exit 1
fi
for field in treeCheck handoff checkedBytes checkedRegions console timerCount event comparedTreeBytes \
             storage irqCount mmio cluster.acknowledged; do
    plutil -extract "$field" xml1 -o - "$out/storage-route.json" | cmp - <(plutil -extract "$field" xml1 -o - "$out/storage-wrap.json")
done
(( $(smp_field storage-route ansRoute.index) == 4 && $(smp_field storage-route ansRoute.queueEntries) == 64 ))
(( $(smp_field storage-route ansRoute.uartIRQ) == 639 ))
(( $(smp_field storage-route ansRoute.irq) == 624 && $(smp_field storage-route storage.irq) == 624 ))
(( $(smp_field storage-route event) == 66160 ))
if "$lab" storage-route-mailbox "$inputs" > "$out/mailbox.json" 2> "$out/mailbox.err"; then
    print -u2 "EL1 accepted an ANS mailbox event as an I/O completion"
    exit 1
fi
[[ ! -s "$out/mailbox.json" ]]
grep -qx 'vphone-t8110-lab: EL1 rejected ANS mailbox event 66154 in place of completion event 66160' "$out/mailbox.err"
# Keep the event correct and change one mask-clear operand at a time.
for field supplied derived in bank 0x23b0c31d0 0x23b0c31cc bit 0x400 0x10000; do
    if "$lab" storage-route-"$field" "$inputs" > "$out/mailbox.json" 2> "$out/mailbox.err"; then
        print -u2 "EL1 accepted an incorrect ANS mask-clear $field"
        exit 1
    fi
    [[ ! -s "$out/mailbox.json" ]]
    grep -Fxq "vphone-t8110-lab: EL1 rejected ans mask-clear $field $supplied in place of $derived for IRQ 624" "$out/mailbox.err"
done
print "Verified the ANS completion event, mask-clear bank and bit in EL1 before storage setup"

"$lab" storage-startup "$inputs" > "$out/storage-startup.json"
if plutil -type startup "$out/storage-route.json" >/dev/null 2>&1; then
    print -u2 "Unexpected startup report in the interrupt control"
    exit 1
fi
for field in treeCheck handoff checkedBytes checkedRegions console timerCount event comparedTreeBytes \
             storage irqCount mmio ansRoute cluster.acknowledged; do
    plutil -extract "$field" xml1 -o - "$out/storage-startup.json" | cmp - <(plutil -extract "$field" xml1 -o - "$out/storage-route.json")
done
(( $(smp_field storage-startup startup.ans.gate) == 102 ))
(( $(smp_field storage-startup startup.ans.base) == 0x277400000 ))
(( $(smp_field storage-startup startup.nvme) == 0x27bcc0000 ))
print "Verified the ANS gate and both register windows before power-up"

for window supplied expected in asc 0x27bcc0000 0x277400000 nvme 0x277400000 0x27bcc0000; do
    if "$lab" "storage-startup-wrong-$window" "$inputs" > "$out/mailbox.json" 2> "$out/mailbox.err"; then
        print -u2 "EL1 accepted the wrong $window register window"
        exit 1
    fi
    [[ ! -s "$out/mailbox.json" ]]
    if ! grep -Fxq "vphone-t8110-lab: EL1 rejected $window base $supplied in place of $expected" "$out/mailbox.err"; then
        print -u2 "Unexpected $window rejection"
        head -c 512 "$out/mailbox.err" >&2
        exit 1
    fi
done
print "Verified that EL1 rejects either misplaced ANS window before power-up"

"$lab" storage-four-batches "$inputs" > "$out/storage-four-batches.json"
for field in treeCheck handoff checkedBytes checkedRegions console timerCount event comparedTreeBytes ansRoute \
             storage.crc32 storage.payloadBytes storage.blocks storage.queues storage.reopen cluster.acknowledged; do
    plutil -extract "$field" xml1 -o - "$out/storage-four-batches.json" | cmp - <(plutil -extract "$field" xml1 -o - "$out/storage-route.json")
done
for ((i=0;i<6;i++)); do
    for key in id mpidr received value storageBlocks; do compare_storage_tree "cluster.cores.$i.$key" storage-four-batches; done
done
(( $(smp_field storage-four-batches mmio) == $(smp_field storage-route mmio) + 30 ))
(( $(smp_field storage-four-batches irqCount) == $(smp_field storage-route irqCount) + 2 ))
if plutil -type storage.additionalBatches "$out/storage-route.json" >/dev/null 2>&1; then
    print -u2 "Unexpected third ANS batch in the route control"
    exit 1
fi
[[ $(smp_field storage-four-batches storage.additionalBatches) == 2 ]]
start=32
for group head before in storage.batch 3 12 storage.wrap.batch 2 13 \
        storage.additionalBatches.0.batch 1 14 storage.additionalBatches.1.batch 0 15; do
    [[ $(smp_field storage-four-batches "$group.unmasked") == true ]]
    [[ $(smp_field storage-four-batches "$group.head") == "$head" ]]
    [[ $(smp_field storage-four-batches "$group.before") == "$before" ]]
    [[ $(smp_field storage-four-batches "$group.after") == "$((before + 1))" ]]
    for field in tags invalidations firstLBA blocks; do [[ $(smp_field storage-four-batches "$group.$field") == 3 ]]; done
    for i tag in 0 2 1 0 2 1; do
        count=$((start == 32 ? blocks - 54 : 2))
        [[ $(smp_field storage-four-batches "$group.tags.$i") == "$tag" ]]
        [[ $(smp_field storage-four-batches "$group.invalidations.$i") == "$tag" ]]
        [[ $(smp_field storage-four-batches "$group.firstLBA.$i") == "$start" ]]
        [[ $(smp_field storage-four-batches "$group.blocks.$i") == "$count" ]]
        (( start += count ))
    done
done
(( start == blocks ))
# Each column represents one physical slot, including older entries.
for group tags phases in storage.wrap 0112 0011 storage.additionalBatches.0 1120 1000 storage.additionalBatches.1 1201 1111; do
    [[ $(smp_field storage-four-batches "$group.tags") == 4 && $(smp_field storage-four-batches "$group.phases") == 4 ]]
    for i in 0 1 2 3; do
        [[ $(smp_field storage-four-batches "$group.tags.$i") == "$tags[i+1]" ]]
        [[ $(smp_field storage-four-batches "$group.phases.$i") == "$phases[i+1]" ]]
    done
done
print "Verified all four ANS completion heads, both phase transitions and four batches on the same queue"
