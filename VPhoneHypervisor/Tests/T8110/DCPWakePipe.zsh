#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-wake-pipe.XXXXXXXX")
function cleanup_wake_pipe() {
    rm -f "$out"/{notify,read,writes,restore,swap,program,size,acd38,acd7c,tables,power,held,clear,zero,eight,timing}.json
    rm -f "$out"/{gp13,gp13-zero,gp13-one,reply}.json
    rmdir "$out"
}
trap cleanup_wake_pipe EXIT
function pipe_field() { plutil -extract "$1" raw -o - "$file"; }
function report_wake_pipe_failure() {
    # A missing field can also fail inside a command substitution.
    (( ZSH_SUBSHELL == 0 )) || return 0
    print -u2 "DCP wake pipe assertion failed in $probe ($count swaps) at $1"
    # The exit trap removes the temporary reports. Keep the observed
    # stop and progress in the test log even if the wake never started.
    [[ -s ${file:-} ]] || return 0
    local key value
    for key in stop pcOffset afk.phase afk.swapID afk.sequence pipe.wake.step \
            pipe.wake.writes pipe.wake.programWrites displayTiming.elapsedNanoseconds displayTiming.limitMilliseconds; do
        if ! value=$(pipe_field "$key" 2>/dev/null); then value=absent; fi
        print -r -u2 -- "  $key=$value"
    done
}
trap 'report_wake_pipe_failure "$0:$LINENO"' ZERR
function no_pipe_field() {
    if plutil -type "$1" "$file" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
function compare_pipe_field() {
    plutil -extract "$1" xml1 -o - "$file" | cmp - <(plutil -extract "$1" xml1 -o - "$out/${2:-notify}.json")
}
function check_table_stores() {
    local i=0 base offset word key
    [[ $(pipe_field pipe.wake.tableStores) == 14 ]]
    for base in 0x50000 0x58000; do
        for offset word in 0x38 0 0x21c 65536 0x228 0 0x220 65536 0x22c 0 0x224 65536 0x230 0; do
            key=pipe.wake.tableStores.$i
            [[ $(pipe_field "$key.window") == 1 && $(pipe_field "$key.write") == true ]]
            [[ $(pipe_field "$key.offset") == "$((base + offset))" && $(pipe_field "$key.value") == "$word" ]]
            (( ++i ))
        done
    done
}

function check_timing_reads() {
    local i=0 key offset expected=1 value=$((8 << 28)) messages
    if [[ $mode == timing ]]; then expected=3; fi
    if [[ $mode == zero ]]; then value=0; fi
    [[ $(pipe_field pipe.wake.timingReads) == "$expected" ]]
    for offset in 0x460e4 0x46378 0x4637c; do
        key=pipe.wake.timingReads.$i
        [[ $(pipe_field "$key.window") == 0 && $(pipe_field "$key.write") == false ]]
        [[ $(pipe_field "$key.offset") == "$((offset))" && $(pipe_field "$key.value") == "$value" ]]
        (( ++i ))
        if (( i == expected )); then break; fi
        value=0
    done
    messages=$(plutil -extract syslog.records xml1 -o - "$file")
    if [[ $mode == zero ]]; then
        [[ $messages == *"unknown precision 0, using worst case of 14"* ]]
    else
        [[ $messages != *"unknown precision"* ]]
    fi
}

function check_wake_gp13() {
    local key cursor next sequence doorbell reply
    [[ $(pipe_field stop) == wait && $(pipe_field pcOffset) == 8996 && $(pipe_field syndrome) == 0x7e00000 ]]
    [[ $(pipe_field wait.irqMasked) == true && $(pipe_field wait.fiqMasked) == true ]]
    [[ $(pipe_field pendingForIOP) == 0 && $(pipe_field changedTextPages) == 0 && $(pipe_field logPaddingChanged) == false ]]
    no_pipe_field pipe.pending
    no_pipe_field accessIPA
    [[ $(pipe_field pipe.wake.step) == gp13 && $(pipe_field pipe.wake.programWrites) == 9359 ]]
    [[ $(pipe_field pipe.wake.afterTiming.window) == 1 && $(pipe_field pipe.wake.afterTiming.write) == true ]]
    [[ $(pipe_field pipe.wake.afterTiming.offset) == "$((0x48000))" && $(pipe_field pipe.wake.afterTiming.value) == 0 ]]
    for key in afk afkProgress.tx displayPMGR performance dsi pipe.log pipe.tunables pipe.program \
               pipe.swapTables pipe.offIRQ pipe.powerTable pipe.wake.timingReads pipe.wake.tableStores \
               smc.window smc.gp13 smc.gp12 smc.nextGP13 smc.sleepGP13 smc.sleepGP12; do
        compare_pipe_field "$key" timing
    done
    [[ $(pipe_field smc.requests) == 7 && $(pipe_field smc.statusReads) == 7 ]]
    [[ $(pipe_field smc.requests.6.endpoint) == 32 && $(pipe_field smc.requests.6.data) == "$((0x6750313300040011))" ]]
    [[ $(pipe_field smc.wakeGP13.value) == "$((0x800000))" ]]
    no_pipe_field afk.wakeResult
    no_pipe_field afk.wakeFields
    if [[ $mode == gp13 ]]; then
        [[ $(pipe_field smc.wakeGP13.consumed) == false && $(pipe_field smc.replyReads) == 6 ]]
        no_pipe_field smc.wakeGP13.status
        no_pipe_field smc.wakeGP13.notification
        no_pipe_field pendingOffWords
        [[ $(pipe_field toAP) == 0 ]]
        compare_pipe_field afkProgress.rx timing
        return
    fi
    reply=0
    if [[ $mode == gp13-one ]]; then reply=1; fi
    [[ $(pipe_field smc.wakeGP13.consumed) == true && $(pipe_field smc.replyReads) == 7 ]]
    [[ $(pipe_field smc.wakeGP13.status) == "$reply" && $(pipe_field smc.wakeGP13.notification) == 128 ]]
    sequence=$((3 * count + 8))
    cursor=$(pipe_field afk.readCursor)
    next=$(((cursor + 64) % 16192))
    doorbell=$(((0x85 << 48) | (cursor << 32) | (next << 16) | cursor))
    [[ $(pipe_field afk.sequence) == "$sequence" && $(pipe_field afkProgress.rx.reader) == "$cursor" ]]
    [[ $(pipe_field afkProgress.rx.writer) == "$next" && $(pipe_field toAP) == 1 && $(pipe_field toAP.0.endpoint) == 35 ]]
    [[ $(pipe_field toAP.0.data) == "$doorbell" && $(pipe_field pendingOffWords) == 11 ]]
    [[ $(pipe_field pendingOffWords.0) == "$((0x42000002 | ((sequence & 255) << 8)))" ]]
    [[ $(pipe_field pendingOffWords.1) == 4294967295 && $(pipe_field pendingOffWords.9) == 4294967295 ]]
    [[ $(pipe_field pendingOffWords.2) == 0 && $(pipe_field pendingOffWords.3) == 0 ]]
    [[ $(pipe_field pendingOffWords.4) == 4 && $(pipe_field pendingOffWords.5) == "$((0xc02004))" ]]
    [[ $(pipe_field pendingOffWords.8) == 1 && $(pipe_field pendingOffWords.10) == 0 ]]
}

function consume_wake_reply() {
    local key next
    probe=dcp-display-off-on-reply
    file=$out/reply.json
    "$lab" "$probe" "$inputs" "$count" > "$file"
    [[ $(pipe_field stop) == wait && $(pipe_field pcOffset) == 8996 && $(pipe_field pendingForIOP) == 0 ]]
    [[ $(pipe_field changedTextPages) == 0 && $(pipe_field logPaddingChanged) == false ]]
    [[ $(pipe_field afk.phase) == wakeReply && $(pipe_field afk.wakeResult) == 0 ]]
    [[ $(pipe_field afk.wakeFields.word4) == 4294967295 && $(pipe_field afk.wakeFields.word36) == 4294967295 ]]
    [[ $(pipe_field afk.sequence) == "$((3 * count + 8))" && $(pipe_field afk.swapID) == "$count" ]]
    [[ $(pipe_field afk.powerResult) == 0 && $(pipe_field afk.offResult) == 0 && $(pipe_field afk.endResult) == 0 ]]
    [[ $(pipe_field toAP) == 0 ]]
    no_pipe_field pendingOffWords
    next=$(plutil -extract afkProgress.rx.writer raw -o - "$out/gp13-zero.json")
    [[ $(pipe_field afkProgress.rx.reader) == "$next" && $(pipe_field afkProgress.rx.writer) == "$next" ]]
    [[ $(pipe_field afk.readCursor) == "$next" ]]
    if (( count == 186 )); then
        [[ $(pipe_field afk.rxWraps) == 3 && $(pipe_field afk.rxWraps.2.sequence) == 566 ]]
        [[ $(pipe_field afk.rxWraps.2.from) == 16128 && $(pipe_field afk.rxWraps.2.to) == 0 ]]
    fi
    for key in wait smc pipe displayPMGR performance dsi afkProgress.tx afk.hpd afk.finalHPD afk.finalHPDFields \
               afk.offHPDWord52 afk.offFields afk.previousSwap afk.endFields; do
        compare_pipe_field "$key" gp13-zero
    done
    print "$probe consumed one wake status after $count swaps"
}

for count in 2 8 83; do
    probe=dcp-display-off-on-notify
    file=$out/notify.json
    "$lab" "$probe" "$inputs" "$count" > "$file"
    no_pipe_field pipe.wake
    [[ $(pipe_field pipe.pending.offset) == 286768 && $(pipe_field stop) == memoryRead ]]
    # Check the original +0x46044 store and readback before comparing
    # the second power request against the same instance.
    [[ $(pipe_field pipe.tunables.runs.6.end) == "$((0x46044))" ]]
    [[ $(pipe_field pipe.tunables.runs.6.lastValue) == "$((0x1100210))" ]]
    [[ $(pipe_field pipe.log.48.window) == 1 && $(pipe_field pipe.log.48.write) == false ]]
    [[ $(pipe_field pipe.log.48.offset) == "$((0x46044))" && $(pipe_field pipe.log.48.value) == "$((0x1100210))" ]]
    [[ $(pipe_field pipe.log.49.window) == 1 && $(pipe_field pipe.log.49.write) == false ]]
    [[ $(pipe_field pipe.log.49.offset) == "$((0x46094))" && $(pipe_field pipe.log.49.value) == 0 ]]
    [[ $(pipe_field pipe.program.runs.24.start) == 286868 && $(pipe_field pipe.program.runs.24.firstValue) == 0 ]]
    [[ $(pipe_field pipe.swapTables.runs.68.window) == 0 && $(pipe_field pipe.swapTables.runs.68.start) == 286868 ]]
    [[ $(pipe_field pipe.swapTables.runs.68.firstValue) == 14 ]]
    [[ $(pipe_field pipe.program.runs.33.end) == 704540 && $(pipe_field pipe.program.runs.33.lastValue) == 0 ]]
    [[ $(pipe_field pipe.program.runs.35.end) == 704540 && $(pipe_field pipe.program.runs.35.lastValue) == 153355320 ]]
    [[ $(pipe_field pipe.program.runs.43.start) == 707896 && $(pipe_field pipe.program.runs.43.firstValue) == 0 ]]
    [[ $(pipe_field pipe.program.runs.44.start) == "$((0xacd7c))" && $(pipe_field pipe.program.runs.44.firstValue) == 0 ]]
    [[ $(pipe_field pipe.program.writes) == 9359 && $(pipe_field pipe.program.runs.82.firstValue) == 514 ]]
    [[ $(pipe_field pipe.log.195.offset) == "$((0x460e4))" && $(pipe_field pipe.log.195.value) == "$((8 << 28))" ]]
    [[ $(pipe_field afk.hpd.connected) == true && $(pipe_field afk.finalHPD.connected) == false ]]
    [[ $(pipe_field afk.offHPDWord52) == "$((count == 2 ? 256 : 0))" ]]
    for mode writes programmed offset value pc in \
        read         0  0 0x40000 0          0x205618 \
        writes   13727  0 0x46088 0x63a0     0xf091c \
        restore  13727 55 0x46094 0x0e       0xf091c \
        swap     13727 56 0x48154 1          0x1ad504 \
        program  13727 66 0xac01c 0x09240438 0x182de0 \
        size     13727 93 0xacd38 2          0x182f04 \
        acd38    13727 94 0xacd7c 2          0x182f44 \
        acd7c    13727 108 0x50038 0         0xf091c \
        tables   13727 2416 0x111004 0x200   0xf091c \
        power    13727 9341 0x184030 read    0x210400 \
        held     13727 9341 0        wait    0x2324 \
        clear    13727 9358 0x460e4  read    0x23c600 \
        zero     13727 9358 0x461d0  0x303   0x23c67c \
        eight    13727 9359 0x46378  read    0x23c6bc \
        timing   13727 9359 0x48000  0       0x1abbf8; do
        probe=dcp-display-off-on-$mode
        file=$out/$mode.json
        "$lab" "$probe" "$inputs" "$count" > "$file"
        [[ $(pipe_field afk.phase) == requestingWake && $(pipe_field afk.swapID) == "$count" ]]
        [[ $(pipe_field pipe.wake.step) == "$mode" && $(pipe_field pcOffset) == "$((pc))" ]]
        if [[ $value == wait ]]; then
            [[ $(pipe_field stop) == wait ]]
            no_pipe_field pipe.pending
            no_pipe_field accessIPA
        else
            bank=1
            if [[ $mode == clear || $mode == eight ]]; then bank=0; fi
            [[ $(pipe_field accessIPA) == "$(printf '0x%x' $((0x230000000 + bank * 0x800000 + offset)))" ]]
            [[ $(pipe_field pipe.pending.window) == "$bank" && $(pipe_field pipe.pending.width) == 4 ]]
            [[ $(pipe_field pipe.pending.reason) == unsupported && $(pipe_field pipe.pending.offset) == "$((offset))" ]]
            if [[ $value == read ]]; then
                [[ $(pipe_field stop) == memoryRead ]]
                no_pipe_field pipe.pending.store
            else
                [[ $(pipe_field stop) == memoryWrite && $(pipe_field pipe.pending.store) == "$((value))" ]]
            fi
        fi
        [[ $(pipe_field pipe.wake.read) == 0 && $(pipe_field pipe.wake.writes) == "$writes" ]]
        no_pipe_field pipe.wake.afterTiming
        no_pipe_field smc.wakeGP13
        [[ $(pipe_field pipe.wake.programWrites) == "$programmed" ]]
        if (( programmed >= 56 )); then
            [[ $(pipe_field pipe.wake.swapWord) == 14 ]]
        else
            no_pipe_field pipe.wake.swapWord
        fi
        if (( programmed >= 93 )); then
            [[ $(pipe_field pipe.wake.sizeWord) == 153355320 ]]
        else
            no_pipe_field pipe.wake.sizeWord
        fi
        if (( programmed >= 94 )); then
            [[ $(pipe_field pipe.wake.acd38) == 2 ]]
        else
            no_pipe_field pipe.wake.acd38
        fi
        if (( programmed >= 95 )); then
            [[ $(pipe_field pipe.wake.acd7c) == 2 ]]
        else
            no_pipe_field pipe.wake.acd7c
        fi
        case $mode in
            tables) check_table_stores ;;
            power|held|clear|zero|eight|timing) compare_pipe_field pipe.wake.tableStores tables ;;
            *) no_pipe_field pipe.wake.tableStores ;;
        esac
        case $mode in
            held) [[ $(pipe_field pipe.wake.resetRead) == 1 ]] ;;
            clear|zero|eight|timing) [[ $(pipe_field pipe.wake.resetRead) == 0 ]] ;;
            *) no_pipe_field pipe.wake.resetRead ;;
        esac
        case $mode in
            zero|eight|timing) check_timing_reads ;;
            *) no_pipe_field pipe.wake.timingReads ;;
        esac
        for key in afk afkProgress displayPMGR performance smc dsi pipe.log pipe.tunables pipe.program \
                   pipe.swapTables pipe.offIRQ pipe.powerTable; do
            compare_pipe_field "$key"
        done
        [[ $(pipe_field changedTextPages) == 0 && $(pipe_field logPaddingChanged) == false ]]
        print "$probe matched $writes tunable and $programmed program stores after $count swaps"
    done
    for mode in gp13 gp13-zero gp13-one; do
        probe=dcp-display-off-on-$mode
        file=$out/$mode.json
        "$lab" "$probe" "$inputs" "$count" > "$file"
        check_wake_gp13
        print "$probe verified the wake gP13 request and AFK queue after $count swaps"
    done
    consume_wake_reply
done

# Exercise both ends of the sequence echo and the status packet
# whose last byte occupies the end of the receive ring.
for count cursor next header in \
        168 11520 11584 0x42000002 \
        186 16128 0     0x42003602 \
        253 960   1024  0x4200ff02; do
    probe=dcp-display-off-on-gp13-zero
    file=$out/gp13-zero.json
    "$lab" "$probe" "$inputs" "$count" > "$file"
    [[ $(pipe_field afk.phase) == requestingWake && $(pipe_field pendingOffWords.0) == "$((header))" ]]
    [[ $(pipe_field afkProgress.rx.reader) == "$cursor" && $(pipe_field afkProgress.rx.writer) == "$next" ]]
    [[ $(pipe_field toAP) == 1 && $(pipe_field toAP.0.endpoint) == 35 ]]
    [[ $(pipe_field toAP.0.data) == "$(((0x85 << 48) | (cursor << 32) | (next << 16) | cursor))" ]]
    no_pipe_field afk.wakeResult
    consume_wake_reply
done
