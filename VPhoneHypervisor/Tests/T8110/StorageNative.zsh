#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-ans-native.XXXXXXXX")
out=${out:A}
trap 'if (( $? != 0 )); then print -u2 "Retained ANS native reports in $out"; fi' EXIT
trap 'exit 1' INT TERM HUP

source ./StorageFixture.zsh
pages=257
if [[ ${3:-} == --root || ${3:-} == --metadata ]]; then pages=5121; fi
create_ans_root_fixture "$out" "$pages"

backend="--native=$out/test.img"
comparison=paired
if [[ ${3:-} == --stepped || ${3:-} == --stepped-delays ]]; then
    "$lab" storage-media "$out/test.img" "$out/namespace.img" > "$out/layout.json"
    backend="--native-stepped=$out/namespace.img"
    diskHash=$(shasum -a 256 "$out/namespace.img")
    comparison=stepped
fi

function native_field() { plutil -extract "volume.native.$1" raw -o - "$out/paired.json"; }

# Check the exact failing stage and the absence of a partial readback.
function expect_native_timeout() {
    local phase=$1 result=0
    shift
    "$lab" "$mode" "$inputs" "$out/test.img" "$out/unexpected.img" "--steps=$steps" "$@" \
        > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
    grep -Fxq "vphone-t8110-lab: EL1 ANS $phase timeout after 4 steps" "$out/rejected.err"
}

cases=(0,0,0 2,3,4 4,4,4 5,4,4 4,5,4 4,4,5)
sweep=0
if [[ ${3:-} == --native-delays || ${3:-} == --stepped-delays ]]; then
    sweep=1
    cases=( {0..5},{0..5},{0..5} )
fi
for profile in endpoint ap-first masked smp; do
    mode=storage-volume-$profile
    successes=0 bootTimeouts=0 enableTimeouts=0 readTimeouts=0
    for steps in $cases; do
        print -r -- "$mode --steps=$steps" > "$out/case"
        # When several budgets are exceeded, the first wait must fail.
        phase=""
        case $steps in
            5,*,*) phase=boot; (( ++bootTimeouts )) ;;
            *,5,*) phase=enable; (( ++enableTimeouts )) ;;
            *,*,5) phase=read; (( ++readTimeouts )) ;;
        esac
        if [[ -n $phase ]]; then
            if (( sweep )); then expect_native_timeout "$phase"; fi
            expect_native_timeout "$phase" "$backend"
            continue
        fi
        "$lab" "$mode" "$inputs" "$out/test.img" "$out/control.img" "--steps=$steps" > "$out/control.json"
        "$lab" "$mode" "$inputs" "$out/test.img" "$out/paired.img" "--steps=$steps" "$backend" > "$out/paired.json"
        cmp "$out/control.img" "$out/paired.img"
        normalize_native_report "$out/control" "$profile"
        normalize_native_report "$out/paired" "$profile"
        if [[ $comparison == stepped ]]; then
            check_ans_stepped "$out/paired.json" "$steps"
            if [[ $profile == endpoint && $steps == 0,0,0 ]]; then cp "$out/control.img" "$out/readback.img"; fi
        elif [[ $steps == 0,0,0 ]]; then
            "$lab" "$mode" "$inputs" "$out/test.img" "$out/direct.img" "--native-io=$out/test.img" > "$out/direct.json"
            cmp "$out/control.img" "$out/direct.img"
            normalize_native_report "$out/direct" "$profile"
            [[ $(plutil -extract volume.native.guestIO raw -o - "$out/direct.plist") == true ]]
            plutil -remove volume.native.guestIO "$out/direct.plist"
            diff -u "$out/paired.plist" "$out/direct.plist"
            if [[ $profile == endpoint ]]; then cp "$out/direct.img" "$out/readback.img"; fi
            rm -f "$out/direct.img"
            print "Verified EL1 using native queues, data and storage interrupts for $profile"
        fi
        plutil -remove volume.native "$out/paired.plist"
        diff -u "$out/control.plist" "$out/paired.plist"
        reads=$(plutil -extract volume.ioReads raw -o - "$out/control.json")
        (( $(native_field commands) == 6 + reads && $(native_field interrupts) == 6 + reads ))
        (( $(native_field reads) == reads && $(native_field firstComparedBytes) == 8192 ))
        [[ $(native_field rtkitReady.4) == false && $(native_field rtkitReady.5) == true ]]
        [[ $(native_field serviceReady.6) == false && $(native_field serviceReady.7) == true ]]
        if [[ $comparison == paired ]]; then
            (( $(native_field bootStatus.0) == 0xde71ce55 && $(native_field csts.1) == 1 ))
        fi
        expected=false
        if [[ $profile == masked ]]; then expected=true; fi
        [[ $(native_field firstMasked) == $expected ]]
        cmp "$out/readback.img" "$out/paired.img"
        rm -f "$out/"{paired,control}.img
        (( ++successes ))
    done
    if (( sweep )); then
        (( successes == 125 && bootTimeouts == 36 && enableTimeouts == 30 && readTimeouts == 25 ))
        print "Verified $comparison $profile cases (success=$successes bootTimeout=$bootTimeouts enableTimeout=$enableTimeouts readTimeout=$readTimeouts)"
    elif [[ $comparison == stepped ]]; then
        (( successes == 3 && bootTimeouts == 1 && enableTimeouts == 1 && readTimeouts == 1 ))
        print "Verified stepped $profile with $reads reads at 0/0/0, 2/3/4 and 4/4/4, and three timeouts"
    else
        (( successes == 3 && bootTimeouts == 1 && enableTimeouts == 1 && readTimeouts == 1 ))
        print "Verified native ANS2 $profile at three timing settings with $reads reads and three separate timeouts"
    fi
done

if "$lab" storage-volume "$inputs" "$out/test.img" "$out/unexpected.img" "--native=$out/test.img" \
    > "$out/rejected.json" 2> "$out/rejected.err"; then
    print -u2 "Accepted the single-page control as a native endpoint sequence"
    exit 1
fi
[[ ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
grep -Fxq 'vphone-t8110-lab: Native ANS comparison requires the two-page endpoint map' "$out/rejected.err"

if "$lab" storage-volume-endpoint "$inputs" "$out/test.img" "$out/unexpected.img" --steps=0,0,1 "--native-io=$out/test.img" \
    > "$out/rejected.json" 2> "$out/rejected.err"; then
    print -u2 "Accepted delayed reads with synchronous native I/O"
    exit 1
fi
[[ ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
grep -Fxq 'vphone-t8110-lab: Direct native ANS I/O requires zero delay' "$out/rejected.err"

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
    sources=(native native-io)
    input="$out/different.img"
    if [[ $comparison == stepped ]]; then
        sources=(native-stepped)
        input="$out/different-$lba.img"
        "$lab" storage-media "$out/different.img" "$input" > "$out/layout.json"
    fi
    for source in $sources; do
        if "$lab" storage-volume-endpoint "$inputs" "$out/test.img" "$out/unexpected.img" "--$source=$input" \
            > "$out/rejected.json" 2> "$out/rejected.err"; then
            print -u2 "Accepted mismatched $source data at LBA $lba"
            exit 1
        fi
        [[ ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
        grep -Fxq "vphone-t8110-lab: Native ANS DMA mismatch at LBA $lba" "$out/rejected.err"
    done
done
print "Verified rejection of divergent native data on the first GPT and APFS reads"
if [[ $comparison == stepped ]]; then
    [[ $(shasum -a 256 "$out/namespace.img") == "$diskHash" ]]
fi
if [[ ${3:-} != --root && ${3:-} != --metadata ]]; then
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
function metadata_field() { plutil -extract "volume.metadata.$1" raw -o - "$out/metadata.json"; }
function verify_metadata_inode() {
    local inode mode
    inode=$(stat -f %i "$1")
    mode=$(stat -f %p "$1")
    [[ $(printf '%o' "$(metadata_field inodeModes.$inode)") == "$mode" ]]
}
if [[ $3 == --metadata ]]; then
    for profile in endpoint ap-first masked smp; do
        mode=storage-volume-$profile
        "$lab" "$mode" "$inputs" "$out/test.img" "$out/metadata.img" \
            --metadata=D16ANSRoot "--native-io=$out/test.img" > "$out/metadata.json"
        "$lab" "$mode" "$inputs" "$out/test.img" "$out/delayed.img" \
            --steps=2,3,4 --metadata=D16ANSRoot "--native=$out/test.img" > "$out/delayed.json"
        cmp "$out/metadata.img" "$out/readback.img"
        cmp "$out/metadata.img" "$out/delayed.img"
        plutil -extract volume.metadata xml1 -o "$out/direct-metadata.plist" "$out/metadata.json"
        plutil -extract volume.metadata xml1 -o "$out/delayed-metadata.plist" "$out/delayed.json"
        cmp "$out/direct-metadata.plist" "$out/delayed-metadata.plist"
        if [[ $profile == endpoint ]]; then
            cp "$out/direct-metadata.plist" "$out/reference.plist"
            cp "$out/metadata.img" "$out/readback.img"
        fi
        cmp "$out/direct-metadata.plist" "$out/reference.plist"
        count=$(metadata_field blocks)
        (( count > 1 && $(metadata_field blocks.0) == 0 && $(metadata_field passes) == 2 ))
        total=$(( reads + 2 * count ))
        for report in metadata delayed; do
            json="$out/$report.json"
            (( $(plutil -extract volume.ioReads raw -o - "$json") == total ))
            (( $(plutil -extract volume.cqWraps raw -o - "$json") == total / 4 ))
            (( $(plutil -extract volume.native.interrupts raw -o - "$json") == total + 6 ))
            (( $(plutil -extract timing.firstEvent raw -o - "$json") == 8 ))
            (( $(plutil -extract volume.firstContainerEvent raw -o - "$json") == 11 ))
        done
        rm -f "$out/metadata.img" "$out/delayed.img"
        print "Verified $profile with two passes of $count APFS metadata reads, $total total reads and $(( total / 4 )) I/O CQ wraps"
    done

    # Change one byte in the final requested filesystem tree block.
    # The copied image retains a valid GPT, NXSB and checkpoint.
    last=$(metadata_field blocks.$((count - 1)))
    (( last > 0 && last < blocks ))
    offset=$((sector * first + last * 4096 + 256))
    cp "$out/test.img" "$out/changed.img"
    byte=$(od -An -tu1 -j "$offset" -N 1 "$out/test.img")
    printf "\\$(printf '%03o' $((byte ^ 1)))" | dd of="$out/changed.img" bs=1 seek="$offset" conv=notrunc 2>/dev/null
    firstLBA=$(plutil -extract volume.layout.firstLBA raw -o - "$out/metadata.json")
    for check in transfer tree name; do
        image="$out/test.img"
        reference="$out/changed.img"
        name=D16ANSRoot
        case $check in
            transfer) error="Native ANS DMA mismatch at LBA $((firstLBA + last))" ;;
            tree) image="$reference"; error="Invalid checksum on FS Root B-tree node at block $last" ;;
            name) reference="$image"; name=MissingRoot; error="APFS volume not found" ;;
        esac
        result=0
        "$lab" storage-volume-endpoint "$inputs" "$image" "$out/unexpected.img" \
            "--metadata=$name" "--native-io=$reference" > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
        [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
        grep -Fq "$error" "$out/rejected.err"
    done
    print "Verified separate ANS DMA, filesystem tree and missing volume failures before output"
fi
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
    if [[ $3 == --metadata ]]; then
        verify_metadata_inode "$mounted"
        verify_metadata_inode "$mounted/etc"
        verify_metadata_inode "$mounted/private/etc"
    fi
    for file in sbin/launchd usr/lib/dyld etc/ans-volume System/Library/ANSFixture/Blocks; do
        [[ -f "$mounted/$file" && ! -L "$mounted/$file" && ! -x "$mounted/$file" ]]
        [[ $(stat -f %d "$mounted/$file") == $(stat -f %d "$mounted") ]]
        cmp "$out/source/$file" "$mounted/$file"
        if [[ $3 == --metadata ]]; then verify_metadata_inode "$mounted/$file"; fi
    done
    if [[ $3 == --metadata ]]; then print "Matched seven inode numbers and modes on macOS mount $attempt"; fi
    eject_native_volume
    [[ ! -d "$mounted" && $(shasum -a 256 "$out/readback.img") == "$before" ]]
    print "Verified read-only APFS volume root, relative symlink and four files on macOS mount $attempt"
done
trap - EXIT
rm -rf "$out"
