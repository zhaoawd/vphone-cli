#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
dcp_observation() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }

# Retain the failing assertion and the last available stop. Some checks
# narrow result to an AFK subobject, so individual fields may be absent.
report_dcp_failure() {
    local key value
    (( ZSH_SUBSHELL == 0 )) || return 0
    print -u2 "DCP assertion failed at $1"
    [[ -n ${result-} ]] || return 0
    for key in stop pc afk.phase afk.sequence dsi.mode displayTiming.limitMilliseconds displayTiming.elapsedNanoseconds \
            displayTiming.threadNanoseconds displayTiming.vcpuNanoseconds displayTiming.runs; do
        value=$(dcp_observation "$key" 2>/dev/null) || continue
        print -u2 "$key=$value"
    done
}
trap 'report_dcp_failure "$0:$LINENO"' ZERR

for probe in dcp-entry dcp-setup dcp-linked; do
    result=$("$lab" "$probe" "$inputs")
    [[ $(dcp_observation member) == dcp && $(dcp_observation stop) == memoryWrite ]]
    [[ $(dcp_observation changedTextPages) == 0 ]]
    if [[ $probe == dcp-entry ]]; then
        [[ $(dcp_observation mmu) == false && $(dcp_observation pcOffset) == 2260 ]]
        [[ $(dcp_observation accessIPA) == 0x800302798 && $(dcp_observation changedDataPages) == 0 ]]
    else
        [[ $(dcp_observation dataStores.0.offset) == 3155864 && $(dcp_observation dataStores.0.width) == 8 ]]
        [[ $(dcp_observation mmu) == true && $(dcp_observation pcOffset) == 120744 ]]
        [[ $(dcp_observation changedDataPages) == 4 && $(dcp_observation vectorBase) == 0x1000 ]]
        if [[ $probe == dcp-linked ]]; then
            [[ $(dcp_observation accessIPA) == 0x3027c0 && $(dcp_observation guestSyndrome) == 0x2000000 ]]
            [[ $(dcp_observation guestFaultPC) == 0x5c8 && $(dcp_observation translationTable) == 0x3f5f80 ]]
        else
            [[ $(dcp_observation accessIPA) == 0x8003027c0 && $(dcp_observation guestSyndrome) == 0x86000004 ]]
            [[ $(dcp_observation guestFaultPC) == 0x8000005c8 && $(dcp_observation translationTable) == 0x8003f5f80 ]]
        fi
    fi
    print "$probe reproduced DCP entry observation"
done

for probe in dcp-mapped dcp-relocated; do
    result=$("$lab" "$probe" "$inputs")
    [[ $(dcp_observation stop) == systemRead && $(dcp_observation systemRegister) == S3_0_C15_C3_1 ]]
    [[ $(dcp_observation dataStores.131.offset) == 3160400 && $(dcp_observation dataStores.131.width) == 8 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation changedDataPages) == 18 ]]
    [[ $(dcp_observation vectorBase) == 0x1800 && $(dcp_observation pcOffset) == 118356 ]]
    if [[ $probe == dcp-mapped ]]; then
        [[ $(dcp_observation resetIPA) == 0x0 && $(dcp_observation guestSyndrome) == 0x2000000 ]]
    else
        [[ $(dcp_observation resetIPA) == 0x800000000 && $(dcp_observation guestSyndrome) == 0x86000004 ]]
    fi
    print "$probe reproduced DCP mapped store and EHID3 observation"
done

result=$("$lab" dcp-icestorm "$inputs")
[[ $(dcp_observation tuningProfile) == m1-icestorm && $(dcp_observation pcOffset) == 21292 ]]
[[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x302bc0 ]]
[[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation syndrome) == 0x9200004f ]]
for direction in handledReads handledWrites; do
    [[ $(dcp_observation "$direction.0") == S3_0_C15_C3_1 && $(dcp_observation "$direction.4") == S3_0_C15_C1_2 ]]
done
print "dcp-icestorm reproduced the indexed data store"

result=$("$lab" dcp-aligned "$inputs")
[[ $(dcp_observation tuningProfile) == m1-icestorm && $(dcp_observation pcOffset) == 142252 ]]
[[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x231c00040 ]]
[[ $(dcp_observation resetIPA) == 0x800002000 && $(dcp_observation translationTable) == 0x8003f7f80 ]]
[[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation changedDataPages) == 27 ]]
[[ $(dcp_observation mmu) == true && $(dcp_observation syndrome) == 0x938a0006 ]]
print "dcp-aligned reproduced the DCP +0x40 read"

result=$("$lab" dcp-control "$inputs")
[[ $(dcp_observation systemRegister) == S3_3_C14_C2_1 && $(dcp_observation pcOffset) == 114796 ]]
[[ $(dcp_observation io.0.offset) == 64 && $(dcp_observation io.0.write) == false ]]
[[ $(dcp_observation io.5.value) == 656385 && $(dcp_observation io.9.value) == 1610612737 ]]
for ((i = 0; i < 6; i++)); do
    setIndex=$((10 + i * 2))
    clearIndex=$((setIndex + 1))
    (( $(dcp_observation "io.$setIndex.offset") == 0xa00 + 4 * i ))
    (( $(dcp_observation "io.$clearIndex.offset") == 0xa80 + 4 * i ))
    [[ $(dcp_observation "io.$setIndex.value") == 4294967295 && $(dcp_observation "io.$clearIndex.value") == 0 ]]
done
[[ $(dcp_observation io.25.offset) == 4120 && $(dcp_observation io.25.value) == 2 ]]
print "dcp-control reproduced the ASC control and mask writes"

result=$("$lab" dcp-timer "$inputs")
[[ $(dcp_observation physicalTimerControl) == 0 && $(dcp_observation pcOffset) == 130908 ]]
[[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x231c01018 ]]
print "dcp-timer reproduced the physical timer write and IPI read"

result=$("$lab" dcp-ipi "$inputs")
[[ $(dcp_observation io.26.offset) == 4120 && $(dcp_observation io.26.write) == false && $(dcp_observation io.26.value) == 0 ]]
[[ $(dcp_observation io.27.offset) == 4120 && $(dcp_observation io.27.write) == true && $(dcp_observation io.27.value) == 2 ]]
[[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation changedDataPages) == 27 ]]
[[ $(dcp_observation stop) == memoryWrite && $(dcp_observation pc) == 0x20fc8 && $(dcp_observation accessIPA) == 0x231c04100 ]]
print "dcp-ipi reproduced the IPI status read and mailbox-area write"

[[ $(dcp_observation pendingIO.offset) == 16640 && $(dcp_observation pendingIO.store) == 17 && $(dcp_observation pendingIO.width) == 4 ]]
result=$("$lab" dcp-mailbox "$inputs")
[[ $(dcp_observation systemRegister) == S3_7_C15_C4_0 && $(dcp_observation pc) == 0x1e788 ]]
[[ $(dcp_observation io.28.offset) == 16640 && $(dcp_observation io.28.value) == 17 ]]
[[ $(dcp_observation io.33.offset) == 16640 && $(dcp_observation io.33.value) == 4352 ]]
mask=4294967295
bit=5
for i in 29 31 34 36; do
    [[ $(dcp_observation "io.$i.offset") == 2708 && $(dcp_observation "io.$i.value") == $mask ]]
    clear=$(dcp_observation "io.$((i + 1)).value")
    (( clear == 1 << bit ))
    (( bit += 1 ))
    (( mask &= ~clear ))
done
print "dcp-mailbox reproduced ASC control writes and interrupt mask reads"

for initial in 0 1; do
    result=$("$lab" "dcp-aon$initial" "$inputs")
    [[ $(dcp_observation initialAON) == $initial && $(dcp_observation finalAON) == $initial ]]
    [[ $(dcp_observation preLLCFlush) == 256 && $(dcp_observation changedTextPages) == 0 ]]
    [[ $(dcp_observation handledReads.5) == S3_7_C15_C4_0 && $(dcp_observation handledReads.6) == S3_5_C15_C7_0 ]]
    [[ $(dcp_observation pc) == 0x1e760 && $(dcp_observation accessIPA) == 0x231920008 ]]
    [[ $(dcp_observation stop) == memoryRead && $(dcp_observation syndrome) == 0x92000006 ]]
done
print "dcp-aon reproduced the disp0 indexed load with both counter control values"

result=$("$lab" dcp-display "$inputs")
[[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation finalAON) == 1 ]]
[[ $(dcp_observation displayIO.0.offset) == 1179656 && $(dcp_observation displayIO.0.value) == 0 ]]
[[ $(dcp_observation displayIO.1.offset) == 333880 && $(dcp_observation displayIO.1.value) == 844447076722568 ]]
[[ $(dcp_observation stop) == counterLimit && $(dcp_observation counterReads) == 4096 ]]
[[ $(dcp_observation counterReturnPC) == 0x33dc4 && $(dcp_observation pc) == 0x1c1dc ]]
[[ $(dcp_observation counterLoop.loadPC) == 212380 && $(dcp_observation counterLoop.storePC) == 212476 ]]
[[ $(dcp_observation counterLoop.mapping.address) == 5457032 && $(dcp_observation counterLoop.mapping.ipa) == 34365203592 ]]
[[ $(dcp_observation counterLoop.mapping.attribute) == 255 ]]
print "dcp-display reproduced the physical counter loop after both disp0 reads"

result=$("$lab" dcp-exclusive "$inputs")
[[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation stop) == memoryWrite ]]
[[ $(dcp_observation exclusive.loads) == 1 && $(dcp_observation exclusive.steps) == 62 ]]
[[ $(dcp_observation exclusive.stores) == 1 && $(dcp_observation exclusive.conflicts) == 0 ]]
[[ $(dcp_observation counterReads) == 72 && $(dcp_observation pc) == 0x209d4 ]]
[[ $(dcp_observation accessIPA) == 0x231c04110 && $(dcp_observation pendingIO.offset) == 16656 ]]
[[ $(dcp_observation pendingIO.width) == 4 && $(dcp_observation pendingIO.store) == 1 ]]
print "dcp-exclusive completed the observed exclusive pair and reached the ASC FIFO enable"

result=$("$lab" dcp-fifo "$inputs")
[[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation stop) == memoryRead ]]
[[ $(dcp_observation fifoIO.0.offset) == 16656 && $(dcp_observation fifoIO.0.value) == 1 ]]
[[ $(dcp_observation fifoIO.3.offset) == 18464 && $(dcp_observation fifoIO.3.width) == 8 ]]
[[ $(dcp_observation fifoIO.4.offset) == 18472 && $(dcp_observation fifoIO.4.value) == 0 ]]
hello=$(dcp_observation toAP.0.data)
[[ $(dcp_observation firstSend.pc) == 0x20798 && $(dcp_observation firstSend.syndrome) == 0x92000046 ]]
[[ $(dcp_observation firstSend.guestSyndrome) == 0x56000000 ]]
[[ $(dcp_observation fifoIO.3.value) == $hello && $(dcp_observation toAP.0.endpoint) == 0 ]]
(( hello == 0x00100000000c000c ))
[[ $(dcp_observation exclusive.stores) == 5 && $(dcp_observation counterReads) == 90 ]]
[[ $(dcp_observation guestSyndrome) == 0x96000007 && $(dcp_observation guestFaultPC) == 0x24c010 ]]
[[ $(dcp_observation pc) == 0x1e5c8 && $(dcp_observation accessIPA) == 0x231940008 ]]
print "dcp-fifo received HELLO 12..12 from the D16AP DCP image on endpoint zero"

for probe in dcp-reply dcp-wake; do
    result=$("$lab" "$probe" "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation pendingForIOP) == 1 ]]
    [[ $(dcp_observation receivedByAP.0.data) == $hello && $(dcp_observation receivedByAP.0.endpoint) == 0 ]]
    if [[ $probe == dcp-wake ]]; then
        power=$(dcp_observation sentByAP.0.data)
        (( power == 0x0060000000000220 ))
        [[ $(dcp_observation fifoIO.3.offset) == 18448 && $(dcp_observation fifoIO.3.value) == $power ]]
        [[ $(dcp_observation fifoIO.4.offset) == 18456 && $(dcp_observation fifoIO.4.value) == 0 ]]
        answer=$(dcp_observation sentByAP.1.data)
    else
        answer=$(dcp_observation sentByAP.0.data)
    fi
    (( answer == 0x00200000000c000c ))
    [[ $(dcp_observation guestSyndrome) == 0x96000007 && $(dcp_observation guestFaultPC) == 0x24c010 ]]
    print "$probe left HELLO_REPLY pending without injecting a mailbox IRQ"
done

for probe in dcp-irq dcp-event; do
    result=$("$lab" "$probe" "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation pendingForIOP) == 1 ]]
    [[ $(dcp_observation mailboxIRQ.0) == false && $(dcp_observation mailboxIRQ.1) == true ]]
    [[ $(dcp_observation guestFaultPC) == 0x2083c && $(dcp_observation fifoMask) == 4353 ]]
    if [[ $probe == dcp-irq ]]; then
        [[ $(dcp_observation systemRegister) == S2_0_C0_C2_2 && $(dcp_observation pc) == 0x1c260 ]]
    else
        [[ $(dcp_observation pc) == 0x1fff4 && $(dcp_observation pendingIO.offset) == 2072 ]]
        [[ $(dcp_observation pendingIO.width) == 4 && $(dcp_observation stop) == memoryRead ]]
    fi
    print "$probe reproduced the DCP receive interrupt path"
done

for line in 165 166; do
    for trigger in event edge; do
        probe=dcp-$trigger$line
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation pendingForIOP) == 1 ]]
        [[ $(dcp_observation io.51.offset) == 2072 && $(dcp_observation io.51.write) == false ]]
        (( $(dcp_observation io.51.value) == 0x10000 + line ))
        [[ $(dcp_observation io.52.offset) == 2708 ]]
        (( $(dcp_observation io.52.value) == (1 << (line - 160)) ))
        if [[ $trigger == event ]]; then
            [[ $(dcp_observation stop) == inboxLimit && $(dcp_observation pendingIO.offset) == 2072 ]]
            [[ $(dcp_observation io.82.offset) == 2708 ]]
        else
            [[ $(dcp_observation guestSyndrome) == 0x96000007 && $(dcp_observation guestFaultPC) == 0x24c010 ]]
            [[ $(dcp_observation receivedByAP.0.data) == $hello && $(dcp_observation mailboxIRQ.4) == false ]]
            [[ $(dcp_observation io.53.offset) == 2072 && $(dcp_observation io.54.offset) == 2708 ]]
        fi
        print "$probe recorded the receive handler and subsequent mask clear"
    done
done

result=$("$lab" dcp-abort "$inputs")
[[ $(dcp_observation stop) == guestDataAbort && $(dcp_observation pc) == 0x1800 ]]
[[ $(dcp_observation guestFaultPC) == 0x24c010 && $(dcp_observation guestFaultAddress) == 0x0 ]]
[[ $(dcp_observation dataAbort.priorCalls) == 3 && $(dcp_observation dataAbort.returnPC) == 923652 ]]
[[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation toAP.0.data) == $hello ]]
result=$("$lab" dcp-callers "$inputs")
[[ $(dcp_observation abortPC) == 0x24c010 && $(dcp_observation observedReturn) == 923652 ]]
[[ $(dcp_observation entries.0.pc) == 923632 && $(dcp_observation entries.0.zeroArgument) == true ]]
[[ $(dcp_observation entries.0.lastReturn) == 902684 && $(dcp_observation entries.1.lastReturn) == 851524 ]]
[[ $(dcp_observation entries.2.lastReturn) == 867956 ]]
print "dcp-abort reproduced the DCPExpert startup fault and caller observations"

if [[ -f "$inputs/Firmware/all_flash/iBoot.d16.RELEASE.im4p" ]]; then
    result=$("$lab" dcp-panel "$inputs")
    [[ $(dcp_observation panel.tag) == dspT && $(dcp_observation panel.value) == DispTarget52 ]]
    [[ $(dcp_observation pc) == 0x1e5c8 && $(dcp_observation accessIPA) == 0x231940008 ]]
    [[ $(dcp_observation guestSyndrome) == 0x56000000 && $(dcp_observation guestFaultPC) == 0x26434 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation toAP.0.data) == $hello ]]
    [[ $result == *DCPExpertT8110start* ]]
    if dcp_observation dataAbort.returnPC >/dev/null 2>&1; then
        print -u2 "Unexpected DCP data abort with board display target"
        exit 1
    fi
    print "dcp-panel reached the display status read without the earlier DCPExpert data abort"
    for probe in dcp-snapshot dcp-exchange; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == wait && $(dcp_observation pc) == 0x1be84 ]]
        [[ $(dcp_observation wait.link) == 0x2a6ac && $(dcp_observation changedTextPages) == 0 ]]
        [[ $(dcp_observation wait.irqMasked) == true && $(dcp_observation wait.fiqMasked) == true ]]
        [[ $(dcp_observation displayIO.2.offset) == 1310728 && $(dcp_observation displayIO.8.offset) == 335976 ]]
        [[ $(dcp_observation crash.message) == abt && $(dcp_observation crash.size) == 1504 ]]
        [[ $(dcp_observation crash.stacks.0.task) == 6 && $(dcp_observation crash.stacks.0.calls.7) == 2438088 ]]
        [[ $(dcp_observation crash.stacks.0.calls.8) == 896916 && $(dcp_observation crash.stacks.0.calls.22) == 117616 ]]
        if [[ $probe == dcp-snapshot ]]; then
            [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP.0.data) == $hello ]]
        else
            [[ $(dcp_observation pendingForIOP) == 1 && $(dcp_observation receivedByAP.0.data) == $hello ]]
        fi
        print "$probe reproduced the completed task-6 RTKit crash record and masked WFI"
    done
    result=$("$lab" dcp-allocation "$inputs")
    [[ $(dcp_observation allocation.visits) == 38 && $(dcp_observation allocation.requestBytes) == 256 ]]
    [[ $(dcp_observation allocation.lastReturn) == 896920 && $(dcp_observation crash.message) == abt ]]
    for probe in dcp-heap dcp-heap-peer; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == wait && $(dcp_observation wait.link) == 0x26464 ]]
        [[ $(dcp_observation wait.irqMasked) == true && $(dcp_observation wait.fiqMasked) == false ]]
        [[ $(dcp_observation heap.initial) == 0 && $(dcp_observation heap.size) == 16777216 ]]
        [[ $(dcp_observation heapPages) == 3 && $(dcp_observation changedTextPages) == 0 ]]
        [[ $result != *'"crash"'* && $result != *'"dataAbort"'* ]]
        if [[ $probe == dcp-heap ]]; then
            [[ $(dcp_observation allocation.visits) == 53 && $(dcp_observation allocation.requestBytes) == 1024 ]]
            [[ $(dcp_observation toAP.0.data) == $hello ]]
        else
            [[ $(dcp_observation pendingForIOP) == 1 && $(dcp_observation receivedByAP.0.data) == $hello ]]
        fi
        print "$probe used the additional heap and entered a different wait loop"
    done
    for line in 165 166; do
        for timing in heap delayed ack; do
            probe=dcp-$timing$line
            result=$("$lab" "$probe" "$inputs")
            [[ $(dcp_observation stop) == wait && $(dcp_observation wait.link) == 0x26464 ]]
            [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation heapPages) == 3 ]]
            [[ $(dcp_observation receivedByAP.0.data) == $hello && $(dcp_observation sentByAP.1.data) == $answer ]]
            [[ $(dcp_observation receivedByIOP.0.data) == $power && $(dcp_observation receivedByIOP.0.endpoint) == 0 ]]
            if dcp_observation receivedByIOP.1.data >/dev/null 2>&1 || dcp_observation readingByIOP.data >/dev/null 2>&1; then
                print -u2 "$probe read HELLO_REPLY, update the delivery observation"
                exit 1
            fi
            [[ $(dcp_observation pendingForIOP) == 1 && $(dcp_observation mailboxIRQ.4) == false ]]
            for index in 51 53; do
                [[ $(dcp_observation io.$index.offset) == 2072 && $(dcp_observation io.$index.write) == false ]]
                (( $(dcp_observation io.$index.value) == 0x10000 + line ))
            done
            if [[ $timing != heap ]]; then
                [[ $(dcp_observation replyAtWaitPC) == 0x1be84 ]]
                if [[ $timing == ack ]]; then
                    [[ $(dcp_observation helloReadBeforeWait) == true ]]
                else
                    [[ $(dcp_observation helloReadBeforeWait) == false ]]
                fi
            elif dcp_observation replyAtWaitPC >/dev/null 2>&1; then
                print -u2 "Unexpected delayed reply in $probe"
                exit 1
            fi
            print "$probe claimed two interrupts and left HELLO_REPLY queued"
        done
    done
    result=$("$lab" dcp-adjacent "$inputs")
    [[ $(dcp_observation io.51.value) == 262145 && $(dcp_observation io.52.offset) == 16640 ]]
    [[ $(dcp_observation io.52.value) == 1 && $(dcp_observation pendingForIOP) == 1 ]]
    result=$("$lab" dcp-inbox "$inputs")
    [[ $(dcp_observation io.51.value) == 262144 && $(dcp_observation io.52.offset) == 16648 ]]
    [[ $(dcp_observation io.52.value) == 16 && $(dcp_observation receivedByAP.0.data) == $hello ]]
    [[ $(dcp_observation receivedByIOP.0.data) == $power && $(dcp_observation receivedByIOP.1.data) == $answer ]]
    [[ $(dcp_observation receivedByIOP.1.endpoint) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation changedTextPages) == 0 ]]
    [[ $(dcp_observation toAP.0.endpoint) == 0 ]]
    bitmap=$(dcp_observation toAP.0.data)
    (( bitmap == 0x008000000000051f ))
    print "dcp-inbox consumed the power request and HELLO_REPLY and advertised EPMAP page 0"
    result=$("$lab" dcp-epmap "$inputs")
    [[ $(dcp_observation endpointMap.complete) == true && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation receivedByAP.1.data) == $bitmap ]]
    (( $(dcp_observation receivedByAP.2.data) == 0x0088000100822f3f ))
    (( $(dcp_observation receivedByIOP.2.data) == 0x0080000000000001 ))
    (( $(dcp_observation receivedByIOP.3.data) == 0x0088000100000000 ))
    [[ $(dcp_observation endpointMap.pages.0) == 1311 && $(dcp_observation endpointMap.pages.1) == 8531775 ]]
    [[ $(dcp_observation endpointMap.endpoints.7) == 32 && $(dcp_observation endpointMap.endpoints.19) == 55 ]]
    print "dcp-epmap advertised two pages and received both acknowledgements"
    for probe in dcp-services-edge dcp-services; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation endpointMap.complete) == true ]]
        [[ $(dcp_observation requestedSystemEndpoints.4) == 8 && $(dcp_observation toAP.0.endpoint) == 1 ]]
        (( $(dcp_observation toAP.0.data) == 0x00110008004fb000 ))
        if [[ $probe == dcp-services-edge ]]; then
            [[ $(dcp_observation pendingForIOP) == 4 ]]
        else
            [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP.1.endpoint) == 4 ]]
            (( $(dcp_observation toAP.1.data) == 0x0010400000000000 ))
            for i in 4 5 6 7 8; do
                [[ $(dcp_observation receivedByIOP.$i.data) == $(dcp_observation sentByAP.$i.data) ]]
                [[ $(dcp_observation receivedByIOP.$i.endpoint) == 0 ]]
            done
        fi
        print "$probe left $(dcp_observation pendingForIOP) of the five service requests pending"
    done
    result=$("$lab" dcp-buffers "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation receivedByAP.3.endpoint) == 1 && $(dcp_observation receivedByAP.4.endpoint) == 4 ]]
    (( $(dcp_observation receivedByAP.3.data) == 0x00110008004fb000 ))
    (( $(dcp_observation receivedByAP.4.data) == 0x0010400000000000 ))
    base=$(dcp_observation service.reportBase)
    (( base == $(dcp_observation heap.base) + $(dcp_observation heap.size) ))
    [[ $(dcp_observation service.reportSize) == 16384 && $(dcp_observation reportNonzeroBytes) -gt 0 ]]
    [[ $(dcp_observation receivedByIOP.9.endpoint) == 4 ]]
    (( $(dcp_observation receivedByIOP.9.data) == (0x0010400000000000 | base) ))
    [[ $(dcp_observation toAP.0.endpoint) == 4 && $(dcp_observation toAP.1.endpoint) == 4 ]]
    (( $(dcp_observation toAP.0.data) == 0x00c0000000000000 ))
    (( $(dcp_observation toAP.1.data) == 0x0080000000000000 ))
    print "dcp-buffers saw IOReport write into a separate page and send types 12 and 8"
    result=$("$lab" dcp-ioreport "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
    for i in {10..21}; do
        [[ $(dcp_observation receivedByIOP.$i.endpoint) == 4 ]]
        (( $(dcp_observation receivedByIOP.$i.data) == ((i == 10 ? 12 : 8) << 52) ))
        [[ $(dcp_observation receivedByIOP.$i.data) == $(dcp_observation receivedByAP.$((i - 5)).data) ]]
    done
    [[ $(dcp_observation toAP.0.endpoint) == 0 ]]
    (( $(dcp_observation toAP.0.data) == 0x0070000000000020 ))
    print "dcp-ioreport received the IOP power acknowledgement after 12 IOReport notifications"
    result=$("$lab" dcp-power "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation power) == waitingForAP && $(dcp_observation receivedByIOP.22.endpoint) == 0 ]]
    (( $(dcp_observation receivedByIOP.22.data) == 0x00b0000000000020 ))
    [[ $(dcp_observation toAP.0.endpoint) == 2 && $(dcp_observation toAP.1.endpoint) == 2 ]]
    (( $(dcp_observation toAP.0.data) == 0x008000008000003f ))
    (( $(dcp_observation toAP.1.data) == 0x0010300000000000 ))
    print "dcp-power received syslog setup while waiting for AP power acknowledgement"
    result=$("$lab" dcp-syslog "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation power) == online && $(dcp_observation receivedByAP.20.endpoint) == 0 ]]
    (( $(dcp_observation receivedByAP.20.data) == 0x00b0000000000020 ))
    [[ $(dcp_observation syslog.entryCount) == 63 && $(dcp_observation syslog.messageSize) == 128 ]]
    [[ $(dcp_observation logNonzeroBytes) -gt 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation receivedByIOP.23.endpoint) == 2 ]]
    (( $(dcp_observation receivedByIOP.23.data) == (0x0010300000000000 | $(dcp_observation service.syslogBase)) ))
    for i in 0 14; do
        [[ $(dcp_observation toAP.$i.endpoint) == 2 ]]
        (( $(dcp_observation toAP.$i.data) == (0x0050000000000000 | i) ))
    done
    print "dcp-syslog reached RTKit online and left log notifications 0 through 14 pending"
    result=$("$lab" dcp-logs "$inputs")
    [[ $(dcp_observation power) == online && $(dcp_observation changedTextPages) == 0 ]]
    [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    for i in 0 12 14; do
        [[ $(dcp_observation syslog.records.$i.index) == $i ]]
        [[ $(dcp_observation receivedByIOP.$((24 + i)).endpoint) == 2 ]]
        (( $(dcp_observation receivedByIOP.$((24 + i)).data) == (0x0050000000000000 | i) ))
    done
    [[ $(dcp_observation syslog.records.12.message) == "IOMFB: Early swap programming: 1" ]]
    [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x23e40c110 ]]
    (( $(dcp_observation fifoMask) == 0x11101 ))
    print "dcp-logs captured 15 records before DCP read the SMC window"
    for ep in 32 55; do
        result=$("$lab" "dcp-ep$ep" "$inputs")
        [[ $(dcp_observation power) == online && $(dcp_observation changedTextPages) == 0 ]]
        [[ $(dcp_observation receivedByIOP.24.endpoint) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        (( $(dcp_observation receivedByIOP.24.data) == ((5 << 52) | (ep << 32) | 2) ))
        if (( ep == 55 )); then
            [[ $(dcp_observation toAP.0.endpoint) == 55 ]]
            (( $(dcp_observation toAP.0.data) == 0xd30100 ))
        else
            [[ $(dcp_observation syslog.records.14.index) == 14 ]]
        fi
        print "dcp-ep$ep consumed STARTEP after both power acknowledgements"
    done
    result=$("$lab" dcp-shared "$inputs")
    [[ $(dcp_observation power) == online && $(dcp_observation changedTextPages) == 0 ]]
    base=$(dcp_observation service.iomfbBase)
    (( base == $(dcp_observation service.syslogBase) + 0x4000 ))
    [[ $(dcp_observation receivedByIOP.38.endpoint) == 55 && $(dcp_observation pendingForIOP) == 0 ]]
    (( $(dcp_observation receivedByIOP.38.data) == ((base << 16) | 0x40) ))
    [[ $(dcp_observation syslog.records.13.message) == "shared memory dva: $(printf '0x%x' "$base") "* ]]
    [[ $(dcp_observation toAP.0.endpoint) == 55 && $(dcp_observation logPaddingChanged) == false ]]
    (( ($(dcp_observation toAP.0.data) & 0xffff) == 0x101 ))
    print "dcp-shared logged the assigned DVA and returned a type 1 message on endpoint 55"
    result=$("$lab" dcp-start "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation receivedByIOP.41.endpoint) == 55 && $(dcp_observation receivedByAP.41.endpoint) == 55 ]]
    (( $(dcp_observation receivedByIOP.41.data) == 0x1000000202 && $(dcp_observation receivedByAP.41.data) == 0x242 ))
    [[ $(dcp_observation command.tag) == A401 && $(dcp_observation command.headerIntact) == true ]]
    [[ $(dcp_observation command.output.0) == 0 && $(dcp_observation displayPages.0) == 0 ]]
    for i in 1 2 3; do
        [[ $(dcp_observation command.output.$i) == 165 ]]
    done
    [[ $(dcp_observation syslog.records.15.message) == *"Driver didn't load in iBoot"* ]]
    [[ $(dcp_observation syslog.records.17.message) == *"start_hardware() failed"* ]]
    [[ $(dcp_observation syslog.records.19.index) == 19 && $(dcp_observation pendingForIOP) == 0 ]]
    print "dcp-start received the A401 ACK, one changed output byte and the missing iBoot driver diagnostic"
    for probe in dcp-boot-display dcp-boot-mailbox; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation power) == online && $(dcp_observation changedTextPages) == 0 ]]
        [[ $(dcp_observation receivedByIOP.24.endpoint) == 0 && $(dcp_observation receivedByIOP.25.endpoint) == 35 ]]
        (( $(dcp_observation receivedByIOP.24.data) == 0x0050002300000002 ))
        (( $(dcp_observation receivedByIOP.25.data) == 0x0080000000000000 ))
        [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation syslog.records.14.index) == 14 ]]
        [[ $(dcp_observation logPaddingChanged) == false && $(dcp_observation toAP) == 0 ]]
        if [[ $probe == dcp-boot-display ]]; then
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x23e40c110 ]]
        else
            [[ $(dcp_observation smc.statusReads) == 1 && $(dcp_observation smc.requests) == 1 ]]
            (( $(dcp_observation smc.requests.0.endpoint) == 0x20 && $(dcp_observation smc.requests.0.data) == 0x80017 ))
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x231344074 ]]
        fi
        print "$probe delivered AFK INIT on endpoint 35, stopped at $(dcp_observation accessIPA)"
    done
    for probe in dcp-boot-io dcp-boot-wake; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation displayBank.log.0.offset) == 116 && $(dcp_observation displayBank.log.0.value) == 1 ]]
        [[ $(dcp_observation contextPointer) != 0 && $(dcp_observation changedTextPages) == 0 ]]
        [[ $(dcp_observation smc.requests) == 1 && $(dcp_observation pendingForIOP) == 0 ]]
        [[ $(dcp_observation stop) == wait && $(dcp_observation pc) == 0x2324 ]]
        [[ $(dcp_observation wait.irqMasked) == true && $(dcp_observation wait.fiqMasked) == true ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation physicalTimerControl) == 0 ]]
        if [[ $probe == dcp-boot-io ]]; then
            [[ $(dcp_observation displayBank.log) == 1 ]]
        else
            [[ $(dcp_observation displayWakePC) == 0x2324 ]]
            [[ $(dcp_observation displayBank.log) == 3 && $(dcp_observation displayBank.log.1.value) == 0 ]]
            [[ $(dcp_observation displayBank.log.2.value) == 1 && $(dcp_observation receivedByIOP.39.endpoint) == 0 ]]
            (( $(dcp_observation receivedByIOP.39.data) == 0x0050002300000002 ))
            [[ $(dcp_observation receivedByIOP.40.endpoint) == 35 ]]
            (( $(dcp_observation receivedByIOP.40.data) == 0x0080000000000000 ))
        fi
        print "$probe reached $(dcp_observation stop) at $(dcp_observation pc)"
    done
    result=$("$lab" dcp-system-wake "$inputs")
    [[ $(dcp_observation displayWakePC) == 0x2324 && $(dcp_observation stop) == wait ]]
    [[ $(dcp_observation receivedByIOP.40.endpoint) == 32 && $(dcp_observation pendingForIOP) == 0 ]]
    (( $(dcp_observation receivedByIOP.39.data) == 0x0050002000000002 ))
    (( $(dcp_observation receivedByIOP.40.data) == 0x0080000000000000 ))
    [[ $(dcp_observation toAP) == 0 && $(dcp_observation changedTextPages) == 0 ]]
    print "dcp-system-wake delivered AFK INIT to endpoint 32 and returned to WFI"
    result=$("$lab" dcp-iomfb-wake "$inputs")
    [[ $(dcp_observation displayWakePC) == 0x2324 && $(dcp_observation pendingForIOP) == 0 ]]
    (( $(dcp_observation receivedByIOP.39.data) == 0x0050003700000002 ))
    [[ $(dcp_observation toAP.0.endpoint) == 55 && $(dcp_observation changedTextPages) == 0 ]]
    (( $(dcp_observation toAP.0.data) == 0xd30100 ))
    print "dcp-iomfb-wake received the endpoint 55 opening word after WFI"
    result=$("$lab" dcp-smc-init "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation service.mappedSize) == 49152 && $(dcp_observation smc.requests) == 1 ]]
    [[ $(dcp_observation smc.requests.0.endpoint) == 32 && $(dcp_observation smc.received.endpoint) == 32 ]]
    (( $(dcp_observation smc.requests.0.data) == 0x80017 && $(dcp_observation smc.replyReads) > 0 ))
    [[ $(dcp_observation smc.offered) == $(dcp_observation service.smcBase) ]]
    [[ $(dcp_observation smc.received.data) == $(dcp_observation service.smcBase) ]]
    [[ $(dcp_observation smc.notification) == 128 && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation syslog.records.15.message) == "IOMFB: SMCService published" ]]
    [[ $(dcp_observation displayBank.log.2.offset) == 52 && $(dcp_observation displayBank.log.2.value) == 48 ]]
    [[ $(dcp_observation stop) == wait && $(dcp_observation pc) == 0x2324 ]]
    [[ $(dcp_observation toAP) == 2 && $(dcp_observation toAP.0.endpoint) == 35 && $(dcp_observation toAP.1.endpoint) == 35 ]]
    (( $(dcp_observation toAP.0.data) == 0x00a0000000000100 && $(dcp_observation toAP.1.data) == 0x008900000200cafe ))
    print "dcp-smc-init observed SMCService publication and a 32 KiB AFK buffer request on endpoint 35"
    result=$("$lab" dcp-afk-buffer "$inputs")
    [[ $(dcp_observation stop) == wait && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == offered && $(dcp_observation afk.tag) == 51966 ]]
    [[ $(dcp_observation service.mappedSize) == 81920 && $(dcp_observation receivedByIOP.42.endpoint) == 35 ]]
    (( $(dcp_observation service.afkBase) == $(dcp_observation service.smcBase) + 0x4000 ))
    (( $(dcp_observation receivedByIOP.42.data) == (0x00a1000000000000 | $(dcp_observation service.afkBase)) ))
    [[ $(dcp_observation toAP) == 2 && $(dcp_observation toAP.0.endpoint) == 35 && $(dcp_observation toAP.1.endpoint) == 35 ]]
    (( $(dcp_observation toAP.0.data) == 0x008a00000100cafe && $(dcp_observation toAP.1.data) == 0x008b01000100cafe ))
    print "dcp-afk-buffer received disjoint 16 KiB TX and RX descriptors on endpoint 35"
    result=$("$lab" dcp-afk-start "$inputs")
    [[ $(dcp_observation stop) == wait && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == starting && $(dcp_observation afk.tag) == 51966 ]]
    [[ $(dcp_observation afk.tx.offset) == 0 && $(dcp_observation afk.rx.offset) == 16384 ]]
    for direction in tx rx; do
        [[ $(dcp_observation afk.$direction.blockSize) == 128 && $(dcp_observation afk.$direction.capacity) == 16000 ]]
        [[ $(dcp_observation afk.$direction.size) == 16384 ]]
    done
    [[ $(dcp_observation receivedByIOP.43.endpoint) == 35 && $(dcp_observation toAP) == 2 ]]
    (( $(dcp_observation receivedByIOP.43.data) == 0x00a3000000000000 ))
    [[ $(dcp_observation toAP.0.endpoint) == 35 && $(dcp_observation toAP.1.endpoint) == 35 ]]
    (( $(dcp_observation toAP.0.data) == 0x0086000000000000 && $(dcp_observation toAP.1.data) == 0x0085000001000000 ))
    print "dcp-afk-start validated both ring headers and received START_ACK and RECV"
    result=$("$lab" dcp-afk-discover "$inputs")
    [[ $(dcp_observation stop) == wait && $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == announced && $(dcp_observation afk.service.name) == disp0-service ]]
    [[ $(dcp_observation afk.service.channel) == 0 && $(dcp_observation afk.service.interfaceID) == 1 ]]
    [[ $(dcp_observation afk.service.hasDescriptorManager) == true ]]
    print "dcp-afk-discover received the disp0-service announcement on channel 0, interface 1"
    result=$("$lab" dcp-afk-iboot "$inputs")
    [[ $(dcp_observation stop) == wait && $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    # The opening is taken from the first word the IOP consumed on this endpoint.
    (( $(dcp_observation afk.opening) == 0x0080000000000008 ))
    [[ $(dcp_observation afk.phase) == announced && $(dcp_observation afk.service.name) == disp0-service ]]
    [[ $(dcp_observation afk.service.channel) == 1 && $(dcp_observation afk.service.interfaceID) == 1 ]]
    [[ $(dcp_observation afk.service.hasDescriptorManager) == true ]]
    for direction in tx rx; do
        [[ $(dcp_observation afk.$direction.blockSize) == 64 && $(dcp_observation afk.$direction.capacity) == 16192 ]]
    done
    (( $(dcp_observation receivedByAP.42.data) == 0x0085000000c00000 ))
    print "dcp-afk-iboot received an EPIC announcement on channel 1 after INIT with low word 8"
    result=$("$lab" dcp-afk-hpd "$inputs")
    [[ $(dcp_observation stop) == wait && $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == queried && $(dcp_observation afk.readCursor) == 320 ]]
    [[ $(dcp_observation afk.hpd.result) == 0 && $(dcp_observation afk.hpd.connected) == false ]]
    [[ $(dcp_observation afk.hpd.timingCount) == 0 && $(dcp_observation afk.hpd.colorCount) == 0 ]]
    [[ $(dcp_observation receivedByIOP.44.endpoint) == 35 && $(dcp_observation receivedByAP.43.endpoint) == 35 ]]
    (( $(dcp_observation receivedByIOP.44.data) == 0x00a2000000000000 && $(dcp_observation receivedByAP.43.data) == 0x008500c0014000c0 ))
    print "dcp-afk-hpd received a GET_HPD reply for display 0 with no attached panel"
    result=$("$lab" dcp-afk-panel "$inputs")
    [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x23b710038 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation afk.readCursor) == 192 ]]
    [[ $(dcp_observation syslog.records.16.message) == setPowerRequest && $(dcp_observation pendingForIOP) == 0 ]]
    [[ $(dcp_observation toAP) == 0 && $(dcp_observation receivedByIOP.44.endpoint) == 35 ]]
    (( $(dcp_observation receivedByIOP.44.data) == 0x00a2000000000000 ))
    print "dcp-afk-panel observed PIbootInterface setPowerRequest before the PMGR read"
    result=$("$lab" dcp-panel-pmgr "$inputs")
    [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230046020 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation displayPMGR.log) == 81 && $(dcp_observation afk.phase) == requestingPower ]]
    for idx offset in 6 8 14 32 23 40 34 48 45 56 56 64 67 72; do
        [[ $(dcp_observation displayPMGR.log.$idx.write) == true && $(dcp_observation displayPMGR.log.$idx.offset) == $offset ]]
        [[ $(dcp_observation displayPMGR.log.$idx.value) == 15 ]]
        (( ++idx ))
        [[ $(dcp_observation displayPMGR.log.$idx.write) == false && $(dcp_observation displayPMGR.log.$idx.offset) == $offset ]]
        [[ $(dcp_observation displayPMGR.log.$idx.value) == 255 ]]
    done
    [[ $(dcp_observation syslog.records.18.message) == "IOMFB: Invalid calibration type requested: 0" ]]
    [[ $(dcp_observation syslog.records.20.message) == "IOMFB: BrightnessUtil published" ]]
    print "dcp-panel-pmgr checked seven display power requests and stopped on the pipe revision read"
    for mode revision idx in dcp-pipe-a0 0xe0000 22 dcp-pipe-e4 0xe4000 21; do
        result=$("$lab" "$mode" "$inputs")
        [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230048024 ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation displayPMGR.log) == 81 && $(dcp_observation afk.phase) == requestingPower ]]
        [[ $(dcp_observation pipe.log) == 1 && $(dcp_observation pipe.log.0.write) == false ]]
        (( $(dcp_observation pipe.log.0.offset) == 0x46020 && $(dcp_observation pipe.log.0.value) == revision ))
        (( $(dcp_observation pipe.pending.offset) == 0x48024 && $(dcp_observation pipe.pending.width) == 4 ))
        if [[ $mode == dcp-pipe-a0 ]]; then
            [[ $(dcp_observation syslog.records.21.message) == "IOMFB did_boot: pipe version 0xe0000 found, detected A0 version" ]]
        fi
        [[ $(dcp_observation syslog.records.$idx.message) == "setup_tunables_base_target: Tunables Target 1 DispTarget52" ]]
        [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
        print "$mode selected DispTarget52 and stopped on the next pipe read"
    done
    for mode dimensions next in dcp-pipe-empty 0x00200020 0x23004880c dcp-pipe-canvas 0x04650984 0x230050004; do
        result=$("$lab" "$mode" "$inputs")
        [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == $next ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.log) == 5 ]]
        for idx offset in 1 0x48024 2 0x4802c 3 0x4892c 4 0x46040; do
            (( $(dcp_observation pipe.log.$idx.offset) == offset ))
            [[ $(dcp_observation pipe.log.$idx.write) == false ]]
        done
        (( $(dcp_observation pipe.log.4.value) == dimensions ))
        [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
        if [[ $mode == dcp-pipe-empty ]]; then
            [[ $(dcp_observation syslog.records.33.message) == "brightness_changed: brightness value: 65536" ]]
        fi
        print "$mode read the dimension pair and stopped at $next"
    done
    result=$("$lab" dcp-pipe-idle "$inputs")
    [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230048050 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.log) == 27 ]]
    [[ $(dcp_observation receivedByIOP) == 66 && $(dcp_observation receivedByAP) == 64 ]]
    [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
    for idx in 8 11 14 17 20; do
        [[ $(dcp_observation pipe.log.$idx.write) == true ]]
        (( $(dcp_observation pipe.log.$idx.offset) == 0x126c0 && $(dcp_observation pipe.log.$idx.value) == 0xc0064 ))
    done
    (( $(dcp_observation pipe.log.21.offset) == 0x12cfc && $(dcp_observation pipe.log.21.value) == 0x4140901c ))
    [[ $(dcp_observation syslog.records.34.message) == *"Enabled M3 TSQ events for release buffer notification" ]]
    [[ $(dcp_observation syslog.records.36.message) == *"forcing refresh rate: disabled" ]]
    print "dcp-pipe-idle recorded six writes and received 66 AP messages without extending the FIFO"
    result=$("$lab" dcp-pipe-blank "$inputs")
    [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x230840000 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.log) == 48 ]]
    [[ $(dcp_observation pipe.pending.window) == 1 && $(dcp_observation pipe.pending.store) == 0 ]]
    [[ $(dcp_observation pipe.pending.reason) == unsupported ]]
    for idx offset value in 27 0x48050 0 31 0x126c0 0x40c0064 45 0x48050 0 46 0x4880c 0 47 0x1d4048 8; do
        (( $(dcp_observation pipe.log.$idx.window) == (idx >= 45) ))
        (( $(dcp_observation pipe.log.$idx.offset) == offset && $(dcp_observation pipe.log.$idx.value) == value ))
    done
    [[ $(dcp_observation syslog.records.39.message) == "IOMFB: cannot find perf state table from PMGR!" ]]
    [[ $(dcp_observation syslog.records.41.message) == "IOMFB: Writing tunables with target 1" ]]
    [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
    print "dcp-pipe-blank reached the first tunable write after accessing both display windows"
    result=$("$lab" dcp-pipe-tunables "$inputs")
    [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230846044 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.log) == 48 ]]
    [[ $(dcp_observation pipe.pending.window) == 1 && $(dcp_observation pipe.pending.reason) == unsupported ]]
    (( $(dcp_observation pipe.pending.offset) == 0x46044 && $(dcp_observation pipe.pending.width) == 4 ))
    [[ $(dcp_observation pipe.tunables.window) == 1 && $(dcp_observation pipe.tunables.writes) == 13727 ]]
    [[ $(dcp_observation pipe.tunables.runs) == 93 ]]
    for idx lower upper first last in 0 0x40000 0x40000 0 0 6 0x4603c 0x46044 0x4380924 0x1100210 \
                                      59 0xa0200 0xa41fc 0xfa079500 0 92 0x187f04 0x187f14 10 2; do
        run=pipe.tunables.runs.$idx
        (( $(dcp_observation $run.logIndex) == 48 && $(dcp_observation $run.start) == lower ))
        (( $(dcp_observation $run.end) == upper && $(dcp_observation $run.firstValue) == first ))
        (( $(dcp_observation $run.lastValue) == last ))
    done
    [[ $(dcp_observation syslog.records.41.message) == "IOMFB: Writing tunables with target 1" ]]
    [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
    print "dcp-pipe-tunables recorded 13727 writes in 93 runs before the window 1 +0x46044 read"
    for probe value in dcp-pipe-readback 0x1100210 dcp-pipe-zero 0; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230846094 ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.log) == 49 ]]
        [[ $(dcp_observation pipe.tunables.writes) == 13727 && $(dcp_observation pipe.pending.reason) == unsupported ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation pipe.log.48.window) == 1 && $(dcp_observation pipe.log.48.write) == false ]]
        (( $(dcp_observation pipe.log.48.offset) == 0x46044 && $(dcp_observation pipe.log.48.value) == value ))
        print "$probe saved the first field, then requested window 1 +0x46094"
    done
    result=$("$lab" dcp-pipe-snapshot "$inputs")
    [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230850024 ]]
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.log) == 106 ]]
    [[ $(dcp_observation afkProgress.tx.reader) == 128 && $(dcp_observation afkProgress.tx.writer) == 128 ]]
    [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
    [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
    [[ $(dcp_observation pipe.pending.window) == 1 && $(dcp_observation pipe.pending.reason) == unsupported ]]
    for idx offset value in 48 0x46044 0x1100210 49 0x46094 0 50 0x46088 0x63a0 104 0x4636c 0 105 0x46040 0x4380924; do
        [[ $(dcp_observation pipe.log.$idx.window) == 1 && $(dcp_observation pipe.log.$idx.write) == false ]]
        (( $(dcp_observation pipe.log.$idx.offset) == offset && $(dcp_observation pipe.log.$idx.value) == value ))
    done
    print "dcp-pipe-snapshot read 57 fields and the stored size, with the power command still pending"
    for probe target bank entries reads zeros runs in \
        dcp-pipe-tables 0x230910010 1 106 4124 4 10 \
        dcp-pipe-blocks 0x2300400b4 0 113 9684 295 71; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == $target ]]
        [[ $(dcp_observation pipe.pending.window) == $bank && $(dcp_observation pipe.pending.reason) == unsupported ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.log) == $entries ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 128 && $(dcp_observation afkProgress.tx.writer) == 128 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
        [[ $(dcp_observation pipe.tunables.writes) == 13727 && $(dcp_observation pipe.tunables.runs) == 93 ]]
        [[ $(dcp_observation pipe.tunables.reads) == $reads && $(dcp_observation pipe.tunables.zeroInputs) == $zeros ]]
        [[ $(dcp_observation pipe.tunables.readRuns) == $runs ]]
        for idx src lower upper first order in 0 stored 0x50024 0x5002c 0x20002 13833 \
            1 zero 0x50038 0x50038 0 13836 8 stored 0xa0200 0xa41fc 0xfa079500 13858 \
            10 zero 0x110010 0x11011c 0 17957 15 zero 0x82488 0x825ac 0 18327 \
            16 stored 0x825b0 0x825b0 0xffff 18401 70 stored 0xf4200 0xf81fc 0x15088700 19428; do
            if (( idx >= runs )); then break; fi
            run=pipe.tunables.readRuns.$idx
            [[ $(dcp_observation $run.source) == $src && $(dcp_observation $run.accessIndex) == $order ]]
            (( $(dcp_observation $run.start) == lower && $(dcp_observation $run.end) == upper ))
            (( $(dcp_observation $run.firstValue) == first ))
        done
        print "$probe recorded $reads table reads including $zeros explicit zeros, stopped at $target"
    done
    for probe version in dcp-pio-busy 0 dcp-pio-idle 0 dcp-pio-second 0x10001 dcp-pio-third 0x50000; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == memoryRead && $(dcp_observation afk.phase) == requestingPower ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 128 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
        (( $(dcp_observation pipe.log.113.offset) == 0x400b4 && $(dcp_observation pipe.log.113.value) == version ))
        [[ $(dcp_observation pipe.log.125.write) == true && $(dcp_observation pipe.log.125.value) == 1 ]]
        if [[ $probe == dcp-pio-busy ]]; then
            [[ $(dcp_observation accessIPA) == 0x23004000c && $(dcp_observation pipe.pending.reason) == logFull ]]
            [[ $(dcp_observation pipe.log) == 512 && $(dcp_observation pipe.pioControl) == 1 ]]
            (( $(dcp_observation pipe.log.126.value) == 0x80000000 && $(dcp_observation pipe.log.511.value) == 0x80000000 ))
            print "$probe polled +0x4000c until the ordinary log reached its limit"
            continue
        fi
        [[ $(dcp_observation accessIPA) == 0x23133c000 && $(dcp_observation pipe.log) == 150 ]]
        [[ $(dcp_observation pipe.pioControl) == 0 && $(dcp_observation pipe.tunables.reads) == 9692 ]]
        for idx offset value in 124 0x40008 31 128 0x40054 7 130 0x40000 0 132 0x40024 0 133 0x400f0 0 \
                                146 0x40040 0 147 0x4010c 0; do
            [[ $(dcp_observation pipe.log.$idx.window) == 0 && $(dcp_observation pipe.log.$idx.write) == true ]]
            (( $(dcp_observation pipe.log.$idx.offset) == offset && $(dcp_observation pipe.log.$idx.value) == value ))
        done
        print "$probe cleared eight PIODMA base pairs and reached the ADS version read"
    done
    for probe in dcp-ads-zero dcp-ads-expected; do
        result=$("$lab" "$probe" "$inputs")
        (( $(dcp_observation ads.address) == 0x23133c000 ))
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 128 && $(dcp_observation afkProgress.tx.writer) == 128 ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        if [[ $probe == dcp-ads-zero ]]; then
            [[ $(dcp_observation ads.version) == 0 && $(dcp_observation ads.reads) == 2 ]]
            [[ $(dcp_observation stop) == wait && $(dcp_observation afk.phase) == powerReply ]]
            [[ $(dcp_observation afkProgress.rx.reader) == 256 && $(dcp_observation afkProgress.rx.writer) == 256 ]]
            [[ $(dcp_observation afk.readCursor) == 256 && $(dcp_observation receivedByAP.80.endpoint) == 35 ]]
            (( $(dcp_observation afk.powerResult) == 0xe00002bc ))
            (( $(dcp_observation receivedByAP.80.data) == 0x008500c0010000c0 ))
            [[ $(dcp_observation syslog.records.46.message) == "IOMFB ADSHandler: wrong HW version. Expected 10000, saw 0" ]]
            [[ $(dcp_observation syslog.records.52.message) == "start_hardware failed" ]]
            print "$probe received a display power error on endpoint 35 and returned to WFI"
        else
            [[ $(dcp_observation ads.version) == 65536 && $(dcp_observation ads.reads) == 1 ]]
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230846030 ]]
            [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation pipe.pending.window) == 1 ]]
            [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
            print "$probe continued to window 1 +0x46030 with power pending"
        fi
    done
    for probe writes runs in dcp-pipe-restore 56 25 dcp-pipe-program 9341 68 dcp-reset-held 9341 68 dcp-reset-clear 9353 77; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation afkProgress.tx.reader) == 128 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        [[ $(dcp_observation pipe.tunables.writes) == 13727 && $(dcp_observation pipe.program.restored) == 56 ]]
        [[ $(dcp_observation pipe.program.writes) == $writes && $(dcp_observation pipe.program.runs) == $runs ]]
        (( $(dcp_observation pipe.log.150.offset) == 0x46030 && $(dcp_observation pipe.log.150.value) == 0 ))
        for idx lower upper last order in 0 0x46088 0x46088 0x63a0 23570 24 0x46094 0x46094 0 23625 \
            58 0x70000 0x72408 0x800000 23726 59 0x111000 0x114608 0xe66278 26033 \
            60 0x111000 0x114608 0x7ffff 29492 67 0x184030 0x184030 1 32958; do
            if (( idx >= runs )); then break; fi
            run=pipe.program.runs.$idx
            (( $(dcp_observation $run.start) == lower && $(dcp_observation $run.end) == upper ))
            (( $(dcp_observation $run.lastValue) == last && $(dcp_observation $run.accessIndex) == order ))
        done
        case $probe in
        dcp-pipe-restore)
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x230848154 ]]
            [[ $(dcp_observation pipe.pending.store) == 1 && $(dcp_observation pipe.program.resetRequested) == false ]] ;;
        dcp-pipe-program)
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230984030 ]]
            [[ $(dcp_observation pipe.program.resetRequested) == true && $(dcp_observation pipe.log) == 193 ]] ;;
        dcp-reset-held)
            [[ $(dcp_observation stop) == wait && $(dcp_observation pipe.log.193.value) == 1 ]] ;;
        dcp-reset-clear)
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x23134402c ]]
            [[ $(dcp_observation pipe.log.193.value) == 0 && $(dcp_observation displayBank.pending.store) == 64 ]] ;;
        esac
        print "$probe restored 56 fields and recorded $writes writes after the ADS check"
    done
    for probe in dcp-m3-setup dcp-m3-zero dcp-m3-eight dcp-m3-pmgr dcp-m3-ptd; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation afkProgress.tx.reader) == 128 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        (( $(dcp_observation displayBank.log.5.offset) == 0x2c && $(dcp_observation displayBank.log.5.value) == 0x40 ))
        (( $(dcp_observation displayBank.log.6.offset) == 0x2c && $(dcp_observation displayBank.log.6.value) == 0x1c0 ))
        if [[ $probe == dcp-m3-setup ]]; then
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x2300460e4 ]]
            print "$probe reached the precision read in window 0"
            continue
        fi
        precision=0x80000000
        value=0x202
        if [[ $probe == dcp-m3-zero ]]; then
            precision=0
            value=0x303
            [[ $(dcp_observation syslog.records.59.message) == *"unknown precision 0, using worst case of 14" ]]
        fi
        [[ $(dcp_observation pipe.log.195.window) == 0 && $(dcp_observation pipe.program.writes) == 9359 ]]
        (( $(dcp_observation pipe.log.195.offset) == 0x460e4 && $(dcp_observation pipe.log.195.value) == precision ))
        (( $(dcp_observation pipe.program.runs.82.start) == 0x461d0 && $(dcp_observation pipe.program.runs.82.firstValue) == value ))
        if [[ $probe == dcp-m3-zero || $probe == dcp-m3-eight ]]; then
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x23b060004 ]]
            print "$probe reached the PMGR status poll"
            continue
        fi
        [[ $(dcp_observation performance.log) == 6 && $(dcp_observation performance.selection) == 1 ]]
        [[ $(dcp_observation performance.log.3.write) == true && $(dcp_observation performance.log.4.value) == 1 ]]
        if [[ $probe == dcp-m3-pmgr ]]; then
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x23b3d0568 ]]
            print "$probe reached the PTD notification"
        else
            [[ $(dcp_observation stop) == wait && $(dcp_observation smc.requests) == 2 ]]
            (( $(dcp_observation performance.notification) == 0x2000000000000000 ))
            (( $(dcp_observation smc.requests.1.endpoint) == 32 && $(dcp_observation smc.requests.1.data) == 0x6750313300040011 ))
            (( $(dcp_observation smc.gp13.value) == 0x800000 ))
            [[ $(dcp_observation smc.gp13.consumed) == false && $(dcp_observation smc.replyReads) == 1 ]]
            [[ $(dcp_observation syslog.records.67.message) == "IOMFB: AppleDCPAVPowerController found, powering up" ]]
            print "$probe reported a gP13 request on the SMC link and reached WFI"
        fi
    done
    for probe code in dcp-gp13-one 1 dcp-gp13-zero 0 dcp-gp13-pmgr 0; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation afkProgress.tx.reader) == 128 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        [[ $(dcp_observation stop) == memoryRead && $(dcp_observation smc.requests) == 2 ]]
        [[ $(dcp_observation smc.received.data) == $(dcp_observation service.smcBase) ]]
        [[ $(dcp_observation smc.gp13.status) == $code && $(dcp_observation smc.gp13.consumed) == true ]]
        (( $(dcp_observation smc.gp13.value) == 0x800000 && $(dcp_observation smc.gp13.notification) == 0x80 ))
        [[ $(dcp_observation smc.replyReads) == 2 && $(dcp_observation smc.notification) == 128 ]]
        if [[ $probe == dcp-gp13-pmgr ]]; then
            [[ $(dcp_observation accessIPA) == 0x231080024 && $(dcp_observation displayPMGR.log) == 98 ]]
            for idx store value in 81 false 0 92 true 0 94 true 15 95 false 255 97 true 0x100000ff; do
                [[ $(dcp_observation displayPMGR.log.$idx.offset) == 16 && $(dcp_observation displayPMGR.log.$idx.write) == $store ]]
                (( $(dcp_observation displayPMGR.log.$idx.value) == value ))
            done
            print "$probe reached the 32-bit read at 0x231080024"
        else
            [[ $(dcp_observation accessIPA) == 0x23b710010 && $(dcp_observation displayPMGR.pending.offset) == 16 ]]
            print "$probe consumed SMC status $code and reached display PMGR +0x10"
        fi
    done
    for probe entries target in dcp-dsi-setup 55 0x2310000b8 dcp-dsi-held 512 0x231080034 \
        dcp-dsi-waiting 512 0x231080004 dcp-dsi-partial 512 0x2310000b0 dcp-dsi-stop 400 0x2310c0020 dcp-dsi-ports 406 wait; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation displayTiming.limitMilliseconds) == 1000 && $(dcp_observation displayTiming.runs) -gt 0 ]]
        [[ $(dcp_observation displayTiming.waitAllowanceNanoseconds) == 0 && $(dcp_observation displayTiming.creditedNanoseconds) == 0 ]]
        [[ $(dcp_observation displayTiming.layerAllowanceNanoseconds) == 0 && $(dcp_observation displayTiming.waitCreditNanoseconds) == 0 ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation afkProgress.tx.reader) == 128 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation smc.gp13.consumed) == true && $(dcp_observation dsi.log) == $entries ]]
        (( $(dcp_observation dsi.base) == 0x231000000 ))
        if [[ $target != wait ]]; then [[ $(dcp_observation accessIPA) == $target ]]; fi
        if (( entries == 512 )); then
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation dsi.full) == true ]]
            [[ $(dcp_observation dsi.log.511.write) == false ]]
            case $probe in
            dcp-dsi-held)    (( $(dcp_observation dsi.log.511.value) == 0x920030b4 )) ;;
            dcp-dsi-waiting) (( $(dcp_observation dsi.log.511.value) == 0 )) ;;
            dcp-dsi-partial) (( $(dcp_observation dsi.log.511.value) == 0x94 )) ;;
            esac
        elif [[ $probe == dcp-dsi-setup ]]; then
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation dsi.full) == false ]]
        else
            (( $(dcp_observation dsi.log.383.value) == 0x920030b0 ))
            (( $(dcp_observation dsi.log.397.value) == 0x10 && $(dcp_observation dsi.log.398.value) == 0x294 ))
            if [[ $probe == dcp-dsi-stop ]]; then
                [[ $(dcp_observation stop) == memoryWrite ]]
                (( $(dcp_observation dsi.pending.store) == 0x3100006c ))
            else
                [[ $(dcp_observation stop) == wait && $(dcp_observation smc.requests) == 3 ]]
                (( $(dcp_observation smc.requests.2.endpoint) == 32 && $(dcp_observation smc.requests.2.data) == 0x6750313200040011 ))
                (( $(dcp_observation smc.gp12.value) == 0x03000002 ))
                [[ $(dcp_observation smc.gp12.consumed) == false ]]
                for idx offset value in 400 0xc0020 0x3100006c 401 0xc0028 0x31000070 402 0xc0024 0x3100006c 403 0xc002c 0x31000070; do
                    (( $(dcp_observation dsi.log.$idx.offset) == offset && $(dcp_observation dsi.log.$idx.value) == value ))
                done
            fi
        fi
        print "$probe recorded $entries DSI accesses before $target"
    done
    for probe code entries in dcp-gp12-zero 0 406 dcp-gp12-one 1 407 dcp-gp12-empty 1 408; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation afkProgress.tx.reader) == 128 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation smc.requests) == 3 && $(dcp_observation smc.gp13.status) == 0 ]]
        (( $(dcp_observation smc.gp12.value) == 0x03000002 && $(dcp_observation smc.gp12.notification) == 0x80 ))
        [[ $(dcp_observation smc.gp12.consumed) == true && $(dcp_observation smc.gp12.status) == $code ]]
        [[ $(dcp_observation dsi.log) == $entries && $(dcp_observation dsi.full) == false ]]
        if (( code == 1 )); then
            [[ $(dcp_observation dsi.log.406.write) == true ]]
            (( $(dcp_observation dsi.log.406.offset) == 0x6c && $(dcp_observation dsi.log.406.value) == 0x2805 ))
        fi
        if [[ $probe == dcp-gp12-one ]]; then
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x231000074 ]]
        else
            [[ $(dcp_observation stop) == wait && $(dcp_observation pc) == 0x2324 ]]
            if [[ $probe == dcp-gp12-empty ]]; then
                [[ $(dcp_observation dsi.log.407.write) == false && $(dcp_observation dsi.commandEmpty) == true ]]
                (( $(dcp_observation dsi.log.407.offset) == 0x74 && $(dcp_observation dsi.log.407.value) == 1 ))
            fi
        fi
        print "$probe consumed SMC status $code and recorded $entries DSI accesses"
    done
    for probe in dcp-gp12-wake dcp-gp12-timer dcp-gp13-next-zero dcp-gp13-next-one; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation afkProgress.tx.reader) == 128 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
        [[ $(dcp_observation smc.gp12.status) == 0 && $(dcp_observation smc.gp12.consumed) == true ]]
        (( $(dcp_observation timerDelivery.event) == 0x70000 && $(dcp_observation timerDelivery.wakes) > 0 ))
        claims=$(dcp_observation timerDelivery.claims)
        [[ $(dcp_observation timerDelivery.disables) == $claims && $(dcp_observation dsi.log) == 406 ]]
        if [[ $probe == dcp-gp12-wake ]]; then
            [[ $claims == 0 && $(dcp_observation timerDelivery.wakes) == 1 ]]
            [[ $(dcp_observation stop) == wait && $(dcp_observation smc.requests) == 3 ]]
        else
            (( claims > 0 && claims <= 8 && $(dcp_observation smc.requests) == 4 ))
            (( $(dcp_observation smc.requests.3.data) == 0x6750313300040011 && $(dcp_observation smc.requests.3.endpoint) == 32 ))
            (( $(dcp_observation smc.gp13.value) == 0x00800000 && $(dcp_observation smc.nextGP13.value) == 0x00800001 ))
            if [[ $probe == dcp-gp12-timer ]]; then
                [[ $(dcp_observation stop) == wait && $(dcp_observation smc.nextGP13.consumed) == false ]]
            else
                [[ $(dcp_observation smc.nextGP13.consumed) == true && $(dcp_observation smc.nextGP13.notification) == 128 ]]
                [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x23100006c ]]
                if [[ $probe == dcp-gp13-next-zero ]]; then
                    (( $(dcp_observation smc.nextGP13.status) == 0 && $(dcp_observation dsi.pending.store) == 0x4905 ))
                else
                    (( $(dcp_observation smc.nextGP13.status) == 1 && $(dcp_observation dsi.pending.store) == 0x2805 ))
                fi
            fi
        fi
        print "$probe recorded $claims timer claims and matching disables"
    done
    for probe first second entries in dcp-panel-data 0 0 426 dcp-panel-empty 0 0 460 dcp-panel-short 8 14 503 \
        dcp-panel-second 0 15 490 dcp-panel-zeros 8 15 505; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 128 && $(dcp_observation afkProgress.tx.writer) == 128 ]]
        [[ $(dcp_observation smc.nextGP13.notification) == 128 && $(dcp_observation smc.nextGP13.status) == 0 ]]
        [[ $(dcp_observation dsi.log) == $entries && $(dcp_observation dsi.full) == false ]]
        [[ $(dcp_observation dsi.panel.reads.0.bytes) == 32 && $(dcp_observation dsi.panel.reads.0.words) == $first ]]
        if [[ $probe != dcp-panel-data ]]; then
            [[ $(dcp_observation dsi.panel.reads.1.bytes) == 57 && $(dcp_observation dsi.panel.reads.1.words) == $second ]]
        fi
        if (( second == 15 )); then
            [[ $(dcp_observation stop) == wait && $(dcp_observation dsi.panel.displayOn) == true ]]
            [[ $(dcp_observation dsi.panel.columns) == 1080 && $(dcp_observation dsi.panel.rows) == 2340 ]]
            [[ $(dcp_observation afk.phase) == powerReply && $(dcp_observation afk.powerResult) == 0 ]]
            [[ $(dcp_observation afkProgress.rx.reader) == 256 && $(dcp_observation afkProgress.rx.writer) == 256 ]]
            [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
            [[ $(dcp_observation receivedByAP.108.endpoint) == 35 ]]
            (( $(dcp_observation receivedByAP.108.data) == 0x008500c0010000c0 ))
            [[ $(dcp_observation syslog.records.80.message) == "plug_gated: display HPD asserted." ]]
            print "$probe received power status 0 on endpoint 35 after $first and $second zero words"
        else
            [[ $(dcp_observation afk.phase) == requestingPower && $(dcp_observation dsi.panel.displayOn) == false ]]
            [[ $(dcp_observation afkProgress.rx.reader) == 192 && $(dcp_observation afkProgress.rx.writer) == 192 ]]
            if [[ $probe == dcp-panel-data ]]; then
                [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x231000070 ]]
            else
                [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x23b710010 ]]
                (( $(dcp_observation displayPMGR.pending.store) == 0x4ff ))
            fi
            print "$probe stopped with the power request pending"
        fi
    done
    result=$("$lab" dcp-panel-hpd "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation stop) == wait && $(dcp_observation dsi.panel.displayOn) == true ]]
    [[ $(dcp_observation afk.phase) == queried && $(dcp_observation afk.powerResult) == 0 ]]
    [[ $(dcp_observation afk.sequence) == 2 && $(dcp_observation afk.writeCursor) == 256 ]]
    [[ $(dcp_observation afkProgress.tx.reader) == 256 && $(dcp_observation afkProgress.tx.writer) == 256 ]]
    [[ $(dcp_observation afkProgress.rx.reader) == 384 && $(dcp_observation afkProgress.rx.writer) == 384 ]]
    [[ $(dcp_observation afk.readCursor) == 384 && $(dcp_observation receivedByAP.109.endpoint) == 35 ]]
    (( $(dcp_observation receivedByAP.109.data) == 0x0085010001800100 ))
    [[ $(dcp_observation afk.hpd.result) == 0 && $(dcp_observation afk.hpd.connected) == true ]]
    [[ $(dcp_observation afk.hpd.timingCount) == 1 && $(dcp_observation afk.hpd.colorCount) == 1 ]]
    [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
    print "dcp-panel-hpd received power status 0 and GET_HPD with one timing and one color mode"
    for probe seq tx rx in dcp-panel-timing 3 384 512 dcp-panel-modes 4 512 640; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation stop) == wait && $(dcp_observation dsi.panel.displayOn) == true ]]
        [[ $(dcp_observation afk.powerResult) == 0 && $(dcp_observation afk.hpd.connected) == true ]]
        [[ $(dcp_observation afk.hpd.timingCount) == 1 && $(dcp_observation afk.hpd.colorCount) == 1 ]]
        [[ $(dcp_observation afk.sequence) == $seq && $(dcp_observation afk.writeCursor) == $tx ]]
        [[ $(dcp_observation afkProgress.tx.reader) == $tx && $(dcp_observation afkProgress.tx.writer) == $tx ]]
        [[ $(dcp_observation afkProgress.rx.reader) == $rx && $(dcp_observation afkProgress.rx.writer) == $rx ]]
        [[ $(dcp_observation afk.readCursor) == $rx && $(dcp_observation receivedByAP.111.endpoint) == 35 ]]
        (( $(dcp_observation receivedByAP.111.data) == 0x0085018002000180 ))
        [[ $(dcp_observation syslog.records.81.message) == getTimingModesRequest ]]
        [[ $(dcp_observation afk.timing.valid) == 1 && $(dcp_observation afk.timing.fpsRaw) == 3932160 ]]
        [[ $(dcp_observation afk.timing.width) == 1080 && $(dcp_observation dsi.panel.columns) == 1080 ]]
        [[ $(dcp_observation afk.timing.height) == 2340 && $(dcp_observation dsi.panel.rows) == 2340 ]]
        [[ $(dcp_observation afk.timing.word4) == 0 && $(dcp_observation afk.timing.word5) == 0 ]]
        if [[ $probe == dcp-panel-timing ]]; then
            [[ $(dcp_observation afk.phase) == timingReply ]]
        else
            [[ $(dcp_observation afk.phase) == colorReply && $(dcp_observation receivedByAP.113.endpoint) == 35 ]]
            (( $(dcp_observation receivedByAP.113.data) == 0x0085020002800200 ))
            [[ $(dcp_observation syslog.records.82.message) == getColorModesRequest ]]
            [[ $(dcp_observation afk.color.valid) == 1 && $(dcp_observation afk.color.bpp) == 32 ]]
            [[ $(dcp_observation afk.color.eotf) == 1 && $(dcp_observation afk.color.colorimetry) == 1 ]]
            [[ $(dcp_observation afk.color.encoding) == 2 && $(dcp_observation afk.color.word5) == 4294967295 ]]
        fi
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        print "$probe received mode replies through sequence $seq"
    done
    for probe in dcp-panel-mode-limit dcp-panel-set-mode; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == settingMode && $(dcp_observation afk.powerResult) == 0 ]]
        [[ $(dcp_observation afk.sequence) == 5 && $(dcp_observation afkProgress.tx.writer) == 640 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 640 && $(dcp_observation afkProgress.rx.writer) == 640 ]]
        # The number of ASC accesses before SET_MODE varies. A short trace
        # can fit the entire exchange through the first pipe write in 1024.
        if [[ $probe == dcp-panel-mode-limit && $(dcp_observation stop) == iopLogLimit ]]; then
            [[ $(dcp_observation io) == 1024 && $(dcp_observation pendingIO.width) == 4 ]]
            reader=$(dcp_observation afkProgress.tx.reader)
            [[ $reader == 512 || $reader == 640 ]]
            # An EP2 log acknowledgement may be queued after DCP consumed
            # the EP35 SEND. Check each outstanding message at the cutoff.
            sent=$(dcp_observation sentByAP)
            consumed=$(dcp_observation receivedByIOP)
            (( sent - consumed == $(dcp_observation pendingForIOP) ))
            [[ $(dcp_observation sentByAP.115.endpoint) == 35 ]]
            (( $(dcp_observation sentByAP.115.data) == 0x00a2000000000000 ))
            if (( reader == 512 )); then
                (( consumed >= 115 && sent == 116 ))
            else
                (( consumed >= 116 ))
                for ((i = consumed; i < sent; i++)); do
                    [[ $(dcp_observation sentByAP.$i.endpoint) == 2 && $(dcp_observation receivedByAP.$((i-2)).endpoint) == 2 ]]
                    [[ $(dcp_observation sentByAP.$i.data) == $(dcp_observation receivedByAP.$((i-2)).data) ]]
                done
            fi
            print "$probe reached the ASC log limit with TX reader $reader and writer 640"
        else
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x230848024 ]]
            [[ $(dcp_observation afkProgress.tx.reader) == 640 && $(dcp_observation pendingForIOP) == 0 ]]
            [[ $(dcp_observation syslog.records.83.message) == setModeRequest ]]
            [[ $(dcp_observation syslog.records.91.message) == *"1080x2340@60 Hz DSC=NO VRR=NO link: 1" ]]
            [[ $(dcp_observation pipe.pending.window) == 1 && $(dcp_observation pipe.pending.reason) == unsupported ]]
            (( $(dcp_observation pipe.pending.offset) == 0x48024 && $(dcp_observation pipe.pending.width) == 4 ))
            (( $(dcp_observation pipe.pending.store) == 0x2000c000 ))
            print "$probe consumed SET_MODE and stopped on a new value for pipe window 1 +0x48024"
        fi
    done
    for probe step in dcp-mode-writes 4 dcp-mode-first 5 dcp-mode-dsi 6 dcp-mode-ready 6; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.powerResult) == 0 && $(dcp_observation afk.sequence) == 5 ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 640 && $(dcp_observation afkProgress.tx.writer) == 640 ]]
        [[ $(dcp_observation pipe.modeStep) == $step ]]
        (( $(dcp_observation pipe.log.204.value) == 0x2000c000 && $(dcp_observation pipe.log.207.value) == 0x20008000 ))
        (( $(dcp_observation pipe.log.205.value) == 0x51 && $(dcp_observation pipe.log.206.value) == 0x51 ))
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        if [[ $probe == dcp-mode-ready ]]; then
            (( $(dcp_observation displayTiming.limitMilliseconds) == 1000 ))
            (( $(dcp_observation displayTiming.waitAllowanceNanoseconds) == 0 && $(dcp_observation displayTiming.waitCreditNanoseconds) == 0 ))
            (( $(dcp_observation displayTiming.threadNanoseconds) > 0 && $(dcp_observation displayTiming.vcpuNanoseconds) > 0 ))
            [[ $(dcp_observation stop) == wait && $(dcp_observation afk.phase) == modeReply ]]
            [[ $(dcp_observation afk.modeResult) == 0 && $(dcp_observation afk.readCursor) == 704 ]]
            [[ $(dcp_observation afkProgress.rx.reader) == 704 && $(dcp_observation afkProgress.rx.writer) == 704 ]]
            [[ $(dcp_observation receivedByAP.125.endpoint) == 35 && $(dcp_observation dsi.log) == 507 ]]
            (( $(dcp_observation receivedByAP.125.data) == 0x0085028002c00280 ))
            (( $(dcp_observation dsi.log.505.value) == 0x14b815 && $(dcp_observation dsi.log.506.value) == 0x15 ))
            [[ $(dcp_observation dsi.log.505.write) == true && $(dcp_observation dsi.log.506.write) == false ]]
            print "$probe received SET_MODE status 0 after $(dcp_observation observedSVCs) SVCs"
        else
            [[ $(dcp_observation afk.phase) == settingMode && $(dcp_observation dsi.log) == 505 ]]
            [[ $(dcp_observation afkProgress.rx.reader) == 640 && $(dcp_observation afkProgress.rx.writer) == 640 ]]
            if [[ $probe == dcp-mode-dsi ]]; then
                [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x23100006c ]]
                (( $(dcp_observation dsi.pending.store) == 0x14b815 ))
            else
                [[ $(dcp_observation stop) == memoryRead && $(dcp_observation pipe.pending.window) == 0 ]]
                (( $(dcp_observation pipe.pending.offset) == (step == 4 ? 0x489b8 : 0x4803c) ))
            fi
            print "$probe reached $(dcp_observation accessIPA) with SET_MODE pending"
        fi
    done
    result=$("$lab" dcp-swap-begin "$inputs")
    [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
    [[ $(dcp_observation stop) == wait && $(dcp_observation afk.phase) == swapBegun ]]
    [[ $(dcp_observation afk.powerResult) == 0 && $(dcp_observation afk.modeResult) == 0 ]]
    [[ $(dcp_observation afk.sequence) == 6 && $(dcp_observation afk.swapID) == 1 ]]
    [[ $(dcp_observation afkProgress.tx.reader) == 768 && $(dcp_observation afkProgress.tx.writer) == 768 ]]
    [[ $(dcp_observation afkProgress.rx.reader) == 832 && $(dcp_observation afkProgress.rx.writer) == 832 ]]
    [[ $(dcp_observation receivedByAP.126.endpoint) == 35 && $(dcp_observation afk.readCursor) == 832 ]]
    (( $(dcp_observation receivedByAP.126.data) == 0x008502c0034002c0 ))
    [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
    print "dcp-swap-begin received swap ID 1 after SET_MODE"
    for probe seq tx in dcp-swap-layer 7 1088 dcp-swap-end 8 1216; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.layerResult) == 0 && $(dcp_observation afk.swapID) == 1 ]]
        [[ $(dcp_observation afk.sequence) == $seq && $(dcp_observation afk.layer.surface.format) == bgra8 ]]
        [[ $(dcp_observation afk.layer.surface.width) == 1080 && $(dcp_observation afk.layer.surface.height) == 2340 ]]
        [[ $(dcp_observation afk.layer.surface.stride) == 4352 && $(dcp_observation afk.layer.mappedBytes) == 10190848 ]]
        (( $(dcp_observation afk.layer.surface.address) == $(dcp_observation service.reportBase) + $(dcp_observation service.mappedSize) ))
        [[ $(dcp_observation afkProgress.tx.reader) == $tx && $(dcp_observation afkProgress.tx.writer) == $tx ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 896 && $(dcp_observation afkProgress.rx.writer) == 896 ]]
        [[ $(dcp_observation receivedByAP.127.endpoint) == 35 && $(dcp_observation afk.readCursor) == 896 ]]
        (( $(dcp_observation receivedByAP.127.data) == 0x0085034003800340 ))
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        if [[ $probe == dcp-swap-layer ]]; then
            [[ $(dcp_observation stop) == wait && $(dcp_observation afk.phase) == layerReply ]]
            print "$probe received status 0 for layer 0 of swap 1"
        else
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation afk.phase) == endingSwap ]]
            [[ $(dcp_observation accessIPA) == 0x23b060000 && $(dcp_observation performance.selection) == 1 ]]
            [[ $(dcp_observation performance.pending.width) == 4 && $(dcp_observation performance.pending.store) == 3 ]]
            print "$probe consumed SWAP_END and requested PMGR selection 3"
        fi
    done
    for probe in dcp-swap-select dcp-swap-notify dcp-plane dcp-plane-low dcp-plane-high dcp-plane-pitch; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation afk.phase) == endingSwap ]]
        [[ $(dcp_observation afk.layerResult) == 0 && $(dcp_observation afk.sequence) == 8 ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 1216 && $(dcp_observation afkProgress.tx.writer) == 1216 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 896 && $(dcp_observation afkProgress.rx.writer) == 896 ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        [[ $(dcp_observation performance.selection) == 3 ]]
        (( $(dcp_observation performance.notification) == 1 << 61 ))
        if [[ $probe == dcp-swap-select ]]; then
            [[ $(dcp_observation accessIPA) == 0x23b3d0568 && $(dcp_observation performance.pending.width) == 8 ]]
            (( $(dcp_observation performance.pending.store) == (1 << 61 | 2) ))
            print "$probe stopped at the second performance notification"
            continue
        fi
        (( $(dcp_observation performance.swapNotification) == (1 << 61 | 2) ))
        [[ $(dcp_observation pipe.pending.window) == 0 && $(dcp_observation pipe.pending.width) == 4 ]]
        if [[ $probe == dcp-swap-notify ]]; then
            [[ $(dcp_observation accessIPA) == 0x230050238 && $(dcp_observation pipe.pending.store) == 4 ]]
            print "$probe reached the first plane write"
            continue
        fi
        gap=0
        pitch=4352
        [[ $probe == dcp-plane-low ]] && gap=0x40000
        [[ $probe == dcp-plane-high ]] && gap=0x100000000
        [[ $probe == dcp-plane-pitch ]] && pitch=4416
        address=$(dcp_observation afk.layer.surface.address)
        (( address == $(dcp_observation service.reportBase) + $(dcp_observation service.mappedSize) + gap ))
        [[ $(dcp_observation afk.layer.surface.stride) == $pitch && $(dcp_observation pipe.plane.stride) == $pitch ]]
        [[ $(dcp_observation pipe.plane.writes) == 35 && $(dcp_observation pipe.log) == 247 ]]
        [[ $(dcp_observation pipe.plane.width) == 1080 && $(dcp_observation pipe.plane.height) == 2340 ]]
        [[ $(dcp_observation pipe.plane.firstAddress) == $address && $(dcp_observation pipe.plane.secondAddress) == $address ]]
        [[ $(dcp_observation accessIPA) == 0x230057700 && $(dcp_observation pipe.pending.store) == 0 ]]
        print "$probe recovered two matching layer addresses, 1080x2340 and stride $pitch"
    done
    for probe in dcp-swap-tables dcp-swap-ltm; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == endingSwap && $(dcp_observation afk.sequence) == 8 ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 1216 && $(dcp_observation afkProgress.tx.writer) == 1216 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 896 && $(dcp_observation afkProgress.rx.writer) == 896 ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        [[ $(dcp_observation pipe.plane.writes) == 35 && $(dcp_observation pipe.log) == 247 ]]
        [[ $(dcp_observation pipe.pending.reason) == unsupported && $(dcp_observation pipe.pending.width) == 4 ]]
        (( $(dcp_observation pipe.swapTables.runs.0.start) == 0x57700 && $(dcp_observation pipe.swapTables.runs.0.end) == 0x57ffc ))
        (( $(dcp_observation pipe.swapTables.runs.41.window) == 1 && $(dcp_observation pipe.swapTables.runs.41.lastValue) == 0x20008000 ))
        if [[ $probe == dcp-swap-tables ]]; then
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x2308a0200 ]]
            [[ $(dcp_observation pipe.swapTables.writes) == 12967 && $(dcp_observation pipe.swapTables.runs) == 48 ]]
            [[ $(dcp_observation pipe.swapTables.postIndexed) == 0 && $(dcp_observation pipe.pending.window) == 1 ]]
            (( $(dcp_observation pipe.pending.store) == 0xfa079500 ))
            print "$probe stopped before the first post-indexed table store"
        else
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x230088004 ]]
            [[ $(dcp_observation pipe.swapTables.writes) == 41355 && $(dcp_observation pipe.swapTables.runs) == 70 ]]
            [[ $(dcp_observation pipe.swapTables.postIndexed) == 4096 && $(dcp_observation pipe.pending.window) == 0 ]]
            (( $(dcp_observation pipe.swapTables.runs.48.start) == 0xa0200 && $(dcp_observation pipe.swapTables.runs.48.end) == 0xa41fc ))
            (( $(dcp_observation pipe.swapTables.runs.48.firstValue) == 0xfa079500 && $(dcp_observation pipe.swapTables.runs.48.lastValue) == 0 ))
            for slot size region in 59 0x8c58 IMem 60 0xede4 DMem; do
                [[ $(dcp_observation pipe.swapTables.runs.$slot.window) == 1 ]]
                (( $(dcp_observation pipe.swapTables.runs.$slot.end) + 4 - $(dcp_observation pipe.swapTables.runs.$slot.start) == size ))
                [[ $(dcp_observation syslog.records.$((slot+37)).message) == "IOMFB: load LTM M3 $region : size $size" ]]
            done
            (( $(dcp_observation pipe.swapTables.runs.67.start) == 0x46044 && $(dcp_observation pipe.swapTables.runs.67.firstValue) == 0x1120210 ))
            print "$probe observed window 1 LTM M3 lengths and stopped on a window 0 read"
        fi
    done
    for probe in dcp-swap-first dcp-swap-writes dcp-swap-return dcp-swap-pending; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == endingSwap && $(dcp_observation afk.sequence) == 8 ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 1216 && $(dcp_observation afkProgress.tx.writer) == 1216 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 896 && $(dcp_observation pendingForIOP) == 0 ]]
        if [[ $probe != dcp-swap-pending ]]; then
            [[ $(dcp_observation afkProgress.rx.writer) == 896 && $(dcp_observation toAP) == 0 ]]
        fi
        [[ $(dcp_observation pipe.swapTables.runs.70.kind) == zero && $(dcp_observation pipe.swapTables.runs.70.window) == 0 ]]
        (( $(dcp_observation pipe.swapTables.runs.70.start) == 0x88004 && $(dcp_observation pipe.swapTables.runs.71.firstValue) == 1 ))
        if [[ $probe == dcp-swap-first ]]; then
            [[ $(dcp_observation stop) == memoryRead && $(dcp_observation accessIPA) == 0x23000c258 ]]
            [[ $(dcp_observation pipe.swapTables.zeroInputs) == 1 && $(dcp_observation pipe.swapTables.writes) == 41922 ]]
            [[ $(dcp_observation pipe.swapTables.runs) == 75 && $(dcp_observation pipe.pending.window) == 0 ]]
            print "$probe stopped at window 0 +0xc258 after the first zero input"
            continue
        fi
        [[ $(dcp_observation pipe.swapTables.zeroInputs) == 2 && $(dcp_observation pipe.swapTables.writes) == 46037 ]]
        [[ $(dcp_observation pipe.swapTables.postIndexed) == 8192 && $(dcp_observation pipe.swapTables.runs) == 83 ]]
        [[ $(dcp_observation pipe.swapTables.runs.75.kind) == zero && $(dcp_observation pipe.swapTables.runs.75.window) == 0 ]]
        (( $(dcp_observation pipe.swapTables.runs.75.start) == 0xc258 && $(dcp_observation pipe.swapTables.runs.76.start) == 0xc258 ))
        (( $(dcp_observation pipe.swapTables.runs.76.window) == 1 && $(dcp_observation pipe.swapTables.runs.76.firstValue) == 0x10000 ))
        [[ $(dcp_observation pipe.swapTables.runs.79.kind) == postIndex && $(dcp_observation pipe.swapTables.runs.79.window) == 1 ]]
        (( $(dcp_observation pipe.swapTables.runs.79.start) == 0xf4200 && $(dcp_observation pipe.swapTables.runs.79.end) == 0xf81fc ))
        (( $(dcp_observation pipe.swapTables.runs.82.start) == 0x4602c && $(dcp_observation pipe.swapTables.runs.82.lastValue) == 0x1100 ))
        (( $(dcp_observation performance.swapNotification) == (1 << 61 | 2) ))
        if [[ $probe == dcp-swap-writes ]]; then
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x23b060000 ]]
            [[ $(dcp_observation performance.selection) == 3 && $(dcp_observation performance.pending.store) == 1 ]]
            print "$probe reached PMGR selection 1 after 46037 table stores"
        elif [[ $probe == dcp-swap-return ]]; then
            [[ $(dcp_observation stop) == memoryWrite && $(dcp_observation accessIPA) == 0x23b3d0568 ]]
            [[ $(dcp_observation performance.selection) == 1 && $(dcp_observation performance.pending.width) == 8 ]]
            (( $(dcp_observation performance.pending.store) == 1 << 61 ))
            print "$probe stopped before the third PTD notification"
        else
            [[ $(dcp_observation stop) == wait && $(dcp_observation performance.selection) == 1 ]]
            (( $(dcp_observation performance.returnNotification) == 1 << 61 ))
            [[ $(dcp_observation afkProgress.rx.writer) == 960 && $(dcp_observation toAP) == 1 ]]
            [[ $(dcp_observation toAP.0.endpoint) == 35 && $(dcp_observation afk.readCursor) == 896 ]]
            (( $(dcp_observation toAP.0.data) == 0x0085038003c00380 ))
            print "$probe left the endpoint 35 message and RX 896..960 pending"
        fi
    done
    for probe rect in dcp-swap-status 1080 dcp-swap-crop 1024; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == wait && $(dcp_observation afk.phase) == endReply ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.powerResult) == 0 && $(dcp_observation afk.modeResult) == 0 ]]
        [[ $(dcp_observation afk.layerResult) == 0 && $(dcp_observation afk.endResult) == 0 ]]
        [[ $(dcp_observation afk.sequence) == 8 && $(dcp_observation afk.swapID) == 1 ]]
        [[ $(dcp_observation afk.layer.surface.width) == 1080 && $(dcp_observation afk.layer.rectangleWidth) == $rect ]]
        [[ $(dcp_observation afk.endFields.word4) == 1080 && $(dcp_observation afk.endFields.word36) == $rect ]]
        [[ $(dcp_observation pipe.plane.width) == $rect && $(dcp_observation pipe.plane.height) == 2340 ]]
        [[ $(dcp_observation pipe.swapTables.writes) == 46037 && $(dcp_observation pipe.swapTables.zeroInputs) == 2 ]]
        (( $(dcp_observation performance.returnNotification) == 1 << 61 ))
        [[ $(dcp_observation afkProgress.tx.reader) == 1216 && $(dcp_observation afkProgress.tx.writer) == 1216 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 960 && $(dcp_observation afkProgress.rx.writer) == 960 ]]
        [[ $(dcp_observation afk.readCursor) == 960 && $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        last=$(( $(dcp_observation receivedByAP) - 1 ))
        [[ $(dcp_observation receivedByAP.$last.endpoint) == 35 ]]
        (( $(dcp_observation receivedByAP.$last.data) == 0x0085038003c00380 ))
        print "$probe received SWAP_END status 0 for a $rect x 2340 rectangle"
    done
    for probe seq phase tx rx in \
        dcp-second-begin 9 swapBegun 1344 1088 dcp-second-layer 10 layerReply 1664 1152 \
        dcp-second-same 11 endReply 1792 1216 dcp-second-new 11 endReply 1792 1216 \
        dcp-second-timer 11 endReply 1792 1216 dcp-display-zero 11 endReply 1792 1216; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == wait && $(dcp_observation afk.phase) == $phase ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        swap_id=$(dcp_observation afk.swapID)
        [[ $(dcp_observation afk.sequence) == $seq ]]
        if [[ $probe == dcp-display-zero ]]; then
            [[ $(dcp_observation pipe.displayIRQ.input) == zero && $(dcp_observation pipe.displayIRQ.pending) == false ]]
            [[ $(dcp_observation pipe.displayIRQ.log) == 5 && $(dcp_observation pipe.displayIRQ.log.0.value) == 0 ]]
            (( $(dcp_observation pipe.displayIRQ.log.4.offset) == 0x121f88 ))
        fi
        if [[ $probe == dcp-second-timer ]]; then
            before=$(dcp_observation timerDelivery.swapStarts.0)
            between=$(dcp_observation timerDelivery.swapStarts.1)
            claims=$(dcp_observation timerDelivery.claims)
            (( before > 0 && between == before + 3 && claims == between + 3 ))
            (( $(dcp_observation timerDelivery.disables) == claims && $(dcp_observation timerDelivery.budget) == claims ))
            [[ $swap_id == 3 ]]
        else
            [[ $swap_id == 2 ]]
        fi
        [[ $(dcp_observation afk.previousSwap.id) == 1 && $(dcp_observation afk.previousSwap.fields.word36) == 1080 ]]
        [[ $(dcp_observation afkProgress.tx.reader) == $tx && $(dcp_observation afkProgress.tx.writer) == $tx ]]
        [[ $(dcp_observation afkProgress.rx.reader) == $rx && $(dcp_observation afkProgress.rx.writer) == $rx ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        first=$(dcp_observation afk.previousSwap.layer.surface.address)
        [[ $(dcp_observation pipe.plane.firstAddress) == $first && $(dcp_observation pipe.plane.secondAddress) == $first ]]
        [[ $(dcp_observation pipe.plane.writes) == 35 && $(dcp_observation pipe.swapTables.writes) == 46037 ]]
        [[ $(dcp_observation pipe.swapTables.runs) == 83 && $(dcp_observation pipe.log) == 247 ]]
        if (( seq >= 10 )); then
            address=$(dcp_observation afk.layer.surface.address)
            if [[ $probe == dcp-second-same ]]; then
                [[ $address == $first ]]
            else
                (( address == first + $(dcp_observation afk.previousSwap.layer.mappedBytes) ))
            fi
            [[ $(dcp_observation afk.layerResult) == 0 ]]
        fi
        if (( seq == 11 )); then
            [[ $(dcp_observation afk.endFields.word4) == 1 && $(dcp_observation afk.endFields.word36) == 0 ]]
            [[ $(dcp_observation afk.endResult) == 0 ]]
            last=$(( $(dcp_observation receivedByAP) - 1 ))
            (( $(dcp_observation receivedByAP.$last.data) == 0x0085048004c00480 ))
        fi
        print "$probe reached $phase on swap ID $swap_id with only the first plane programmed"
    done
    for input bits stop address in \
        irq 0 memoryRead 0x230045860 bit3 8 memoryRead 0x230046034 bit10 0x400 memoryRead 0x230045004 \
        bit11 0x800 memoryWrite 0x231080014 bit20 0x100000 memoryRead 0x230046154 \
        bit30 0x40000000 memoryWrite 0x231080014 bit31 0x80000000 memoryWrite 0x231080014; do
        probe=dcp-display-$input
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == $stop && $(dcp_observation accessIPA) == $address ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == endReply && $(dcp_observation afk.sequence) == 8 ]]
        [[ $(dcp_observation afk.swapID) == 1 && $(dcp_observation afk.endResult) == 0 ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 1216 && $(dcp_observation afkProgress.rx.writer) == 960 ]]
        [[ $(dcp_observation pipe.plane.writes) == 35 && $(dcp_observation pipe.swapTables.writes) == 46037 ]]
        [[ $(dcp_observation pipe.displayIRQ.pending) == false ]]
        (( $(dcp_observation pipe.displayIRQ.mask) == 0xc0100c08 ))
        if [[ $input == irq ]]; then
            [[ $(dcp_observation pipe.displayIRQ.input) == unanswered && $(dcp_observation pipe.displayIRQ.log) == 0 ]]
        else
            [[ $(dcp_observation pipe.displayIRQ.input) == $input && $(dcp_observation pipe.displayIRQ.log) == 7 ]]
            (( $(dcp_observation pipe.displayIRQ.log.0.value) == bits && $(dcp_observation pipe.displayIRQ.log.5.value) == bits ))
            [[ $(dcp_observation pipe.displayIRQ.log.5.write) == true && $(dcp_observation pipe.displayIRQ.log.5.window) == 1 ]]
            (( $(dcp_observation pipe.displayIRQ.log.5.offset) == 0x45860 && $(dcp_observation pipe.displayIRQ.log.6.offset) == 0x46384 ))
        fi
        if [[ $stop == memoryWrite ]]; then
            [[ $(dcp_observation dsi.pending.store) == 0 && $(dcp_observation dsi.pending.width) == 4 ]]
        else
            [[ $(dcp_observation pipe.pending.window) == 0 && $(dcp_observation pipe.pending.width) == 4 ]]
        fi
        print "$probe claimed local line 2 and stopped at $stop $address"
    done
    for step stop address in dsi memoryWrite 0x23100006c request memoryWrite 0x23b060000 \
        plane memoryWrite 0x230050184 tables memoryRead 0x23000c258 returned memoryWrite 0x231000070 \
        same wait none new wait none; do
        probe=dcp-display-$step
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == $stop ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation pipe.displayIRQ.log) == 8 && $(dcp_observation pipe.displayIRQ.log.0.value) == 1024 ]]
        (( $(dcp_observation pipe.displayIRQ.log.7.offset) == 0x45004 && $(dcp_observation pipe.displayIRQ.log.7.value) == 0 ))
        [[ $(dcp_observation pipe.plane.writes) == 35 && $(dcp_observation pipe.swapTables.writes) == 46037 ]]
        if [[ $stop != wait ]]; then
            [[ $(dcp_observation accessIPA) == $address && $(dcp_observation pipe.displayIRQ.step) == $step ]]
            print "$probe stopped at $stop $address"
        fi
        if [[ $step == dsi ]]; then
            [[ $(dcp_observation afk.sequence) == 8 && $(dcp_observation afk.endResult) == 0 ]]
            (( $(dcp_observation dsi.pending.store) == 0x205315 ))
            continue
        fi
        [[ $(dcp_observation afk.sequence) == 11 && $(dcp_observation afk.swapID) == 2 ]]
        [[ $(dcp_observation afkProgress.tx.reader) == 1792 && $(dcp_observation afkProgress.tx.writer) == 1792 ]]
        [[ $(dcp_observation afk.previousSwap.id) == 1 && $(dcp_observation afk.previousSwap.fields.word36) == 1080 ]]
        if [[ $stop != wait ]]; then
            [[ $(dcp_observation afk.phase) == endingSwap && $(dcp_observation afkProgress.rx.reader) == 1152 ]]
            [[ $(dcp_observation dsi.panel.swapCommand) == issued ]]
        fi
        if [[ $step == request ]]; then
            [[ $(dcp_observation performance.pending.store) == 3 && $(dcp_observation performance.selection) == 1 ]]
            continue
        fi
        first=$(dcp_observation afk.previousSwap.layer.surface.address)
        second=$(dcp_observation afk.layer.surface.address)
        [[ $(dcp_observation pipe.plane.firstAddress) == $first && $(dcp_observation pipe.plane.secondAddress) == $first ]]
        [[ $(dcp_observation pipe.secondPlane.firstAddress) == $second && $(dcp_observation pipe.secondPlane.secondAddress) == $second ]]
        if [[ $step == same ]]; then
            [[ $first == $second ]]
        else
            (( second == first + $(dcp_observation afk.previousSwap.layer.mappedBytes) ))
        fi
        [[ $(dcp_observation pipe.secondPlane.writes) == 34 && $(dcp_observation pipe.log) == 281 ]]
        [[ $(dcp_observation pipe.secondPlane.width) == 1080 && $(dcp_observation pipe.secondPlane.height) == 2340 ]]
        [[ $(dcp_observation pipe.secondPlane.stride) == 4352 ]]
        [[ $(dcp_observation performance.previous.swapNotification) == $(dcp_observation performance.swapNotification) ]]
        if [[ $step == plane ]]; then
            [[ $(dcp_observation pipe.pending.store) == 16 && $(dcp_observation performance.selection) == 3 ]]
            continue
        fi
        [[ $(dcp_observation pipe.secondTables.postIndexed) == 0 ]]
        if [[ $step == tables ]]; then
            [[ $(dcp_observation pipe.secondTables.writes) == 128 && $(dcp_observation pipe.secondTables.zeroInputs) == 0 ]]
            [[ $(dcp_observation pipe.secondTables.runs) == 26 && $(dcp_observation performance.selection) == 3 ]]
            continue
        fi
        [[ $(dcp_observation pipe.secondTables.writes) == 131 && $(dcp_observation pipe.secondTables.zeroInputs) == 1 ]]
        [[ $(dcp_observation pipe.secondTables.runs) == 30 && $(dcp_observation performance.selection) == 1 ]]
        [[ $(dcp_observation performance.previous.returnNotification) == $(dcp_observation performance.returnNotification) ]]
        [[ $(dcp_observation afkProgress.rx.writer) == 1216 ]]
        if [[ $step == returned ]]; then
            [[ $(dcp_observation toAP) == 1 && $(dcp_observation toAP.0.endpoint) == 35 ]]
            (( $(dcp_observation dsi.pending.store) == 0x1f951 ))
            continue
        fi
        [[ $(dcp_observation dsi.panel.swapCommand) == sent && $(dcp_observation dsi.full) == false ]]
        [[ $(dcp_observation afk.phase) == endReply && $(dcp_observation afk.endResult) == 0 ]]
        [[ $(dcp_observation afk.endFields.word4) == 0 && $(dcp_observation afk.endFields.word36) == 0 ]]
        [[ $(dcp_observation afkProgress.rx.reader) == 1216 && $(dcp_observation toAP) == 0 && $(dcp_observation pendingForIOP) == 0 ]]
        print "$probe programmed both plane pairs at $first then $second with two successful SWAP_END replies"
    done

    for probe count programmed in dcp-display-third 3 2 dcp-display-third-zero 3 2 \
            dcp-display-third-irq 3 3 dcp-display-cycle 8 8 dcp-display-stream 64 64; do
        result=$("$lab" "$probe" "$inputs")
        [[ $(dcp_observation stop) == wait && $(dcp_observation syndrome) == 0x7e00000 ]]
        [[ $(dcp_observation wait.irqMasked) == true && $(dcp_observation wait.fiqMasked) == true ]]
        [[ $(dcp_observation changedTextPages) == 0 && $(dcp_observation logPaddingChanged) == false ]]
        [[ $(dcp_observation afk.phase) == endReply && $(dcp_observation afk.endResult) == 0 ]]
        [[ $(dcp_observation afk.layerResult) == 0 && $(dcp_observation afk.endFields.word36) == 0 ]]
        [[ $(dcp_observation pendingForIOP) == 0 && $(dcp_observation toAP) == 0 ]]
        (( $(dcp_observation afk.swapID) == count && $(dcp_observation afk.sequence) == 5 + 3 * count ))
        (( $(dcp_observation afk.previousSwap.id) == count - 1 && $(dcp_observation afk.earlierSwaps) == count - 2 ))
        if [[ $probe == dcp-display-cycle ]]; then
            (( $(dcp_observation displayTiming.limitMilliseconds) == 1000 ))
            (( $(dcp_observation displayTiming.waitAllowanceNanoseconds) == 0 && $(dcp_observation displayTiming.waitCreditNanoseconds) == 0 ))
            (( $(dcp_observation displayTiming.layerAllowanceNanoseconds) == 0 && $(dcp_observation displayTiming.creditedNanoseconds) == 0 ))
            (( $(dcp_observation displayTiming.layerNanoseconds) == count ))
            (( $(dcp_observation displayTiming.elapsedNanoseconds) > $(dcp_observation displayTiming.totalLayerNanoseconds) ))
        fi
        tx=$(( 1792 + 576 * (count - 2) ))
        rx=$(( 1216 + 256 * (count - 2) ))
        if [[ $probe == dcp-display-stream ]]; then
            [[ $(dcp_observation afk.txWraps) == 2 && $(dcp_observation afk.rxWraps) == 1 ]]
            for side index sequence from to in tx 0 86 16064 0 tx 1 171 16128 128 rx 0 186 16064 0; do
                wrap=afk.${side}Wraps.$index
                [[ $(dcp_observation $wrap.sequence) == "$sequence" ]]
                [[ $(dcp_observation $wrap.from) == "$from" && $(dcp_observation $wrap.to) == "$to" ]]
            done
            tx=5184
            rx=896
        else
            [[ $(dcp_observation afk.txWraps) == 0 && $(dcp_observation afk.rxWraps) == 0 ]]
        fi
        for cursor in reader writer; do
            (( $(dcp_observation afkProgress.tx.$cursor) == tx ))
            (( $(dcp_observation afkProgress.rx.$cursor) == rx ))
        done
        first=$(dcp_observation afk.earlierSwaps.0.layer.surface.address)
        second=$(( first + $(dcp_observation afk.earlierSwaps.0.layer.mappedBytes) ))
        (( $(dcp_observation pipe.plane.firstAddress) == first && $(dcp_observation pipe.plane.secondAddress) == first ))
        (( $(dcp_observation pipe.secondPlane.firstAddress) == second && $(dcp_observation pipe.secondPlane.secondAddress) == second ))
        (( $(dcp_observation afk.layer.surface.address) == (count % 2 ? first : second) ))
        [[ $(dcp_observation pipe.swapTables.writes) == 46037 && $(dcp_observation pipe.secondTables.writes) == 131 ]]
        [[ $(dcp_observation dsi.panel.swapCommand) == sent && $(dcp_observation dsi.full) == false ]]
        [[ $(dcp_observation performance.selection) == 1 ]]
        (( $(dcp_observation performance.earlier) == programmed - 2 ))
        if (( programmed == 2 )); then
            [[ $(dcp_observation afk.beginWord4) == 0 && $(dcp_observation afk.layerWord4) == 0 ]]
            [[ $(dcp_observation afk.endFields.word4) == 1 && $(dcp_observation pipe.log) == 281 ]]
            if [[ $probe == dcp-display-third-zero ]]; then
                [[ $(dcp_observation pipe.updates) == 1 && $(dcp_observation pipe.updates.0.irq.log) == 5 ]]
                [[ $(dcp_observation pipe.updates.0.irq.input) == zero ]]
                if dcp_observation pipe.updates.0.plane >/dev/null 2>&1; then exit 1; fi
            else
                [[ $(dcp_observation pipe.updates) == 0 ]]
            fi
        else
            (( $(dcp_observation pipe.updates) == count - 2 && $(dcp_observation pipe.log) == 281 + 34 * (count - 2) ))
            [[ $(dcp_observation afk.beginWord4) == 256 && $(dcp_observation afk.layerWord4) == 256 ]]
            [[ $(dcp_observation afk.endFields.word4) == 256 ]]
            # Limit repeated plutil parsing to the two arrays checked below.
            updates=$(print -r -- "$result" | plutil -extract pipe.updates json -o - -)
            earlier=$(print -r -- "$result" | plutil -extract afk.earlierSwaps json -o - -)
            result="{\"pipe\":{\"updates\":$updates},\"afk\":{\"earlierSwaps\":$earlier}}"
            for ((i = 0; i < count - 2; i++)); do
                entry=pipe.updates.$i
                (( $(dcp_observation afk.earlierSwaps.$i.id) == i + 1 ))
                address=$(( i % 2 ? second : first ))
                (( $(dcp_observation afk.earlierSwaps.$i.layer.surface.address) == address ))
                [[ $(dcp_observation $entry.irq.input) == bit10 && $(dcp_observation $entry.irq.log) == 8 ]]
                [[ $(dcp_observation $entry.irq.pending) == false && $(dcp_observation $entry.plane.writes) == 34 ]]
                (( $(dcp_observation $entry.plane.firstAddress) == address && $(dcp_observation $entry.plane.secondAddress) == address ))
                [[ $(dcp_observation $entry.tables.writes) == 25 && $(dcp_observation $entry.tables.runs) == 20 ]]
                [[ $(dcp_observation $entry.tables.zeroInputs) == 1 && $(dcp_observation $entry.tables.postIndexed) == 0 ]]
            done
        fi
        print "$probe completed $count boot swaps with $programmed plane programming sequences"
    done

    for probe in dcp-display-stream dcp-display-hpd dcp-display-modes dcp-display-resume \
            dcp-display-off dcp-display-off-timer dcp-display-off-zero dcp-display-off-irq \
            dcp-display-off-read dcp-display-off-controls dcp-display-off-status dcp-display-off-dsi \
            dcp-display-off-mode dcp-display-off-masks dcp-display-off-bank-zero dcp-display-off-bank-idle \
            dcp-display-off-bank-timer dcp-display-off-bank-echo dcp-display-off-bank-prior dcp-display-off-bank-control \
            dcp-display-off-bank-writes dcp-display-off-m3-zero dcp-display-off-m3-echo dcp-display-off-m3-cycle \
            dcp-display-off-table-first dcp-display-off-table-last dcp-display-off-table-zero \
            dcp-display-off-tail-zero dcp-display-off-link dcp-display-off-link-timer dcp-display-off-sleep \
            dcp-display-off-ports dcp-display-off-av dcp-display-off-av-reset dcp-display-off-av-pulse \
            dcp-display-off-av-cycle dcp-display-off-av-wait dcp-display-off-gp13 \
            dcp-display-off-gp13-zero dcp-display-off-gp13-one dcp-display-off-gp12-zero dcp-display-off-gp12-one \
            dcp-display-off-select dcp-display-off-notify dcp-display-off-reply \
            dcp-display-off-hpd-pending dcp-display-off-hpd dcp-display-off-on dcp-display-off-on-pmgr \
            dcp-display-off-on-select dcp-display-off-on-notify dcp-display-off-on-read dcp-display-off-on-writes \
            dcp-display-off-on-restore dcp-display-off-on-swap dcp-display-off-on-program dcp-display-off-on-size \
            dcp-display-off-on-acd38 dcp-display-off-on-acd7c dcp-display-off-on-tables dcp-display-off-on-power \
            dcp-display-off-on-held dcp-display-off-on-clear dcp-display-off-on-zero dcp-display-off-on-eight \
            dcp-display-off-on-timing dcp-display-off-on-gp13 dcp-display-off-on-gp13-zero \
            dcp-display-off-on-gp13-one dcp-display-off-on-reply dcp-display-off-on-hpd-pending \
            dcp-display-off-on-hpd dcp-display-off-on-timings-pending dcp-display-off-on-colors-pending \
            dcp-display-off-on-modes dcp-display-off-on-set dcp-display-off-on-dsi-zero dcp-display-off-on-gp12 \
            dcp-display-off-on-gp12-zero dcp-display-off-on-gp12-one dcp-display-off-on-next-gp13 \
            dcp-display-off-on-next-gp13-zero dcp-display-off-on-next-gp13-one dcp-display-off-on-panel-setup \
            dcp-display-off-on-panel-command dcp-display-off-on-panel-bounds dcp-display-off-on-panel-on \
            dcp-display-off-on-mode-writes dcp-display-off-on-mode-first dcp-display-off-on-mode-pending \
            dcp-display-off-on-mode-reply; do
        for count in 1 1025; do
            if "$lab" "$probe" "$inputs" "$count" >/dev/null 2>&1; then
                print -u2 "Unexpected $probe length $count"
                exit 1
            fi
        done
    done
    if "$lab" dcp-display-resume "$inputs" 2 >/dev/null 2>&1; then
        print -u2 "Expected another swap after the first two"
        exit 1
    fi
    check_dcp_stream() {
        local probe=$1 count=$2 tx=$3 rx=$4 cursor
        result=$("$lab" "$probe" "$inputs" "$count")
        [[ $(dcp_observation stop) == wait && $(dcp_observation changedTextPages) == 0 ]]
        [[ $(dcp_observation logPaddingChanged) == false && $(dcp_observation pendingForIOP) == 0 ]]
        [[ $(dcp_observation toAP) == 0 && $(dcp_observation afk.endResult) == 0 ]]
        (( $(dcp_observation pipe.updates) == count - 2 ))
        for cursor in reader writer; do
            (( $(dcp_observation afkProgress.tx.$cursor) == tx && $(dcp_observation afkProgress.rx.$cursor) == rx ))
        done
        if [[ $probe == dcp-display-off* ]]; then
            local records=$(dcp_observation syslog.records)
            [[ $(dcp_observation "syslog.records.$((records - 1)).message") == setPowerRequest ]]
            [[ $(dcp_observation timerDelivery.budget) == 16 && $(dcp_observation physicalTimerControl) == 1 ]]
            (( $(dcp_observation timerDelivery.claims) == $(dcp_observation timerDelivery.disables) ))
            if [[ $probe == dcp-display-off-timer ]]; then
                [[ $(dcp_observation timerDelivery.claims) == 16 ]]
            else
                (( $(dcp_observation timerDelivery.claims) > 0 && $(dcp_observation timerDelivery.claims) < 16 ))
            fi
        fi
        result=$(print -r -- "$result" | plutil -extract afk json -o - -)
        [[ $(dcp_observation layerResult) == 0 ]]
        (( $(dcp_observation series) == count && $(dcp_observation swapID) == count ))
    }
    # Sequence 256 is SWAP_SET_LAYER on swap 84. At 260 swaps the
    # firmware has also published a repeated header on the RX ring.
    for count tx rx in 83 16128 5760 84 576 6016 85 1152 6272 260 5184 2560; do
        check_dcp_stream dcp-display-stream "$count" "$tx" "$rx"
        [[ $(dcp_observation phase) == endReply ]]
        (( $(dcp_observation sequence) == 5 + 3 * count ))
        if (( count == 260 )); then
            [[ $(dcp_observation rxWraps) == 4 && $(dcp_observation txWraps) == 9 ]]
            [[ $(dcp_observation rxWraps.3.sequence) == 756 ]]
            [[ $(dcp_observation rxWraps.3.from) == 16128 && $(dcp_observation rxWraps.3.to) == 128 ]]
        fi
        print "DCP completed $count swaps at sequence $((5 + 3 * count)), TX $tx and RX $rx"
    done
    # A final GET_HPD adds a 128-byte request and reply. After 83
    # swaps only 64 bytes remain at the end of the TX ring.
    for count tx rx pair in 2 1920 1344 0 3 2496 1600 1080 8 5376 2880 1080 83 128 5888 1080 84 704 6144 1080; do
        check_dcp_stream dcp-display-hpd "$count" "$tx" "$rx"
        [[ $(dcp_observation phase) == queried && $(dcp_observation powerResult) == 0 ]]
        [[ $(dcp_observation modeResult) == 0 ]]
        (( $(dcp_observation sequence) == 6 + 3 * count ))
        (( $(dcp_observation previousSwap.id) == count - 1 && $(dcp_observation earlierSwaps) == count - 2 ))
        for query in hpd finalHPD; do
            [[ $(dcp_observation $query.result) == 0 && $(dcp_observation $query.connected) == true ]]
            [[ $(dcp_observation $query.timingCount) == 1 && $(dcp_observation $query.colorCount) == 1 ]]
        done
        [[ $(dcp_observation finalHPDFields.word4) == $pair && $(dcp_observation finalHPDFields.word36) == $pair ]]
        print "DCP answered GET_HPD after $count swaps at sequence $((6 + 3 * count)), TX $tx and RX $rx"
    done
    # The RX writer reaches zero on the last color reply for 59 swaps
    # and on GET_HPD for 60. At counts 83, 168 and 254 the low byte of
    # the timing, color and GET_HPD sequence respectively becomes zero.
    for count tx rx in 2 2176 1600 3 2752 1856 59 2688 0 60 3264 256 \
            83 384 6144 168 960 11712 254 2112 1408; do
        check_dcp_stream dcp-display-modes "$count" "$tx" "$rx"
        [[ $(dcp_observation phase) == colorReply && $(dcp_observation modeResult) == 0 ]]
        (( $(dcp_observation sequence) == 8 + 3 * count ))
        [[ $(dcp_observation finalHPD.result) == 0 && $(dcp_observation finalHPD.connected) == true ]]
        for record in timing finalTiming; do
            for key expected in valid 1 width 1080 height 2340 fpsRaw 3932160 word4 0 word5 0; do
                [[ $(dcp_observation "$record.$key") == $expected ]]
            done
        done
        for record in color finalColor; do
            for key expected in valid 1 colorimetry 1 encoding 2 eotf 1 bpp 32 word5 4294967295; do
                [[ $(dcp_observation "$record.$key") == $expected ]]
            done
        done
        if (( count == 59 || count == 60 )); then
            (( $(dcp_observation rxWraps.0.sequence) == (count == 59 ? 185 : 186) ))
            [[ $(dcp_observation rxWraps.0.from) == 16064 && $(dcp_observation rxWraps.0.to) == 0 ]]
        fi
        print "DCP returned both original mode records after $count swaps at sequence $((8 + 3 * count))"
    done
    # Read both lists between the second and third swaps. The last
    # timing query at 82 swaps crosses TX and wire sequence boundaries.
    for count tx rx in 3 3136 2240 58 2560 128 82 256 6272 167 832 11904 253 1984 1664; do
        check_dcp_stream dcp-display-resume "$count" "$tx" "$rx"
        [[ $(dcp_observation phase) == colorReply && $(dcp_observation modeResult) == 0 ]]
        (( $(dcp_observation sequence) == 11 + 3 * count && $(dcp_observation earlierSwaps) == count - 2 ))
        (( $(dcp_observation pairModes.sequence) == 14 && $(dcp_observation pairModes.txCursor) == 2176 ))
        (( $(dcp_observation pairModes.rxCursor) == 1600 && $(dcp_observation earlierSwaps.0.id) == 1 ))
        for field in word4 word36; do
            [[ $(dcp_observation "pairModes.fields.$field") == 0 && $(dcp_observation "finalHPDFields.$field") == 1080 ]]
        done
        for record last in hpd finalHPD timing finalTiming color finalColor; do
            original=$(print -r -- "$result" | plutil -extract "$record" xml1 -o - -)
            for current in "pairModes.$record" "$last"; do
                [[ $(print -r -- "$result" | plutil -extract "$current" xml1 -o - -) == "$original" ]]
            done
        done
        if (( count == 58 )); then
            [[ $(dcp_observation rxWraps.0.sequence) == 184 && $(dcp_observation rxWraps.0.to) == 0 ]]
        elif (( count == 82 )); then
            [[ $(dcp_observation txWraps.2.sequence) == 256 && $(dcp_observation txWraps.2.to) == 128 ]]
        fi
        print "DCP resumed after both lists, completed $count swaps and repeated the queries"
    done
    # A consumed SET_POWER command can still have no reply.
    for probe in dcp-display-off dcp-display-off-timer; do
        for count tx rx in 2 1920 1216 83 128 5760; do
            check_dcp_stream "$probe" "$count" "$tx" "$rx"
            [[ $(dcp_observation phase) == requestingOff && $(dcp_observation powerResult) == 0 ]]
            [[ $(dcp_observation modeResult) == 0 && $(dcp_observation endResult) == 0 ]]
            (( $(dcp_observation sequence) == 6 + 3 * count ))
            if dcp_observation offResult >/dev/null 2>&1; then
                print -u2 "Unexpected power-off reply in $probe"
                exit 1
            fi
            if (( count == 83 )); then
                [[ $(dcp_observation txWraps.2.sequence) == 255 && $(dcp_observation txWraps.2.from) == 16128 ]]
                [[ $(dcp_observation txWraps.2.to) == 128 ]]
            fi
            print "$probe consumed the power request after $count swaps without a status reply"
        done
    done
    zsh ./DCPPowerIRQ.zsh "$lab" "$inputs"
    zsh ./DCPPowerPorts.zsh "$lab" "$inputs"
    zsh ./DCPSleep.zsh "$lab" "$inputs"
    zsh ./DCPOffHPD.zsh "$lab" "$inputs"
    zsh ./DCPWake.zsh "$lab" "$inputs"
    zsh ./DCPWakePipe.zsh "$lab" "$inputs"
    zsh ./DCPWakeHPD.zsh "$lab" "$inputs"
    zsh ./DCPWakeModes.zsh "$lab" "$inputs"
    for count in 2 6 83; do
        for mode in set dsi-zero gp12 gp12-zero gp12-one next-gp13 next-gp13-zero next-gp13-one \
                panel-setup panel-command panel-bounds panel-on mode-writes mode-first mode-pending mode-reply; do
            probe=dcp-display-off-on-$mode
            "$lab" "$probe" "$inputs" "$count" | "${lab:h}/T8110Tests" --dcp-wake-set "$mode" "$count"
        done
    done
    for count in 8 46 47 121; do
        for mode in mode-pending mode-reply; do
            probe=dcp-display-off-on-$mode
            "$lab" "$probe" "$inputs" "$count" | "${lab:h}/T8110Tests" --dcp-wake-set "$mode" "$count"
        done
    done
    print "Verified wake SET_MODE, DSI, SMC, panel setup and the second mode reply"
    for mode in begin-pending layer-pending layer plane frame-writes frame-first frame-pending frame; do
        probe=dcp-display-off-on-$mode
        for count in 1 2 1025; do
            if "$lab" "$probe" "$inputs" "$count" >/dev/null 2>&1; then
                print -u2 "Unexpected $probe length $count"
                exit 1
            fi
        done
        for count in 3 7 9 82 185; do
            "$lab" "$probe" "$inputs" "$count" | "${lab:h}/T8110Tests" --dcp-wake-set "$mode" "$count"
        done
    done
    for mode in frame-pending frame; do
        "$lab" "dcp-display-off-on-$mode" "$inputs" 121 | "${lab:h}/T8110Tests" --dcp-wake-set "$mode" 121
    done
    print "Verified the first wake layer, plane, tables, SWAP_END and both ring cursors"
    for mode in next-idle next-zero next-irq next-writes next-pending next; do
        probe=dcp-display-off-on-$mode
        for count in 1 2 3 1025; do
            if "$lab" "$probe" "$inputs" "$count" >/dev/null 2>&1; then
                print -u2 "Unexpected $probe length $count"
                exit 1
            fi
        done
        for count in 4 8 82 121; do
            "$lab" "$probe" "$inputs" "$count" | "${lab:h}/T8110Tests" --dcp-wake-set "$mode" "$count"
        done
    done
    print "Verified the wake display IRQ, DSI command and second plane against idle and zero controls"
    for count in 1 2 3 4 1025; do
        if "$lab" dcp-display-off-on-frames "$inputs" "$count" >/dev/null 2>&1; then
            print -u2 "Unexpected wake stream length $count"
            exit 1
        fi
    done
    for count in 5 6 18 19 25 58 82 121; do
        "$lab" dcp-display-off-on-frames "$inputs" "$count" | "${lab:h}/T8110Tests" --dcp-wake-set frames "$count"
    done
    print "Verified repeated wake planes, table updates, IRQs and mailbox delivery across both rings"
    for mode in redraw-hpd-pending redraw-hpd redraw-timings-pending redraw-colors-pending redraw-modes; do
        probe=dcp-display-off-on-$mode
        for count in 1 2 1025; do
            if "$lab" "$probe" "$inputs" "$count" >/dev/null 2>&1; then
                print -u2 "Unexpected $probe length $count"
                exit 1
            fi
        done
        for count in 3 4 5 57 81 120 183 184; do
            "$lab" "$probe" "$inputs" "$count" | "${lab:h}/T8110Tests" --dcp-wake-set "$mode" "$count"
        done
    done
    print "Verified the final HPD, timing and color replies after redraw before and after consumption"
fi
