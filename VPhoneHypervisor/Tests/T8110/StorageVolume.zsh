#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
if [[ -n ${T8110_SHADERS:-} ]]; then shaders=${T8110_SHADERS:a}; fi
pages=257
if [[ ${3:-} == --sequence ]]; then
    [[ -n ${shaders:-} ]] || { print -u2 "The volume sequence requires T8110_SHADERS"; exit 1; }
    pages=5121
fi
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-ans-volume.XXXXXXXX")
out=${out:A}
mounted="$out/mounted"

function finish_ans_volume() {
    local result=$?
    if [[ -d "$mounted" ]] && [[ $(diskutil info -plist "$mounted" | plutil -extract MountPoint raw -o - -) == "$mounted" ]]; then
        diskutil eject "$mounted" || { print -u2 "Could not eject $mounted"; exit 1; }
    fi
    if (( result != 0 )); then
        print -u2 "Retained ANS volume reports in $out"
        return
    fi
    rm -f "$out/source"/{D16Probe.txt,Pages.dat} "$out"/{test,readback,damaged,endpoint,ap-first,masked,smp}.img \
          "$out"/{display,joined}.json \
          "$out"/{endpoint,ap-first,masked,smp}.json \
          "$out"/{media,volume,rejected,control}.json "$out"/{volume,control,info,sequence}.plist "$out/rejected.err"
    rmdir "$out/source" "$out"
}
trap finish_ans_volume EXIT
trap 'exit 1' INT TERM HUP

# Create a new, unencrypted volume containing only test data. Never
# attach the input image or any disk supplied by the caller.
mkdir "$out/source"
print -r -- "D16AP ANS2 diagnostic volume" > "$out/source/D16Probe.txt"
for ((i=1; i<=pages; i++)); do printf '%04096d' "$i"; done > "$out/source/Pages.dat"
diskutil image create from --format RAW --volumeName D16ANSModel "$out/source" "$out/test.img" > /dev/null
"$lab" storage-media "$out/test.img" > "$out/media.json"
"$lab" storage-timing "$inputs" > "$out/control.json"
"$lab" storage-volume "$inputs" "$out/test.img" "$out/readback.img" > "$out/volume.json"

function volume_field() { plutil -extract "$1" raw -o - "$out/volume.json"; }
for field in treeCheck handoff checkedBytes checkedRegions ansRoute startup console timerCount event \
             timing.bootStatus timing.csts timing.steps timing.adminOpcodes timing.adminEvents \
             timing.firstEvent timing.firstHead timing.invalidated timing.rearmed; do
    for result in volume control; do
        plutil -extract "$field" xml1 -o "$out/$result.plist" "$out/$result.json"
    done
    cmp "$out/control.plist" "$out/volume.plist"
done
for field in sourceBlockBytes sourceFirstLBA namespaceBlocks firstLBA partitionBlocks partitionCRC32; do
    [[ $(volume_field "volume.layout.$field") == $(plutil -extract "$field" raw -o - "$out/media.json") ]]
done
blocks=$(volume_field volume.layout.partitionBlocks)
reads=$((4 + (blocks - 1 + 31) / 32))
(( $(volume_field volume.layout.firstLBA) == 6 && $(volume_field volume.layout.namespaceBlocks) == blocks + 11 ))
(( $(volume_field timing.firstBlocks) == 2 && $(volume_field timing.firstComparedBytes) == 8192 ))
(( $(volume_field volume.ioReads) == reads && $(volume_field volume.ioBlocks) == blocks + 11 ))
(( $(volume_field volume.firstContainerEvent) == 11 && $(volume_field volume.lastReadBlocks) == (blocks - 2) % 32 + 1 ))
(( $(volume_field volume.cqWraps) == reads / 4 && $(volume_field irqCount) == reads + 7 ))
(( $(volume_field volume.partitionBytes) == blocks * 4096 && $(stat -f %z "$out/readback.img") == blocks * 4096 ))
[[ $(volume_field volume.crc32) == $(volume_field volume.layout.partitionCRC32) ]]
print "Verified delayed GPT read, $reads I/O completions, $blocks APFS blocks and $((reads / 4)) CQ wraps"

# A bad primary header must not produce a partial readback or a report.
cp "$out/test.img" "$out/damaged.img"
sector=$(volume_field volume.layout.sourceBlockBytes)
printf '\001' | dd of="$out/damaged.img" bs=1 seek=$((sector + 20)) conv=notrunc 2>/dev/null
if "$lab" storage-volume "$inputs" "$out/damaged.img" "$out/invalid.img" > "$out/rejected.json" 2> "$out/rejected.err"; then
    print -u2 "Accepted a damaged test image"
    exit 1
fi
[[ ! -e "$out/invalid.img" && ! -s "$out/rejected.json" ]]
grep -q 'Invalid ANS GPT header' "$out/rejected.err"
if "$lab" storage-volume "$inputs" "$out/test.img" "$out/readback.img" > "$out/rejected.json" 2> "$out/rejected.err"; then
    print -u2 "Overwrote an existing ANS readback"
    exit 1
fi
[[ ! -s "$out/rejected.json" ]]
grep -q 'ANS readback already exists' "$out/rejected.err"
print "Verified damaged GPT rejection and exclusive readback creation"

function management_field() { plutil -extract "timing.management.$1" raw -o - "$out/$profile.json"; }
if plutil -type timing.management "$out/volume.json" > /dev/null 2>&1; then
    print -u2 "Unexpected two-page management trace on the original ANS peer"
    exit 1
fi
for profile in endpoint ap-first; do
    "$lab" "storage-volume-$profile" "$inputs" "$out/test.img" "$out/$profile.img" > "$out/$profile.json"
    cmp "$out/readback.img" "$out/$profile.img"
    for field in volume timing irqCount event console ansRoute startup handoff treeCheck; do
        plutil -extract "$field" xml1 -o "$out/volume.plist" "$out/volume.json"
        plutil -extract "$field" xml1 -o "$out/control.plist" "$out/$profile.json"
        if [[ $field == timing ]]; then plutil -remove management "$out/control.plist"; fi
        cmp "$out/volume.plist" "$out/control.plist"
    done
    [[ $(plutil -extract timing.management raw -o - "$out/$profile.json") == 8 ]]
    for ((i=0; i<8; i++)); do
        [[ $(management_field "$i.status") == 0 ]]
        expected=false
        if (( i > 0 )); then expected=true; fi
        [[ $(management_field "$i.running") == "$expected" ]]
        (( $(management_field "$i.version") == (i < 3 ? 0 : 12) ))
        (( $(management_field "$i.iopPower") == (i < 5 ? 0 : 32) ))
        expected=false
        if (( i >= 5 )); then expected=true; fi
        [[ $(management_field "$i.mapped") == "$expected" ]]
        expected=false
        if (( i == 7 )) || [[ $i == 6 && $profile == endpoint ]]; then expected=true; fi
        [[ $(management_field "$i.started") == "$expected" ]]
        power=0
        if (( i == 7 )) || [[ $i == 6 && $profile == ap-first ]]; then power=32; fi
        [[ $(management_field "$i.apPower") == "$power" ]]
    done
    print "Verified deferred IOP reply, $profile order, matching admin and I/O completions and identical APFS bytes"
done

# The AP masks INTMS, reads it back, polls the CQ and checks both blocks
# before writing INTMC. The IRQ sequence and readback must stay unchanged.
"$lab" storage-volume-masked "$inputs" "$out/test.img" "$out/masked.img" > "$out/masked.json"
cmp "$out/endpoint.img" "$out/masked.img"
base=$(plutil -extract mmio raw -o - "$out/endpoint.json")
plutil -convert xml1 -o "$out/control.plist" "$out/endpoint.json"
plutil -replace mmio -integer $((base + 3)) "$out/control.plist"
plutil -insert timing.eventsAtMask -integer 7 "$out/control.plist"
plutil -insert timing.firstPolledBytes -integer 8192 "$out/control.plist"
plutil -convert xml1 -o "$out/volume.plist" "$out/masked.json"
diff -u "$out/control.plist" "$out/volume.plist"
print "Verified 8192 bytes and the first CQ entry while masked, then the same read IRQ and acknowledgments"

function volume_smp_field() { plutil -extract "$1" raw -o - "$out/smp.json"; }
"$lab" storage-volume-smp "$inputs" "$out/test.img" "$out/smp.img" > "$out/smp.json"
cmp "$out/endpoint.img" "$out/smp.img"
for field in timing volume irqCount console event startup ansRoute; do
    plutil -extract "$field" xml1 -o "$out/volume.plist" "$out/endpoint.json"
    plutil -extract "$field" xml1 -o "$out/control.plist" "$out/smp.json"
    cmp "$out/volume.plist" "$out/control.plist"
done
for field in acknowledged rounds local global; do
    [[ $(volume_smp_field "cluster.$field") == $(plutil -extract "cluster.$field" raw -o - "$out/control.json") ]]
done
(( $(volume_smp_field cluster.cores) == 6 && $(volume_smp_field cluster.acknowledged) == 192 ))
for ((i=0; i<6; i++)); do
    entry="cluster.cores.$i"
    (( $(volume_smp_field "$entry.id") == i && $(volume_smp_field "$entry.received") == 32 ))
    (( $(volume_smp_field "$entry.volume.firstBlock") == blocks * i / 6 ))
    (( $(volume_smp_field "$entry.volume.blocks") == blocks * (i + 1) / 6 - blocks * i / 6 ))
    plutil -extract "$entry.volume.crc32" raw -o - "$out/smp.json" > /dev/null
done
if "$lab" storage-volume-smp-mismatch "$inputs" "$out/test.img" "$out/invalid.img" > "$out/rejected.json" 2> "$out/rejected.err"; then
    print -u2 "Accepted an altered copy of the DMA readback"
    exit 1
fi
[[ ! -s "$out/rejected.json" && ! -e "$out/invalid.img" ]]
grep -Fxq 'vphone-t8110-lab: CPU 4: ANS volume comparison failed' "$out/rejected.err"
print "Verified $blocks APFS blocks on six cores, 192 IPIs and rejection at the CPU 4 boundary"

diskutil image attach --readOnly --nobrowse --mountPoint "$mounted" "$out/readback.img" > /dev/null
diskutil info -plist "$mounted" > "$out/info.plist"
function ans_mount_field() { plutil -extract "$1" raw -o - "$out/info.plist"; }
[[ $(ans_mount_field MountPoint) == "$mounted" && $(ans_mount_field VolumeName) == D16ANSModel ]]
[[ $(ans_mount_field FilesystemType) == apfs && $(ans_mount_field WritableMedia) == false ]]
[[ $(ans_mount_field WritableVolume) == false && $(ans_mount_field Writable) == false ]]
for item in D16Probe.txt Pages.dat; do cmp "$out/source/$item" "$mounted/$item"; done
diskutil eject "$mounted"
[[ ! -d "$mounted" ]]
print "Verified two files on the read-only macOS APFS mount of the ANS2 readback and ejected it"

zsh ./StorageVolumeTiming.zsh "$lab" "$inputs" "$out" "${3:-}"
if [[ -n ${shaders:-} ]]; then
    zsh ./StorageVolumeDisplay.zsh "$lab" "$inputs" "$shaders" "$out" "${3:-}"
fi
