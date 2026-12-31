#!/bin/zsh
set -euo pipefail

# Compare complete offline maps with the retained D16AP reports. Do not
# enter the live AP observations in APEntry.zsh or overwrite a reference.
lab=${1:a}
inputs=${2:a}
manifest=${0:a:h}/APMaps.sha256
out=$(mktemp -d "${TMPDIR:-/tmp}/t8110-ap-maps.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
cd "$out"
while read -r digest report; do
    "$lab" "${report%%.*}" "$inputs" > "$report"
done < "$manifest"
shasum -a 256 -c "$manifest"

# Keep the H29 field checks separate from the two archived whole reports.
# These include both device-tree properties and model constants.
"$lab" ap-display-map "$inputs" > ap-display-map.json
while read -r field expected; do
    actual=$(plutil -extract "$field" raw -o - ap-display-map.json)
    if [[ $actual != "$expected" ]]; then
        print -u2 "ap-display-map $field expected $expected, got $actual"
        exit 1
    fi
done <<'H29'
smcAsc0Base 0x23e400000
smcSramBase 0x23fe00000
sepAsc0Base 0x25e400000
sepBootResumedOpcode 0x6c
sepOsActiveOpcode 0xd
sepAliveState 8
pmgrPtdBase 0x23b3c0000
spi3Base 0x23510c000
spi3IRQ 651
dcpAsc0Base 0x231c00000
disp0W0Base 0x230000000
disp0W1Base 0x230800000
dartDcpStream 5
dartDcpVmBase 0x802000000
dartDisp0ScanoutStream 0
dartDisp0PiodmaStream 4
uptsqModeReqOffset 0x4584c
uptsqCommitOffset 0x44828
dispSwapDoneBit 10
panelWidth 1125
panelHeight 2436
panelStrideBytes 4544
ioSurfaceCacheModeRT 0x700
dcpLinkVersion 0xd30100
dcpRpcSwapSubmitTag A407
dcpRpcSwapCompleteTag D589
H29
print "Verified H29 offline peripheral and display map"
