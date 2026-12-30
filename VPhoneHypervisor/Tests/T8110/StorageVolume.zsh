#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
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
    rm -f "$out/source"/{D16Probe.txt,Pages.dat} "$out"/{test,readback,damaged}.img \
          "$out"/{media,volume,rejected,control}.json "$out"/{volume,control,info}.plist "$out/rejected.err"
    rmdir "$out/source" "$out"
}
trap finish_ans_volume EXIT
trap 'exit 1' INT TERM HUP

# Create a new, unencrypted volume containing only test data. Never
# attach the input image or any disk supplied by the caller.
mkdir "$out/source"
print -r -- "D16AP ANS2 diagnostic volume" > "$out/source/D16Probe.txt"
for ((i=1; i<=257; i++)); do printf '%04096d' "$i"; done > "$out/source/Pages.dat"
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
