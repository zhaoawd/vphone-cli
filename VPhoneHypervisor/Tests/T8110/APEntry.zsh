#!/bin/zsh
set -euo pipefail

# M1 observations for the lab's unpersonalized AP mapping. No firmware
# address in these checks is used to construct or run the guest.
lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
map=$("$lab" ap-map "$inputs")
monitor=$(print -r -- "$map" | plutil -extract monitorBase raw -o - -)
entry=$(print -r -- "$map" | plutil -extract entry raw -o - -)
read_ap_observation() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
for probe in ap-entry ap-setup ap-dram ap-sprr; do
    result=$("$lab" "$probe" "$inputs")
    [[ $(read_ap_observation member) == SPTM ]]
    (( $(read_ap_observation resetIPA) == entry ))
    [[ $(read_ap_observation mmu) == false ]]
    [[ $(read_ap_observation guestSyndrome) == 0x0 ]]
    if [[ $probe == ap-dram || $probe == ap-sprr ]]; then
        [[ $(read_ap_observation changedDataPages) == 5 ]]
        [[ $(read_ap_observation changedTextPages) == 1 ]]
    else
        [[ $(read_ap_observation changedDataPages) == 0 ]]
        [[ $(read_ap_observation changedTextPages) == 0 ]]
    fi
    if [[ $probe == ap-entry ]]; then
        [[ $(read_ap_observation stop) == systemWrite ]]
        [[ $(read_ap_observation systemRegister) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation syndrome) == 0x622807e0 ]]
        (( $(read_ap_observation pcOffset) == 0x9f000 ))
    elif [[ $probe == ap-setup ]]; then
        [[ $(read_ap_observation handledWrites.0) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation osLocked) == false ]]
        [[ $(read_ap_observation stop) == memoryWrite ]]
        [[ $(read_ap_observation syndrome) == 0x93c0804f ]]
        (( $(read_ap_observation pcOffset) == 0x9f080 ))
        (( $(read_ap_observation accessIPA) - monitor == 0x9e010 ))
    elif [[ $probe == ap-dram ]]; then
        [[ $(read_ap_observation handledWrites.0) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation stop) == systemWrite ]]
        [[ $(read_ap_observation systemRegister) == S3_6_C15_C1_0 ]]
        [[ $(read_ap_observation syndrome) == 0x6231bc02 ]]
        (( $(read_ap_observation pcOffset) == 0x9f6c4 ))
    else
        [[ $(read_ap_observation handledWrites.0) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation handledWrites.1) == S3_6_C15_C1_0 ]]
        [[ $(read_ap_observation handledWrites.2) == S3_6_C15_C1_6 ]]
        [[ $(read_ap_observation handledWrites.3) == S3_6_C15_C1_0 ]]
        [[ $(read_ap_observation stop) == systemRead ]]
        [[ $(read_ap_observation systemRegister) == S3_6_C15_C12_4 ]]
        [[ $(read_ap_observation syndrome) == 0x6239bc19 ]]
        (( $(read_ap_observation pcOffset) == 0x9f77c ))
    fi
    print "$probe reproduced SPTM $(read_ap_observation stop) exit"
done

for probe in ap-pac-stall ap-pac ap-mmu-va41 ap-mmu ap-init-nofp ap-init ap-dt ap-sprr-lock ap-gxf ap-cpu-lock ap-sptm-ready ap-uat-handoff ap-iommu ap-txm ap-txm-run ap-xnu ap-xnu-amx ap-xnu-topology ap-xnu-vm ap-xnu-serial ap-xnu-bootstrap ap-xnu-iokit ap-xnu-platform-dt ap-xnu-platform; do
    result=$("$lab" "$probe" "$inputs")
    [[ $(read_ap_observation member) == SPTM ]]
    case "$probe" in
        ap-pac-stall)
            [[ $(read_ap_observation stop) == registerLimit ]]
            [[ $(read_ap_observation mmu) == false ]]
            [[ $(read_ap_observation apSysRegs.apsts) == 0x0 ]]
            (( $(read_ap_observation pcOffset) == 0x9f77c ))
            ;;
        ap-pac)
            [[ $(read_ap_observation stop) == systemRead ]]
            [[ $(read_ap_observation systemRegister) == S3_0_C15_C4_1 ]]
            [[ $(read_ap_observation mmu) == true ]]
            [[ $(read_ap_observation apSysRegs.apsts) == 0x1 ]]
            [[ $(read_ap_observation apSysRegs.apctl) == 0x11 ]]
            [[ $(read_ap_observation apSysRegs.pacKeysWritten) == 6 ]]
            (( $(read_ap_observation pcOffset) == 0x9f944 ))
            ;;
        ap-mmu-va41)
            [[ $(read_ap_observation stop) == deadline ]]
            [[ $(read_ap_observation mmu) == true ]]
            [[ $(read_ap_observation guestSyndrome) == 0x86000004 ]]
            [[ $(read_ap_observation apSysRegs.midr) == 0x610f0300 ]]
            [[ $(read_ap_observation apSysRegs.ehid4) == 0x100000000800 ]]
            [[ $(read_ap_observation apSysRegs.ehid0) == 0x100000000 ]]
            [[ $(read_ap_observation apSysRegs.ehid10) == 0x2000000000000 ]]
            ;;
        ap-mmu)
            [[ $(read_ap_observation stop) == systemRead ]]
            [[ $(read_ap_observation systemRegister) == S3_4_C15_C10_6 ]]
            [[ $(read_ap_observation mmu) == true ]]
            [[ $(read_ap_observation guestSyndrome) == 0x0 ]]
            (( $(read_ap_observation pcOffset) == 0xcc5ac ))
            ;;
        ap-init-nofp)
            [[ $(read_ap_observation stop) == guestVector ]]
            [[ $(read_ap_observation guestSyndrome) == 0x1fe00000 ]]
            [[ $(read_ap_observation apSysRegs.faultInstruction) == 0xac400c22 ]]
            [[ $(read_ap_observation apSysRegs.counterAliasReads) == 1 ]]
            ;;
        ap-init)
            [[ $(read_ap_observation stop) == memoryWrite ]]
            [[ $(read_ap_observation accessIPA) == 0x807aef440 ]]
            [[ $(read_ap_observation apSysRegs.cpacr) == 0x300000 ]]
            (( $(read_ap_observation pcOffset) == 0xa0310 ))
            ;;
        ap-dt)
            [[ $(read_ap_observation stop) == guestVector ]]
            [[ $(read_ap_observation systemRegister) == S3_4_C13_C0_2 ]]
            [[ $(read_ap_observation guestSyndrome) == 0x2000000 ]]
            [[ $(read_ap_observation apSysRegs.faultInstruction) == 0xd51cd048 ]]
            ;;
        ap-sprr-lock)
            [[ $(read_ap_observation stop) == systemWrite ]]
            [[ $(read_ap_observation systemRegister) == S3_6_C15_C1_2 ]]
            [[ $(read_ap_observation sprrConfig) == 0xfb ]]
            [[ $(read_ap_observation apSysRegs.sprrUmask1) == 0x40010 ]]
            [[ $(read_ap_observation apSysRegs.emulatedEL2Ops) == 1 ]]
            (( $(read_ap_observation pcOffset) == 0x9fee0 ))
            ;;
        ap-gxf)
            [[ $(read_ap_observation stop) == systemWrite ]]
            [[ $(read_ap_observation systemRegister) == S3_4_C15_C1_2 ]]
            [[ $(read_ap_observation apSysRegs.guarded) == true ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 1 ]]
            [[ $(read_ap_observation apSysRegs.gxfConfig) == 0x1 ]]
            (( $(read_ap_observation pcOffset) == 0xacda0 ))
            ;;
        ap-cpu-lock)
            [[ $(read_ap_observation stop) == memoryRead ]]
            [[ $(read_ap_observation accessIPA) == 0x210055008 ]]
            [[ $(read_ap_observation apSysRegs.apVmsaCtl) == 0x8000000000000010 ]]
            (( $(read_ap_observation pcOffset) == 0xafcec ))
            ;;
        ap-sptm-ready)
            [[ $(read_ap_observation stop) == deadline ]]
            [[ $(read_ap_observation apSysRegs.gxfConfig) == 0x6f ]]
            [[ $(read_ap_observation apSysRegs.apSecurityCtl0) == 0xffff7ffff7ffffef ]]
            [[ $(read_ap_observation apSysRegs.apSecurityCtl1) == 0x1 ]]
            [[ $(read_ap_observation apSysRegs.panicMessage) == *"gfx-shared-region-base"* ]]
            [[ $(print -r -- "$result" | jq '.apMMIO | length') == 6 ]]
            ;;
        ap-uat-handoff)
            [[ $(read_ap_observation stop) == deadline ]]
            [[ $(read_ap_observation apSysRegs.panicMessage) == *"error -1 getting dart-id"* ]]
            [[ $(print -r -- "$result" | jq '.apMMIO | length') == 6 ]]
            ;;
        ap-iommu)
            [[ $(read_ap_observation stop) == systemRead ]]
            [[ $(read_ap_observation systemRegister) == S2_0_C0_C2_2 ]]
            [[ $(read_ap_observation sprrConfig) == 0xff ]]
            [[ $(read_ap_observation apSysRegs.spsrGL1) == 0x13c0 ]]
            (( $(read_ap_observation pcOffset) == 0x96aa0 ))
            ;;
        ap-txm)
            [[ $(read_ap_observation stop) == guestLowerVector ]]
            [[ $(read_ap_observation guestSyndrome) == 0x9200000f ]]
            [[ $(read_ap_observation apSysRegs.faultInstruction) == 0xf9400001 ]]
            [[ $(read_ap_observation apSysRegs.guestMDSCR) == 0x1000 ]]
            ;;
        ap-txm-run)
            [[ $(read_ap_observation stop) == systemRead ]]
            [[ $(read_ap_observation systemRegister) == S3_5_C15_C5_0 ]]
            [[ $(read_ap_observation pc) == 0xfffffff02b57c040 ]]
            [[ $(read_ap_observation apSysRegs.guarded) == false ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 1 ]]
            [[ $(read_ap_observation apSysRegs.gexitCount) == 1 ]]
            [[ $(read_ap_observation apSysRegs.txmSVCCount) == 22 ]]
            [[ $(read_ap_observation apSysRegs.shadowRebuilds) == 45 ]]
            ;;
        ap-xnu)
            [[ $(read_ap_observation stop) == systemWrite ]]
            [[ $(read_ap_observation systemRegister) == S3_4_C15_C5_0 ]]
            [[ $(read_ap_observation pc) == 0xfffffff02aea6850 ]]
            [[ $(read_ap_observation vectorBase) == 0xfffffff02acdc000 ]]
            [[ $(read_ap_observation apSysRegs.guarded) == false ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 3 ]]
            [[ $(read_ap_observation apSysRegs.gexitCount) == 3 ]]
            [[ $(read_ap_observation apSysRegs.txmSVCCount) == 22 ]]
            [[ $(read_ap_observation apSysRegs.amxidrReads) == 1 ]]
            [[ $(read_ap_observation apSysRegs.apVmsaCtl) == 0x8000000000000011 ]]
            ;;
        ap-xnu-amx)
            [[ $(read_ap_observation stop) == guestVector ]]
            [[ $(read_ap_observation guestFaultPC) == 0xfffffff02aea453c ]]
            [[ $(read_ap_observation guestSyndrome) == 0x96000005 ]]
            [[ $(read_ap_observation vectorBase) == 0xfffffff02acdc000 ]]
            [[ $(read_ap_observation apSysRegs.amxCtl) == 0x100 ]]
            [[ $(read_ap_observation apSysRegs.amxStateT) == 0x0 ]]
            [[ $(read_ap_observation apSysRegs.amxCfg) == 0x0 ]]
            [[ $(read_ap_observation apSysRegs.faultInstruction) == 0xb9400109 ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 9 ]]
            [[ $(read_ap_observation apSysRegs.gexitCount) == 9 ]]
            [[ $(read_ap_observation apSysRegs.txmSVCCount) == 22 ]]
            ;;
        ap-xnu-topology)
            [[ $(read_ap_observation stop) == systemWrite ]]
            [[ $(read_ap_observation systemRegister) == S3_4_C15_C10_4 ]]
            [[ $(read_ap_observation pc) == 0xfffffff02aea5e84 ]]
            [[ $(read_ap_observation vectorBase) == 0xfffffff02acdc000 ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 9 ]]
            [[ $(read_ap_observation apSysRegs.gexitCount) == 9 ]]
            ;;
        ap-xnu-vm)
            [[ $(read_ap_observation stop) == systemWrite ]]
            [[ $(read_ap_observation systemRegister) == S3_3_C14_C2_1 ]]
            [[ $(read_ap_observation pc) == 0xfffffff02b566ea8 ]]
            [[ $(read_ap_observation apSysRegs.accCfg) == 0xc ]]
            [[ $(read_ap_observation apSysRegs.pmcr0) == 0x3403 ]]
            [[ $(read_ap_observation apSysRegs.pmuWrites) == 21 ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 164 ]]
            [[ $(read_ap_observation apSysRegs.gexitCount) == 164 ]]
            [[ $(print -r -- "$result" | jq '.apMMIO | length') == 14 ]]
            ;;
        ap-xnu-serial)
            [[ $(read_ap_observation stop) == guestVector ]]
            [[ $(read_ap_observation guestFaultPC) == 0xfffffff02ad2042c ]]
            [[ $(read_ap_observation apSysRegs.cntpCtl) == 0x2 ]]
            [[ $(read_ap_observation apSysRegs.cntpWrites) == 1 ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 165 ]]
            [[ $(read_ap_observation apSysRegs.gexitCount) == 165 ]]
            [[ $(read_ap_observation apSysRegs.panicMessage) == *"Expected %u seed bytes from bootloader"* ]]
            [[ $(print -r -- "$result" | jq '[.apMMIO[] | select(.bank == "uart0")] | length') == 8 ]]
            ;;
        ap-xnu-bootstrap)
            [[ $(read_ap_observation stop) == guestVector ]]
            [[ $(read_ap_observation guestFaultPC) == 0xfffffff02ad2042c ]]
            [[ $(read_ap_observation vectorBase) == 0xfffffff02acdc000 ]]
            [[ $(read_ap_observation apSysRegs.ctrrReads) == 2 ]]
            [[ $(read_ap_observation apSysRegs.txmSVCCount) == 44 ]]
            (( $(read_ap_observation apSysRegs.genterCount) >= 2000 ))
            (( $(read_ap_observation apSysRegs.genterCount) == $(read_ap_observation apSysRegs.gexitCount) ))
            [[ $(read_ap_observation apSysRegs.panicMessage) == *"NVRAM size is 0 bytes"* ]]
            [[ $(read_ap_observation apSysRegs.uartText) == *"iBoot version: "* ]]
            ;;
        ap-xnu-iokit)
            [[ $(read_ap_observation vectorBase) == 0xfffffff02acdc000 ]]
            [[ $(read_ap_observation apSysRegs.guarded) == false ]]
            [[ $(read_ap_observation apSysRegs.amxidrReads) == 1 ]]
            [[ $(read_ap_observation apSysRegs.ctrrReads) == 2 ]]
            [[ $(read_ap_observation apSysRegs.pmuWrites) == 21 ]]
            [[ $(read_ap_observation apSysRegs.cntpCtl) == 0x2 ]]
            [[ $(read_ap_observation apSysRegs.txmSVCCount) == 72 ]]
            (( $(read_ap_observation apSysRegs.genterCount) >= 6000 ))
            (( $(read_ap_observation apSysRegs.genterCount) == $(read_ap_observation apSysRegs.gexitCount) ))
            [[ $(read_ap_observation apSysRegs.uartText) == *"Darwin Image4 Extension Version 7.0.0"* ]]
            [[ $(read_ap_observation apSysRegs.uartText) == *"AMFI: queried model name from device tree: iPhone14,4"* ]]
            if [[ $(read_ap_observation stop) == memoryRead ]]; then
                [[ $(read_ap_observation accessIPA) == 0x23c100000 ]]
            else
                [[ $(read_ap_observation stop) == guestVector ]]
                [[ $(read_ap_observation guestFaultPC) == 0xfffffff02ad2042c ]]
                [[ $(read_ap_observation apSysRegs.panicMessage) == *"aic-iack-offset"* || $(read_ap_observation apSysRegs.panicMessage) == *"does not match absolute time"* ]]
            fi
            ;;
        ap-xnu-platform-dt)
            [[ $(read_ap_observation stop) == guestVector ]]
            [[ $(read_ap_observation apSysRegs.cntpCtl) == 0x2 ]]
            [[ $(read_ap_observation apSysRegs.cntpWrites) == 1 ]]
            [[ $(read_ap_observation apSysRegs.genterCount) == 165 ]]
            [[ $(read_ap_observation apSysRegs.gexitCount) == 165 ]]
            [[ $(read_ap_observation apSysRegs.panicMessage) == *"Expected %u seed bytes from bootloader"* ]]
            [[ $(print -r -- "$result" | jq '[.apMMIO[] | select(.bank == "uart0")] | length') == 8 ]]
            ;;
        ap-xnu-platform)
            [[ $(read_ap_observation stop) == memoryRead || $(read_ap_observation stop) == memoryWrite ]]
            [[ $(read_ap_observation accessIPA) != 0x23c100000 ]]
            [[ $(read_ap_observation apSysRegs.guarded) == false ]]
            [[ $(read_ap_observation apSysRegs.amxidrReads) == 1 ]]
            [[ $(read_ap_observation apSysRegs.ctrrReads) == 2 ]]
            [[ $(read_ap_observation apSysRegs.pmuWrites) == 21 ]]
            [[ $(read_ap_observation apSysRegs.cntpCtl) == 0x2 ]]
            [[ $(read_ap_observation apSysRegs.txmSVCCount) == 72 ]]
            (( $(read_ap_observation apSysRegs.genterCount) >= 7000 ))
            (( $(read_ap_observation apSysRegs.genterCount) == $(read_ap_observation apSysRegs.gexitCount) ))
            [[ $(print -r -- "$result" | jq -r '.apSysRegs.panicMessage // ""') == "" ]]
            [[ $(read_ap_observation apSysRegs.uartText) == *"Darwin Image4 Extension Version 7.0.0"* ]]
            [[ $(read_ap_observation apSysRegs.uartText) == *"AMFI: queried model name from device tree: iPhone14,4"* ]]
            ;;
    esac
    print "$probe reproduced $(read_ap_observation stop) exit"
done

pmap=$("$lab" ap-platform-map "$inputs")
[[ $(print -r -- "$pmap" | jq -r '.aicIackOffset') == 0x8000 ]]
[[ $(print -r -- "$pmap" | jq -r '.timebaseFrequencyHz') == 24000000 ]]
[[ $(print -r -- "$pmap" | jq -r '.shadowArenaBytes') == 67108864 ]]
[[ $(print -r -- "$pmap" | jq -r '.perCPUShadowSliceBytes') == 8388608 ]]
[[ $(print -r -- "$pmap" | jq -r '.cpuCount') == 6 ]]
[[ $(print -r -- "$pmap" | jq -r '.sptmReadVBARVA') == 0xfffffff0* ]]
[[ $(print -r -- "$pmap" | jq -r '.sptmWriteVBARVA') == 0xfffffff0* ]]
[[ $(print -r -- "$pmap" | jq -r '.sptmSecondaryEntryPA') == 0x80* ]]
print "ap-platform-map reproduced dynamic SPTM VBAR/secondary anchors"

smap=$("$lab" ap-storage-map "$inputs")
[[ $(print -r -- "$smap" | jq -r '.ansAsc0Base') == 0x277400000 ]]
[[ $(print -r -- "$smap" | jq -r '.ansNvmeBase') == 0x27bcc0000 ]]
[[ $(print -r -- "$smap" | jq -r '.ansNvmeQueueEntries') == 64 ]]
[[ $(print -r -- "$smap" | jq -r '.ansNvmeIRQ') == 624 ]]
[[ $(print -r -- "$smap" | jq -r '.sartAnsBase') == 0x27bc50000 ]]
[[ $(print -r -- "$smap" | jq -r '.sartVersion') == 3 ]]
[[ $(print -r -- "$smap" | jq -r '.sartPowerRegOffset') == 0x13e8 ]]
[[ $(print -r -- "$smap" | jq -r '.aesIRQ') == 659 ]]
[[ $(print -r -- "$smap" | jq -r '.aesDpaSeededStatus') == 0x3f80 ]]
[[ $(print -r -- "$smap" | jq -r '.sptmAppleBarrierWord') == 0x201462 ]]
[[ $(print -r -- "$smap" | jq -r '.sptmAppleBarrierVA') == 0xfffffff0* ]]
[[ $(print -r -- "$smap" | jq -r '.nvramNamespaceID') == 255 ]]
print "ap-storage-map reproduced H27 SPMI/ANS2/SART3/NVMe/AES/SPTM anchors"

umap=$("$lab" ap-userspace-map "$inputs")
[[ $(print -r -- "$umap" | jq -r '.ctrrALowerPA') == 0x80* ]]
[[ $(print -r -- "$umap" | jq -r '.ctrrAUpperPA') == 0x80* ]]
(( $(print -r -- "$umap" | jq -r '.ctrrASpanBytes') > 0 ))
[[ $(print -r -- "$umap" | jq -r '.trustCacheBasePA') == 0x80* ]]
[[ $(print -r -- "$umap" | jq -r '.sptmWriteSctlrVA') == 0xfffffff0* ]]
[[ $(print -r -- "$umap" | jq -r '.sptmWriteTtbr0VA') == 0xfffffff0* ]]
[[ $(print -r -- "$umap" | jq -r '.userT0SZ') == 21 ]]
[[ $(print -r -- "$umap" | jq -r '.userT0L1Entries') == 128 ]]
[[ $(print -r -- "$umap" | jq -r '.userT0MinAlignmentBytes') == 1024 ]]
[[ $(print -r -- "$umap" | jq -r '.el0SprrPermMask') == 0x2010002030100000 ]]
[[ $(print -r -- "$umap" | jq -r '.el0VectorOffset') == 0x400 ]]
[[ $(print -r -- "$umap" | jq -r '.pacBKeysBankedOnGXF') == true ]]
[[ $(print -r -- "$umap" | jq -r '.requiredCpuSubtype') == arm64e ]]
[[ $(print -r -- "$umap" | jq -r '.requiredDylinkerPath') == /usr/lib/dyld ]]
[[ $(print -r -- "$umap" | jq -r '.codeDirectoryVersion') == 0x20400 ]]
[[ $(print -r -- "$umap" | jq -r '.codeDirectoryPageShift') == 14 ]]
[[ $(print -r -- "$umap" | jq -r '.ramdiskBootArg') == rd=md0 ]]
[[ $(print -r -- "$umap" | jq -r '.trustCacheVersion') == 2 ]]
print "ap-userspace-map reproduced H28 EL0 userspace/TTBR0/CTRR-A/TrustCache anchors"

dmap=$("$lab" ap-display-map "$inputs")
[[ $(print -r -- "$dmap" | jq -r '.smcAsc0Base') == 0x23e400000 ]]
[[ $(print -r -- "$dmap" | jq -r '.smcSramBase') == 0x23fe00000 ]]
[[ $(print -r -- "$dmap" | jq -r '.sepAsc0Base') == 0x25e400000 ]]
[[ $(print -r -- "$dmap" | jq -r '.sepBootResumedOpcode') == 0x6c ]]
[[ $(print -r -- "$dmap" | jq -r '.sepOsActiveOpcode') == 0xd ]]
[[ $(print -r -- "$dmap" | jq -r '.sepAliveState') == 8 ]]
[[ $(print -r -- "$dmap" | jq -r '.pmgrPtdBase') == 0x23b3c0000 ]]
[[ $(print -r -- "$dmap" | jq -r '.spi3Base') == 0x23510c000 ]]
[[ $(print -r -- "$dmap" | jq -r '.spi3IRQ') == 651 ]]
[[ $(print -r -- "$dmap" | jq -r '.dcpAsc0Base') == 0x231c00000 ]]
[[ $(print -r -- "$dmap" | jq -r '.disp0W0Base') == 0x230000000 ]]
[[ $(print -r -- "$dmap" | jq -r '.disp0W1Base') == 0x230800000 ]]
[[ $(print -r -- "$dmap" | jq -r '.dartDcpStream') == 5 ]]
[[ $(print -r -- "$dmap" | jq -r '.dartDcpVmBase') == 0x802000000 ]]
[[ $(print -r -- "$dmap" | jq -r '.dartDisp0ScanoutStream') == 0 ]]
[[ $(print -r -- "$dmap" | jq -r '.dartDisp0PiodmaStream') == 4 ]]
[[ $(print -r -- "$dmap" | jq -r '.uptsqModeReqOffset') == 0x4584c ]]
[[ $(print -r -- "$dmap" | jq -r '.uptsqCommitOffset') == 0x44828 ]]
[[ $(print -r -- "$dmap" | jq -r '.dispSwapDoneBit') == 10 ]]
[[ $(print -r -- "$dmap" | jq -r '.panelWidth') == 1125 ]]
[[ $(print -r -- "$dmap" | jq -r '.panelHeight') == 2436 ]]
[[ $(print -r -- "$dmap" | jq -r '.panelStrideBytes') == 4544 ]]
[[ $(print -r -- "$dmap" | jq -r '.ioSurfaceCacheModeRT') == 0x700 ]]
[[ $(print -r -- "$dmap" | jq -r '.dcpLinkVersion') == 0xd30100 ]]
[[ $(print -r -- "$dmap" | jq -r '.dcpRpcSwapSubmitTag') == A407 ]]
[[ $(print -r -- "$dmap" | jq -r '.dcpRpcSwapCompleteTag') == D589 ]]
print "ap-display-map reproduced H29 SMC/SEP/DCP/APIODMA/UPTSQ/IOMFB anchors"

gmap=$("$lab" ap-gfx-map "$inputs")
[[ $(print -r -- "$gmap" | jq -r '.gfxAsc0Base') == 0x206400000 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxCoreBase') == 0x204000000 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxFenderBase') == 0x204d00000 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxFenderGpuIdValue') == 0x5001000 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxFenderCoreMaskAP') == 0xf ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxFenderCoreMaskFW') == 0x0 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxFenderDmSlotsOffset') == 0x4018 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxFenderDmSlotsValue') == 0x3220000 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxFenderMgpuCfgValue') == 0x1111 ]]
[[ $(print -r -- "$gmap" | jq -r '.gfxFirmwareMember') == b000 ]]
[[ $(print -r -- "$gmap" | jq -r '.uatCarveoutBytes') == 4194304 ]]
[[ $(print -r -- "$gmap" | jq -r '.uatGx2sOffset') == 0x40000 ]]
[[ $(print -r -- "$gmap" | jq -r '.uatGptbOffset') == 0x44000 ]]
[[ $(print -r -- "$gmap" | jq -r '.uatPplbOffset') == 0x48000 ]]
[[ $(print -r -- "$gmap" | jq -r '.uatFirmwareOffset') == 0x100000 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxCdmContextOffset') == 0x10200 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxCdmContextShift') == 8 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxUscExecBaseCdmOffset') == 0x10070 ]]
[[ $(print -r -- "$gmap" | jq -r '.sgxCdmKickOffset') == 0x1a458 ]]
[[ $(print -r -- "$gmap" | jq -r '.gpuPerfStateCount') == 7 ]]
[[ $(print -r -- "$gmap" | jq -r '.gpuNumPerfStates') == 6 ]]
[[ $(print -r -- "$gmap" | jq -r '.uscExecHeapBase') == 0x1100000000 ]]
[[ $(print -r -- "$gmap" | jq -r '.ioGpuSegmentGroupBytes') == 64 ]]
[[ $(print -r -- "$gmap" | jq -r '.ioGpuSegmentGroupMaxResources') == 6 ]]
[[ $(print -r -- "$gmap" | jq -r '.renderWidth') == 1125 ]]
[[ $(print -r -- "$gmap" | jq -r '.renderHeight') == 2436 ]]
[[ $(print -r -- "$gmap" | jq -r '.renderStrideBytes') == 4544 ]]
[[ $(print -r -- "$gmap" | jq -r '.renderLaunches') == 13 ]]
[[ $(print -r -- "$gmap" | jq -r '.renderThreads') == 691832 ]]
[[ $(print -r -- "$gmap" | jq -r '.renderBytesWritten') == 11069216 ]]
print "ap-gfx-map reproduced H30 AGX G14P/SGX_FENDER/UAT/CDM/USC anchors"

g3dmap=$("$lab" ap-gfx3d-map "$inputs")
[[ $(print -r -- "$g3dmap" | jq -r '.gfxFirmwareMember') == b000 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.changedTextPages') == 0 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxCoreBase') == 0x204000000 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxUscBaseTaOffset') == 0x10060 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxUscBase3dOffset') == 0x10068 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxTaContextOffset') == 0x10208 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgx3dContextOffset') == 0x10210 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxVdmStreamBaseOffset') == 0x16880 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxVdmKickOffset') == 0x16850 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxIspControlOffset') == 0x10038 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxIspKickOffset') == 0x10040 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxAttach0StartOffset') == 0x17040 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.sgxGpuIrqStatusOffset') == 0x10a10 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmTagPppState') == 0 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmTagBarrierOrRet') == 1 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmTagVdmState') == 2 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmTagDraw') == 3 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmTagStreamLink') == 4 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmTagTerminate') == 6 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmSubroutineCallBit') == 28 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.vdmPrimRestartIndex16') == 0xffff ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpM3IrqNumber') == 0x10015 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpM3IrqStatusOffset') == 0x1804c ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpM3RxStatusOffset') == 0x1805c ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpM3RxPopOffset') == 0x18060 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpVmbxHeaderOffset') == 0x12770 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpVmbxTimestampOffset') == 0x12b78 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpVmbxTagOffset') == 0x12c78 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpVmbxTagMask') == 0xf ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpUptsqTimebaseLoOffset') == 0x44024 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpUptsqTimebaseHiOffset') == 0x44028 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpUptsqTimebaseShift') == 6 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.renderWidth') == 1125 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.renderHeight') == 2436 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.renderStrideBytes') == 4544 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.frameCount') == 2 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.drawsPerFrame') == 4 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.totalDraws') == 8 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.trianglesPerFrame') == 9 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.totalTriangles') == 18 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.totalBytesWritten') == 22138368 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.dcpSwapCount') == 2 ]]
[[ $(print -r -- "$g3dmap" | jq -r '.mortonTextureDim') == 64 ]]
print "ap-gfx3d-map reproduced H31 AGX G14P 3D VDM/ISP + Host Metal + DCP APT M3 VMBX TSQ anchors"

if [[ -f "$inputs/Disk.img" ]]; then
    "$lab" ap-rootfs-map "$inputs" | jq -e '
        .cpuCount == 6 and .ans.queueEntries == 64 and .ans.sartVersion == 3 and
        .diskBytes == 34359783424 and .partition.sectorBytes == 4096 and
        .partition.firstLBA == 6 and .partition.lastLBA == 8388613 and .apfsBlockBytes == 4096 and
        .rootDeviceArgument == "rd=disk0s1" and
        (.volumes | map(.role)) == [1, 64, 256, 320, 16, 8, 192, 128] and
        .volumes[0].sealed and .volumes[0].unencrypted and
        .rootHash.bytes == 208 and .snapshotMatchesRootHash and .systemTreeMatchesRootHash and
        .allVolumes.bytes == 94128 and .allVolumes.entryCount == 3921 and
        .cryptex.bytes == 3960 and .cryptex.entryCount == 164 and .missingCryptexEntries == 0 and
        .allVolumesMatchFirmwareEntries and .cryptexMatchesFirmwareEntries
    ' >/dev/null
    print "ap-rootfs-map verified H32 GPT, APFS System root, snapshot name and trust cache inputs"
else
    print "SKIP ap-rootfs-map (Disk.img absent)"
fi
