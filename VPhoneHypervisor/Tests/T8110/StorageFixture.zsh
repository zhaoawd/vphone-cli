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
