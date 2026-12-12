#!/bin/zsh
# Compare a fresh Launchpad VM with its import before the first boot of the copy.
# Stop both machines first. No VM is started, stopped or modified here.
set -euo pipefail
if (( $# != 2 )); then
    print -u2 "usage: zsh ${0:a:h}/${0:t} <source VM directory> <imported VM directory>"
    exit 2
fi
src=${1:A}
dst=${2:A}
[[ -d "$src" && -d "$dst" && ! "$src" -ef "$dst" ]] || exit 2
for vm in "$src" "$dst"; do
    [[ ! -S "$vm/vphone.sock" ]] || { print -u2 "VM control socket present"; exit 1; }
done

for item in config.plist launchpad.json OpenAVB.bin OpenSEP.bin nvram.bin SEPStorage \
    PatchPlan.plist PatchReceipt.plist PatchSelection.plist restore-info.json Disk.img; do
    a="$src/$item"
    b="$dst/$item"
    [[ -f "$a" && ! -L "$a" && -f "$b" && ! -L "$b" && ! "$a" -ef "$b" ]] ||
        { print -u2 "missing or non-independent file: $item"; exit 1; }
    cmp "$a" "$b"
    print -r -- "matched $item"
done

# Use the same allocation tolerance as BundleTransferTests on a real APFS disk.
integer logical before after
logical=$(stat -f %z "$src/Disk.img")
before=$(stat -f %b "$src/Disk.img")
after=$(stat -f %b "$dst/Disk.img")
(( before *= 512, after *= 512 ))
print "logical=$logical source_allocated=$before imported_allocated=$after"
(( logical > before && (logical - after) * 2 >= logical - before )) ||
    { print -u2 "expected a sparse source and at least half its holes after import"; exit 1; }
