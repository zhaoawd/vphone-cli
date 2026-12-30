#!/bin/zsh
set -euo pipefail

# Ordinary non-executable files in a new, unencrypted test image.
function create_ans_root_fixture() {
    local out=$1 pages=$2 i
    mkdir -p "$out/source"/{sbin,usr/lib,private/etc,System/Library/ANSFixture}
    print -r -- 'T8110 non-executable file lookup fixture A' > "$out/source/sbin/launchd"
    print -r -- 'T8110 non-executable file lookup fixture B' > "$out/source/usr/lib/dyld"
    print -r -- 'T8110 read-only APFS fixture' > "$out/source/private/etc/ans-volume"
    ln -s private/etc "$out/source/etc"
    for ((i=1; i<=pages; i++)); do printf '%04096d' "$i"; done > "$out/source/System/Library/ANSFixture/Blocks"
    diskutil image create from --format RAW --volumeName D16ANSRoot "$out/source" "$out/test.img" > /dev/null
}

# Compare each status poll and the file bytes observed at the first
# doorbell and after each step. Seven early boot samples precede the
# final RTKit dependency. CSTS also has a disabled poll at each end.
function check_ans_stepped() {
    local json=$1 steps=$2 i boot enable delay
    local -a polls=(0 0 0 0 0 0 0) csts=(0) bytes=()
    IFS=, read -r boot enable delay <<< "$steps"
    for ((i=0; i<boot; i++)); do polls+=(0); done
    polls+=($((0xde71ce55)))
    for ((i=0; i<enable; i++)); do csts+=(0); done
    csts+=(1 0)
    for ((i=0; i<delay; i++)); do bytes+=(0); done
    bytes+=(8192)
    [[ $(plutil -extract timing.steps json -o - "$json") == "[$steps]" ]]
    [[ $(plutil -extract volume.native.steps json -o - "$json") == "[$steps]" ]]
    [[ $(plutil -extract volume.native.bootStatus json -o - "$json") == "[${(j:,:)polls}]" ]]
    [[ $(plutil -extract volume.native.csts json -o - "$json") == "[${(j:,:)csts}]" ]]
    [[ $(plutil -extract volume.native.firstReadFileBytes json -o - "$json") == "[${(j:,:)bytes}]" ]]
    [[ $(plutil -extract volume.native.guestIO raw -o - "$json") == true ]]
    (( $(plutil -extract volume.native.startupReplies raw -o - "$json") == 5 ))
    (( $(plutil -extract volume.native.fileReadBytes raw -o - "$json") == 4096 * $(plutil -extract volume.ioBlocks raw -o - "$json") ))
    (( $(plutil -extract timing.firstEvent raw -o - "$json") == 8 ))
    (( $(plutil -extract volume.firstContainerEvent raw -o - "$json") == 11 ))
}

function normalize_native_report() {
    local report=$1 profile=$2 i
    plutil -convert xml1 -o "$report.plist" "$report.json"
    if [[ $profile == smp ]]; then
        # Independently scheduled vCPUs can receive an IPI before WFI.
        # Keep every delivery, slice, CRC and acknowledgment in the diff.
        [[ $(plutil -extract cluster.acknowledged raw -o - "$report.json") == 192 ]]
        for i in {0..5}; do
            plutil -remove "cluster.cores.$i.waits" "$report.plist"
            plutil -remove "cluster.cores.$i.earlyReturns" "$report.plist"
        done
    fi
}
