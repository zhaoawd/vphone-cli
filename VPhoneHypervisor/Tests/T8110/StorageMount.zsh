#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
frames=0
frameArgs=()
if [[ ${3:-} == --mount-display || ${3:-} == --mount-stepped-display ]]; then
    shaders=${4:a}
    frames=$5
    [[ $frames == 6 || $frames == 82 ]]
fi
cd "${0:a:h}"
source ./StorageFixture.zsh
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-ans-mount.XXXXXXXX")
out=${out:A}
mounted="$out/mounted"
session="$out/session"
worker=""

function wait_ans_mount() {
    local code=0
    wait "$worker" || code=$?
    worker=""
    return "$code"
}

function stop_ans_mount() {
    if [[ -d $mounted ]] && [[ $(diskutil info -plist "$mounted" | plutil -extract MountPoint raw -o - -) == "$mounted" ]]; then
        diskutil eject "$mounted"
    fi
    if [[ -n $worker ]]; then
        if [[ -f $session ]]; then mv "$session" "$out/aborted"; fi
        wait_ans_mount || true
    fi
    if [[ -s $out/lab.err ]]; then head -5 "$out/lab.err" >&2; fi
    print -u2 "Retained ANS mount reports in $out"
}
trap stop_ans_mount EXIT
trap 'exit 1' INT TERM HUP

create_ans_root_fixture "$out" 5121
image="$out/test.img"
original=$(shasum -a 256 "$image")
"$lab" storage-volume-endpoint "$inputs" "$image" "$out/control.img" --metadata=D16ANSRoot > "$out/control.json"
function ans_reference() { plutil -extract "$1" raw -o - "$out/control.json"; }
function ans_result() { plutil -extract "$1" raw -o - "$out/$profile.json"; }
function ans_info() { plutil -extract "$1" raw -o - "$out/info.plist"; }
blocks=$(ans_reference volume.layout.partitionBlocks)
linear=$((4 + (blocks - 1 + 31) / 32))
/sbin/fsck_apfs -n "$out/control.img" > "$out/check.log" 2>&1
grep -Fq 'Checking the fsroot tree' "$out/check.log"

backend=--native-io
rootOptions=()
medium=$image
sector=$(ans_reference volume.layout.sourceBlockBytes)
first=$(ans_reference volume.layout.sourceFirstLBA)
if [[ ${3:-} == --file || ${3:-} == --startup || ${3:-} == --mount-root || ${3:-} == --mount-stepped || $frames != 0 ]]; then
    backend=--native-${3#--}
    if [[ $3 == --mount-stepped || $3 == --mount-stepped-display ]]; then
        backend=--native-stepped
        rootOptions=(--verify-root=D16ANSRoot)
    elif [[ $3 == --mount-root || $frames != 0 ]]; then
        backend=--native-startup
        rootOptions=(--verify-root=D16ANSRoot)
    fi
    medium="$out/namespace.img"
    "$lab" storage-media "$image" "$medium" > "$out/source.json"
    "$lab" storage-media "$medium" "$out/second.img" > "$out/namespace.json"
    cmp "$medium" "$out/second.img"
    sector=$(plutil -extract sourceBlockBytes raw -o - "$out/namespace.json")
    first=$(plutil -extract sourceFirstLBA raw -o - "$out/namespace.json")
    (( sector == 4096 && first == $(ans_reference volume.layout.firstLBA) ))
    (( $(stat -f %z "$medium") == (blocks + 11) * 4096 ))
    dd if="$medium" bs=4096 skip="$first" count="$blocks" 2>/dev/null | cmp - "$out/control.img"
    diskHash=$(shasum -a 256 "$medium")
    result=0
    "$lab" storage-media "$image" "$medium" > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    [[ $result == 1 && ! -s "$out/rejected.json" && $(shasum -a 256 "$medium") == "$diskHash" ]]
    grep -Fxq 'vphone-t8110-lab: ANS namespace already exists' "$out/rejected.err"
    # A nonzero padding byte would be lost by normalizing the GPT again.
    # Reject that input before the C board opens it as a raw namespace.
    printf '\001' | dd of="$out/second.img" bs=1 seek=512 conv=notrunc 2>/dev/null
    result=0
    "$lab" storage-volume-endpoint "$inputs" "$image" "$out/unexpected.img" \
        "$backend=$out/second.img" > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
    grep -Fxq 'vphone-t8110-lab: Native ANS file requires a normalized 4 KiB namespace' "$out/rejected.err"
    print "Verified repeatable 4 KiB GPT layout, intact partition, exclusive creation and file format rejection"
fi

# No listener without an explicit direct driver and a new session file.
for control in shadow existing; do
    option="--native=$image"
    expected="ANS mount requires a new session file and direct native I/O"
    if [[ $control == existing ]]; then
        print -r -- "unchanged" > "$session"
        option="$backend=$medium"
        expected="Expected a new ANS mount session file"
    fi
    result=0
    "$lab" storage-volume-endpoint "$inputs" "$image" "$out/unexpected.img" "--mount=$session" "$option" \
        > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
    [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" ]]
    grep -Fxq "vphone-t8110-lab: $expected" "$out/rejected.err"
    if [[ $control == existing ]]; then
        [[ $(<"$session") == unchanged ]]
        mv "$session" "$out/existing"
    else
        [[ ! -e $session ]]
    fi
done

if [[ $backend == --native-stepped ]]; then
    # A session is published only after EL1 has completed all GPT reads.
    for steps in 5,4,4 4,5,4 4,4,5; do
        case $steps in
            5,*,*) phase=boot ;;
            *,5,*) phase=enable ;;
            *,*,5) phase=read ;;
        esac
        result=0
        "$lab" storage-volume-endpoint "$inputs" "$image" "$out/unexpected.img" "--steps=$steps" \
            "--mount=$session" "${rootOptions[@]}" "$backend=$medium" \
            > "$out/rejected.json" 2> "$out/rejected.err" || result=$?
        [[ $result == 1 && ! -s "$out/rejected.json" && ! -e "$out/unexpected.img" && ! -e $session ]]
        grep -Fxq "vphone-t8110-lab: EL1 ANS $phase timeout after 4 steps" "$out/rejected.err"
    done
    print "Verified no mount session, image or report on boot, enable and first-read timeouts"
fi

function compare_ans_startup() {
    local profile=$1 pathMode report i
    for pathMode in file startup; do
        report="$out/$profile-$pathMode"
        "$lab" "storage-volume-$profile" "$inputs" "$image" "$report.img" --metadata=D16ANSRoot \
            "--native-$pathMode=$medium" > "$report.json"
        cmp "$out/control.img" "$report.img"
        normalize_native_report "$report" "$profile"
    done
    # Check both policies before removing the two startup differences.
    local baseline="$out/$profile-file.plist" native="$out/$profile-startup.plist"
    for i in {0..6}; do
        (( $(plutil -extract "timing.management.$i.status" raw -o - "$baseline") == 0 ))
        (( $(plutil -extract "timing.management.$i.status" raw -o - "$native") == 0xde71ce55 ))
        plutil -replace "timing.management.$i.status" -integer 0 "$native"
    done
    (( $(plutil -extract volume.native.startupReplies raw -o - "$native") == 5 ))
    plutil -remove volume.native.startupReplies "$native"
    diff -u "$baseline" "$native"
    print "Matched $profile metadata, queues, interrupts and readback across both startup policies"
}

function check_mounted_inode() {
    local inode mode
    inode=$(stat -f %i "$1")
    mode=$(stat -f %p "$1")
    [[ $(printf '%o' "$(ans_reference volume.metadata.inodeModes.$inode)") == "$mode" ]]
    [[ $(stat -f %d "$1") == $(stat -f %d "$mounted") ]]
}

function start_ans_mount() {
    local native=$1 attempt report=${2:-$profile}
    local -a args=(storage-volume-$profile "$inputs" "$image" "$out/$report.img")
    if (( $#frameArgs )); then args=("${frameArgs[@]}" "--storage-volume-$profile=$image"); fi
    if [[ $backend == --native-stepped ]]; then args+=("--steps=$mountSteps"); fi
    "$lab" "${args[@]}" \
        "--mount=$session" "${rootOptions[@]}" "$backend=$native" > "$out/$report.json" 2> "$out/lab.err" &
    worker=$!
    for attempt in {1..200}; do
        if [[ -s $session ]]; then break; fi
        kill -0 "$worker" 2>/dev/null
        sleep 0.05
    done
    [[ -s $session && $(stat -f %Lp "$session") == 600 ]]
    url=$(head -1 "$session")
    [[ $url == http://127.0.0.1:<->/*/volume.img ]]
}

# The first request spans a page boundary. The second one needs two
# commands. A mismatch in its last command must withhold the entire reply.
profile=endpoint
mountSteps=2,3,4
offset=$((sector * first + 33 * 4096))
cp "$medium" "$out/different.img"
byte=$(od -An -tu1 -j "$offset" -N 1 "$medium")
printf "\\$(printf '%03o' $((byte ^ 1)))" | dd of="$out/different.img" bs=1 seek="$offset" conv=notrunc 2>/dev/null
start_ans_mount "$out/different.img"
client=(/usr/bin/curl -q --noproxy '*' --proto '=http' --silent --max-time 5)
"${client[@]}" --fail --range 4095-4096 "$url" > "$out/boundary"
dd if="$out/control.img" bs=1 skip=4095 count=2 2>/dev/null | cmp - "$out/boundary"
[[ $(tail -1 "$session") == "4095 2 1 2" ]]
if "${client[@]}" --range 4095-135169 "$url" > "$out/partial"; then
    print -u2 "Received a successful response for divergent native data"
    exit 1
fi
result=0
wait_ans_mount || result=$?
[[ $result == 1 && ! -s "$out/partial" && ! -s "$out/endpoint.json" && ! -e "$out/endpoint.img" ]]
grep -Fxq "vphone-t8110-lab: Native ANS DMA mismatch at LBA $(( $(ans_reference volume.layout.firstLBA) + 32 ))" "$out/lab.err"
[[ $(wc -l < "$session") -eq 2 ]]
mv "$session" "$out/divergent.ranges"
print "Verified unaligned range and no partial response after a second-command DMA mismatch"

if (( $#rootOptions )); then
    # A partial response can touch the same DMA page as a complete block.
    for last in 4094 4095; do
        start_ans_mount "$medium"
        "${client[@]}" --fail --range "0-$last" "$url" > "$out/short"
        (( $(stat -f %z "$out/short") == last + 1 ))
        [[ $(tail -1 "$session") == "0 $((last + 1)) 1 1" ]]
        mv "$session" "$out/short-$last.ranges"
        result=0
        wait_ans_mount || result=$?
        [[ $result == 1 && ! -s "$out/endpoint.json" && ! -e "$out/endpoint.img" ]]
        missing=0
        if (( last == 4095 )); then missing=$(ans_reference volume.metadata.blocks.1); fi
        grep -Fxq "vphone-t8110-lab: ANS mount missing complete metadata block $missing" "$out/lab.err"
    done
    print "Rejected a partial container header and a complete header without checkpoint data"
fi

function record_ans_directory() {
    local item target parent inode
    # Walk only the named fixture entries. stat keeps the final symlink
    # separate from the directory named by its relative target.
    for item in "$out/source"/**/*; do
        target="$mounted/${item#"$out/source/"}"
        parent=$(stat -f %i "${target:h}")
        inode=$(stat -f %i "$target")
        print -r -- "$parent ${target:t} $inode"
    done
}

function check_ans_root_responses() {
    local limit=$1 stage=$2 field count i block firstResponse lastResponse=0
    local offset length pages event readEvent headerResponse headerEvent
    read -r offset length _ _ < <(sed -n '2p' "$out/$profile.ranges")
    pages=$(( (offset + length + 4095) / 4096 - offset / 4096 ))
    if (( pages > 32 )); then pages=32; fi
    event=$(ans_result volume.firstContainerEvent)
    (( $(ans_result volume.mount.root.firstRead.offset) == offset ))
    (( $(ans_result volume.mount.root.firstRead.length) == length ))
    (( $(ans_result volume.mount.root.firstRead.block) == offset / 4096 ))
    (( $(ans_result volume.mount.root.firstRead.count) == pages ))
    (( $(ans_result volume.mount.root.firstRead.event) == event ))
    [[ $(ans_result volume.mount.root.volumeUUID) == "${uuid:u}" ]]
    [[ $(ans_result volume.mount.root.directory.1.root) == 2 ]]
    for field in blocks inodeModes; do
        plutil -extract "volume.metadata.$field" xml1 -o "$out/reference.plist" "$out/control.json"
        plutil -extract "volume.mount.root.$field" xml1 -o "$out/observed.plist" "$out/$profile.json"
        cmp "$out/reference.plist" "$out/observed.plist"
    done
    count=$(ans_reference volume.metadata.blocks)
    (( count > 1 && $(ans_result volume.mount.root.firstResponses) == count ))
    (( $(ans_result volume.mount.root.responseEvents) == count ))
    for ((i=0; i<count; i++)); do
        block=$(ans_reference "volume.metadata.blocks.$i")
        read -r firstResponse readEvent < <(awk -v pos="$((block * 4096))" -v first="$event" '
            NR > 1 && $1 <= pos && $1 + $2 >= pos + 4096 { print NR - 1, first - 1 + $3; exit }
        ' "$out/$profile.ranges")
        [[ -n $firstResponse && $firstResponse == $(ans_result "volume.mount.root.firstResponses.$i") ]]
        [[ $readEvent == $(ans_result "volume.mount.root.responseEvents.$i") ]]
        if (( block == 0 )); then headerResponse=$firstResponse headerEvent=$readEvent; fi
        if (( firstResponse > lastResponse )); then lastResponse=$firstResponse; fi
    done
    (( lastResponse <= limit ))
    print "Verified $profile first range offset=$offset length=$length blocks=$pages at event $event, full header in response $headerResponse after event $headerEvent"
    print "Verified $profile root using $count metadata reads from complete responses through request $lastResponse of $limit $stage"
}

function check_ans_mount_root() {
    local parent name inode entries=0
    check_ans_root_responses "$atMount" "at mount"
    while read -r parent name inode; do
        [[ $(ans_result "volume.mount.root.directory.$parent.$name") == "$inode" ]]
        (( ++entries ))
    done < "$out/$profile.directory"
    (( entries == 13 ))
    print "Matched $entries parent, name and inode triples from the $profile mount and its APFS volume UUID"
}

if (( frames )); then
    source ./StorageMountDisplay.zsh
    prepare_ans_display
fi

for profile in endpoint ap-first masked smp; do
    case $profile in
        endpoint|masked) mountSteps=2,3,4 ;;
        ap-first) mountSteps=0,0,0 ;;
        smp) mountSteps=4,4,4 ;;
    esac
    if [[ ${3:-} == --startup ]]; then compare_ans_startup "$profile"; fi
    start_ans_mount "$medium"
    diskutil image attach --readOnly --nobrowse --mountPoint "$mounted" "$url" > "$out/$profile.attach"
    atMount=$(( $(wc -l < "$session") - 1 ))
    (( atMount > 0 ))
    diskutil info -plist "$mounted" > "$out/info.plist"
    [[ $(ans_info MountPoint) == "$mounted" && $(ans_info VolumeName) == D16ANSRoot ]]
    [[ $(ans_info FilesystemType) == apfs && $(ans_info WritableMedia) == false ]]
    [[ $(ans_info WritableVolume) == false && $(ans_info Writable) == false ]]
    uuid=$(ans_info VolumeUUID)
    [[ -n $uuid ]]
    grep -Fiq "$uuid" "$out/check.log"
    [[ $(stat -f %i "$mounted") == 2 && $(stat -f %d "$mounted") != $(stat -f %d "$out") ]]
    [[ $(readlink "$mounted/etc") == private/etc ]]
    check_mounted_inode "$mounted"
    check_mounted_inode "$mounted/etc"
    check_mounted_inode "$mounted/private/etc"
    for file in sbin/launchd usr/lib/dyld etc/ans-volume System/Library/ANSFixture/Blocks; do
        [[ -f "$mounted/$file" && ! -L "$mounted/$file" && ! -x "$mounted/$file" ]]
        check_mounted_inode "$mounted/$file"
        cmp "$out/source/$file" "$mounted/$file"
    done
    afterFiles=$(( $(wc -l < "$session") - 1 ))
    (( afterFiles > atMount ))
    if (( $#rootOptions )); then record_ans_directory > "$out/$profile.directory"; fi
    [[ ! -e "$out/$profile.img" && ! -s "$out/$profile.json" ]]
    diskutil eject "$mounted"
    [[ ! -d $mounted ]]
    mv "$session" "$out/$profile.ranges"
    wait_ans_mount
    if (( frames )); then
        mv "$out/$profile.json" "$out/$profile.frames.json"
        check_ans_display "$profile" "$out/$profile.frames.json"
        plutil -extract guest json -o "$out/$profile.json" "$out/$profile.frames.json"
    else
        cmp "$out/control.img" "$out/$profile.img"
    fi
    [[ $(shasum -a 256 "$image") == "$original" ]]

    # Recompute command and DMA counts directly from the byte intervals.
    awk -v size="$((blocks * 4096))" -v mounted="$atMount" '
        NR == 1 { next }
        {
            if (NF != 4 || $1 < 0 || $2 <= 0 || $1 + $2 > size) exit 1
            pages = int(($1 + $2 + 4095) / 4096) - int($1 / 4096)
            bytes += $2
            blocks += pages
            reads += int((pages + 31) / 32)
            if (reads != $3 || blocks != $4) exit 1
            if ($2 > largest) largest = $2
            if (NR == mounted + 1 && bytes >= size) exit 1
        }
        END { print NR - 1, bytes, reads, blocks, largest }
    ' "$out/$profile.ranges" > "$out/$profile.counts"
    read -r requests bytes reads pages largest < "$out/$profile.counts"
    (( $(ans_result volume.mount.requests) == requests && requests >= afterFiles ))
    (( $(ans_result volume.mount.bytes) == bytes && $(ans_result volume.mount.largestRequest) == largest ))
    (( $(ans_result volume.mount.ioReads) == reads && $(ans_result volume.mount.ioBlocks) == pages ))
    (( $(ans_result volume.ioReads) == linear + reads && $(ans_result volume.ioBlocks) == 11 + blocks + pages ))
    (( $(ans_result volume.cqWraps) == (linear + reads) / 4 ))
    (( $(ans_result volume.native.interrupts) == 6 + linear + reads ))
    (( $(ans_result timing.firstEvent) == 8 && $(ans_result volume.firstContainerEvent) == 11 ))
    [[ $(ans_result volume.native.guestIO) == true ]]
    if (( $#rootOptions )); then check_ans_mount_root; fi
    if [[ $backend != --native-io ]]; then
        [[ $(shasum -a 256 "$medium") == "$diskHash" ]]
        fileBytes=$(ans_result volume.native.fileReadBytes)
        (( fileBytes == (11 + blocks + pages) * 4096 ))
        print "Verified $profile with $fileBytes bytes read from the native namespace file"
    fi
    if [[ $backend == --native-stepped ]]; then
        check_ans_stepped "$out/$profile.json" "$mountSteps"
        print "Verified $profile native ANS steps $mountSteps before the first mount request"
    elif [[ $backend == --native-startup ]]; then
        (( $(ans_result volume.native.startupReplies) == 5 ))
        [[ $(ans_result volume.native.rtkitReady.5) == true && $(ans_result volume.native.serviceReady.6) == false ]]
        [[ $(ans_result volume.native.serviceReady.7) == true ]]
        for i in {0..7}; do
            (( $(ans_result timing.management.$i.status) == 0xde71ce55 ))
        done
        print "Verified $profile with eight preboot status samples and five native RTKit replies"
    else
        (( $(ans_result timing.management.0.status) == 0 && $(ans_result timing.management.6.status) == 0 ))
        (( $(ans_result timing.management.7.status) == 0xde71ce55 ))
    fi
    if [[ $profile == masked ]]; then [[ $(ans_result volume.native.firstMasked) == true ]]; fi
    if [[ $profile == smp ]]; then (( $(ans_result cluster.acknowledged) == 192 )); fi
    print "Verified $profile read-only APFS mount with $atMount ranges at mount, $afterFiles after file reads, $requests total, $bytes bytes, $reads ANS reads and $pages DMA blocks"
done
if [[ $backend == --native-stepped && $frames == 0 ]]; then
    source ./StorageMountOrder.zsh
    check_ans_mount_order
fi
trap - EXIT
rm -rf "$out"
