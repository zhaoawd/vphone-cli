#!/bin/zsh
set -euo pipefail

# H32 offline inventory only. Never attach the image or launch a guest.
lab=${1:a}
inputs=${2:a}
report=${3:a}/ap-rootfs-map.h32.json
reference=${0:a:h}/Baselines/ap-rootfs-map.h32.json
if [[ ! -f "$inputs/Disk.img" ]]; then
    print '[SKIP] ap-rootfs-map missing Disk.img'
    exit 0
fi
if [[ "$report" -ef "$reference" ]]; then
    print -u2 'Refusing to overwrite the H32 reference'
    exit 1
fi

function check_inventory() {
    local field expected actual
    while read -r field expected; do
        actual=$(plutil -extract "$field" raw -o - "$report")
        if [[ $actual != "$expected" ]]; then
            print -u2 "ap-rootfs-map $field expected $expected, got $actual"
            exit 1
        fi
    done
}

for trial in {1..20}; do
    "$lab" ap-rootfs-map "$inputs" > "$report"
    if (( trial == 1 )); then
        # The prepared tree matches its recorded root hash. The firmware
        # SystemVolume payload differs in the fixed 527cf3234 inventory.
        check_inventory <<'H32'
cpuCount 6
ans.queueEntries 64
ans.sartVersion 3
diskBytes 34359783424
partition.sectorBytes 4096
partition.firstLBA 6
partition.lastLBA 8388613
apfsBlockBytes 4096
rootDeviceArgument rd=disk0s1
volumes 8
volumes.0.role 1
volumes.1.role 64
volumes.2.role 256
volumes.3.role 320
volumes.4.role 16
volumes.5.role 8
volumes.6.role 192
volumes.7.role 128
volumes.0.sealed true
volumes.0.unencrypted true
rootHash.bytes 208
snapshotMatchesRootHash true
systemTreeMatchesRootHash true
rootHashMatchesFirmware false
allVolumes.bytes 94128
allVolumes.entryCount 3921
cryptex.bytes 3960
cryptex.entryCount 164
missingCryptexEntries 0
allVolumesMatchFirmwareEntries true
cryptexMatchesFirmwareEntries true
H32
    fi
    cmp "$reference" "$report"
done
print '[PASS] ap-rootfs-map H32 20/20 byte comparisons'
