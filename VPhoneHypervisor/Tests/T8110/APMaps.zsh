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

# Keep device-tree fields and model constants separate from the two
# archived whole reports. No firmware worker runs for a map command.
function check_map_fields() {
    local mode=$1 field expected actual
    "$lab" "$mode" "$inputs" </dev/null > "$mode.json"
    while read -r field expected; do
        actual=$(plutil -extract "$field" raw -o - "$mode.json")
        if [[ $actual != "$expected" ]]; then
            print -u2 "$mode $field expected $expected, got $actual"
            exit 1
        fi
    done
}

check_map_fields ap-display-map <<'H29'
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

check_map_fields ap-gfx-map <<'H30'
gfxAsc0Base 0x206400000
sgxCoreBase 0x204000000
sgxFenderBase 0x204d00000
sgxFenderGpuIdValue 0x5001000
sgxFenderCoreMaskAP 0xf
sgxFenderCoreMaskFW 0x0
sgxFenderDmSlotsOffset 0x4018
sgxFenderDmSlotsValue 0x3220000
sgxFenderMgpuCfgValue 0x1111
gfxFirmwareMember b000
uatCarveoutBytes 4194304
uatGx2sOffset 0x40000
uatGptbOffset 0x44000
uatPplbOffset 0x48000
uatFirmwareOffset 0x100000
sgxCdmContextOffset 0x10200
sgxCdmContextShift 8
sgxUscExecBaseCdmOffset 0x10070
sgxCdmKickOffset 0x1a458
gpuPerfStateCount 7
gpuNumPerfStates 6
uscExecHeapBase 0x1100000000
ioGpuSegmentGroupBytes 64
ioGpuSegmentGroupMaxResources 6
renderWidth 1125
renderHeight 2436
renderStrideBytes 4544
renderLaunches 13
renderThreads 691832
renderBytesWritten 11069216
H30
print "Verified H30 offline G14P and display map"
