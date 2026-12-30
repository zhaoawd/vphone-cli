#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-ans-native.XXXXXXXX")
out=${out:A}
trap 'if (( $? != 0 )); then print -u2 "Retained ANS native reports in $out"; fi' EXIT
trap 'exit 1' INT TERM HUP

# This tree contains ordinary non-executable test files only.
mkdir -p "$out/source"/{sbin,usr/lib,private/etc,System/Library/ANSFixture}
print -r -- 'T8110 non-executable file lookup fixture A' > "$out/source/sbin/launchd"
print -r -- 'T8110 non-executable file lookup fixture B' > "$out/source/usr/lib/dyld"
print -r -- 'T8110 read-only APFS fixture' > "$out/source/private/etc/ans-volume"
ln -s private/etc "$out/source/etc"
pages=257
if [[ ${3:-} == --root ]]; then pages=5121; fi
for ((i=1; i<=pages; i++)); do printf '%04096d' "$i"; done > "$out/source/System/Library/ANSFixture/Blocks"
diskutil image create from --format RAW --volumeName D16ANSRoot "$out/source" "$out/test.img" > /dev/null

function native_field() { plutil -extract "volume.native.$1" raw -o - "$out/paired.json"; }
for profile in endpoint ap-first masked smp; do
    for steps in 0,0,0 2,3,4 4,4,4; do
        mode=storage-volume-$profile
        "$lab" "$mode" "$inputs" "$out/test.img" "$out/control.img" "--steps=$steps" > "$out/control.json"
        "$lab" "$mode" "$inputs" "$out/test.img" "$out/paired.img" "--steps=$steps" "--native=$out/test.img" > "$out/paired.json"
        cmp "$out/control.img" "$out/paired.img"
        plutil -convert xml1 -o "$out/control.plist" "$out/control.json"
        plutil -convert xml1 -o "$out/paired.plist" "$out/paired.json"
        plutil -remove volume.native "$out/paired.plist"
        if [[ $profile == smp ]]; then
            # Independently scheduled vCPUs can receive an IPI before WFI.
            # Keep every delivery, slice, CRC and acknowledgment in the diff.
            for report in control paired; do
                [[ $(plutil -extract cluster.acknowledged raw -o - "$out/$report.json") == 192 ]]
                for i in {0..5}; do
                    plutil -remove "cluster.cores.$i.waits" "$out/$report.plist"
                    plutil -remove "cluster.cores.$i.earlyReturns" "$out/$report.plist"
                done
            done
        fi
        diff -u "$out/control.plist" "$out/paired.plist"
        reads=$(plutil -extract volume.ioReads raw -o - "$out/control.json")
        (( $(native_field commands) == 6 + reads && $(native_field interrupts) == 6 + reads ))
        (( $(native_field reads) == reads && $(native_field firstComparedBytes) == 8192 ))
        [[ $(native_field rtkitReady.4) == false && $(native_field rtkitReady.5) == true ]]
        (( $(native_field bootStatus.0) == 0xde71ce55 && $(native_field csts.1) == 1 ))
        expected=false
        if [[ $profile == masked ]]; then expected=true; fi
        [[ $(native_field firstMasked) == $expected ]]
        if [[ $profile == endpoint && $steps == 0,0,0 ]]; then
            cp "$out/paired.img" "$out/readback.img"
        else
            cmp "$out/readback.img" "$out/paired.img"
        fi
        rm -f "$out/"{paired,control}.img
    done
    # Native completion must never advance the Swift controller's retry
    # budget or publish a readback that the AP could not validate.
    for phase in boot enable read; do
        case $phase in
            boot) steps=5,4,4 ;;
            enable) steps=4,5,4 ;;
            read) steps=4,4,5 ;;
        esac
        result=0
        "$lab" "$mode" "$inputs" "$out/test.img" "$out/unexpected.img" "--steps=$steps" "--native=$out/test.img" \
            > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
        [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
        grep -Fxq "vphone-t8110-lab: EL1 ANS $phase timeout after 4 steps" "$out/rejected.err"
    done
    print "Verified native ANS2 $profile at three timing settings with $reads reads and three separate timeouts"
done

if "$lab" storage-volume "$inputs" "$out/test.img" "$out/unexpected.img" "--native=$out/test.img" \
    > "$out/rejected.json" 2> "$out/rejected.err"; then
    print -u2 "Accepted the single-page control as a native endpoint sequence"
    exit 1
fi
[[ ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
grep -Fxq 'vphone-t8110-lab: Native ANS comparison requires the two-page endpoint map' "$out/rejected.err"

# Only the native copy differs. Change one PMBR byte outside the GPT
# fields, then one byte in the first APFS block. Both retain valid geometry.
sector=$(plutil -extract volume.layout.sourceBlockBytes raw -o - "$out/control.json")
first=$(plutil -extract volume.layout.sourceFirstLBA raw -o - "$out/control.json")
for lba in 0 6; do
    offset=0
    if (( lba == 6 )); then offset=$((sector * first + 64)); fi
    cp "$out/test.img" "$out/different.img"
    byte=$(od -An -tu1 -j "$offset" -N 1 "$out/test.img")
    printf "\\$(printf '%03o' $((byte ^ 1)))" | dd of="$out/different.img" bs=1 seek="$offset" conv=notrunc 2>/dev/null
    if "$lab" storage-volume-endpoint "$inputs" "$out/test.img" "$out/unexpected.img" "--native=$out/different.img" \
        > "$out/rejected.json" 2> "$out/rejected.err"; then
        print -u2 "Accepted mismatched native data at LBA $lba"
        exit 1
    fi
    [[ ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
    grep -Fxq "vphone-t8110-lab: Native ANS DMA mismatch at LBA $lba" "$out/rejected.err"
done
print "Verified rejection of divergent native data on the first GPT and APFS reads"
if [[ ${3:-} != --root ]]; then
    rm -rf "$out"
    exit 0
fi

# Check the partition bytes directly against the source before asking
# macOS to mount this run's native readback. Never attach the input GPT.
blocks=$(plutil -extract volume.layout.partitionBlocks raw -o - "$out/control.json")
wraps=$(plutil -extract volume.cqWraps raw -o - "$out/control.json")
(( reads == 4 + (blocks - 1 + 31) / 32 && wraps == reads / 4 ))
(( $(stat -f %z "$out/readback.img") == blocks * 4096 ))
print "Verified $blocks APFS blocks, $reads reads and $wraps I/O CQ wraps on both controllers"
dd if="$out/test.img" of="$out/source-partition.img" bs=4096 skip=$((sector * first / 4096)) count=$blocks 2>/dev/null
cmp "$out/source-partition.img" "$out/readback.img"
before=$(shasum -a 256 "$out/readback.img")
/sbin/fsck_apfs -n "$out/readback.img" > "$out/check.log" 2>&1
grep -Fq 'Checking the fsroot tree' "$out/check.log"
grep -Fq "The container $out/readback.img appears to be OK" "$out/check.log"

# Keep valid GPT tables, the NXSB and the same length, but omit the
# checkpoint and filesystem data. Both controllers can read the bytes.
cp "$out/test.img" "$out/header-only.img"
dd if=/dev/zero of="$out/header-only.img" bs=4096 seek=$((sector * first / 4096 + 1)) count=$((blocks - 1)) conv=notrunc 2>/dev/null
"$lab" storage-volume-endpoint "$inputs" "$out/header-only.img" "$out/incomplete.img" \
    "--native=$out/header-only.img" > "$out/incomplete.json"
if /sbin/fsck_apfs -n "$out/incomplete.img" > "$out/incomplete.log" 2>&1; then
    print -u2 'Accepted an APFS header without a checkpoint'
    exit 1
fi
grep -Fq 'no valid checkpoint found' "$out/incomplete.log"
print "Verified that GPT and NXSB readback alone cannot establish APFS consistency"

mounted="$out/mounted"
function eject_native_volume() {
    if [[ -d "$mounted" ]] && [[ $(diskutil info -plist "$mounted" | plutil -extract MountPoint raw -o - -) == "$mounted" ]]; then
        diskutil eject "$mounted" || { print -u2 "Could not eject $mounted"; exit 1; }
    fi
}
trap 'eject_native_volume; print -u2 "Retained ANS native reports in $out"' EXIT
function mount_field() { plutil -extract "$1" raw -o - "$out/info.plist"; }
for attempt in 1 2; do
    diskutil image attach --readOnly --nobrowse --mountPoint "$mounted" "$out/readback.img" > "$out/attach.log"
    diskutil info -plist "$mounted" > "$out/info.plist"
    [[ $(mount_field MountPoint) == "$mounted" && $(mount_field VolumeName) == D16ANSRoot ]]
    [[ $(mount_field FilesystemType) == apfs && $(mount_field WritableMedia) == false ]]
    [[ $(mount_field WritableVolume) == false && $(mount_field Writable) == false ]]
    uuid=$(mount_field VolumeUUID)
    [[ -n $uuid ]]
    grep -Fiq "$uuid" "$out/check.log"
    [[ $(stat -f %i "$mounted") == 2 && $(stat -f %d "$mounted") != $(stat -f %d "$out") ]]
    [[ $(readlink "$mounted/etc") == private/etc ]]
    for file in sbin/launchd usr/lib/dyld etc/ans-volume System/Library/ANSFixture/Blocks; do
        [[ -f "$mounted/$file" && ! -L "$mounted/$file" && ! -x "$mounted/$file" ]]
        [[ $(stat -f %d "$mounted/$file") == $(stat -f %d "$mounted") ]]
        cmp "$out/source/$file" "$mounted/$file"
    done
    eject_native_volume
    [[ ! -d "$mounted" && $(shasum -a 256 "$out/readback.img") == "$before" ]]
    print "Verified read-only APFS volume root, relative symlink and four files on macOS mount $attempt"
done
trap - EXIT
rm -rf "$out"
