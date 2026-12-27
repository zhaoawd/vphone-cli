#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
trap 'print -u2 "DCP sleep assertion failed in $probe at $0:$LINENO"' ZERR
field() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
absent() {
    if field "$1" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
check_write() {
    local name=$1 code=$2
    if [[ $code == passive ]]; then
        [[ $(field "$name.consumed") == false ]]
        absent "$name.notification"
        absent "$name.status"
    else
        [[ $(field "$name.consumed") == true && $(field "$name.notification") == 128 ]]
        [[ $(field "$name.status") == "$code" ]]
    fi
}
check_smc() {
    local result=$1
    [[ $(field requests) == "$requests" && $(field statusReads) == "$requests" && $(field replyReads) == "$replies" ]]
    [[ $(field gp12.value) == 50331650 && $(field nextGP13.value) == 8388609 ]]
    check_write nextGP13 0
    if (( requests >= 5 )); then
        [[ $(field requests.4.endpoint) == 32 && $(field requests.4.data) == 7444504279156785169 ]]
        [[ $(field sleepGP13.value) == 8388608 ]]
        check_write sleepGP13 "$first"
    else
        absent sleepGP13
    fi
    if (( requests == 6 )); then
        [[ $(field requests.5.endpoint) == 32 && $(field requests.5.data) == 7444504274861817873 ]]
        [[ $(field sleepGP12.value) == 50331649 ]]
        check_write sleepGP12 "$second"
    else
        absent sleepGP12
    fi
}
check_common() {
    local ticks=$(field timerDelivery.portWaitTicks)
    (( ticks > 1200000 && ticks <= 3000000 ))
    [[ $(field displayPMGR.reset.input) == cycle && $(field displayPMGR.reset.steps) == 10 ]]
    [[ $(field displayPMGR.log) == 123 && $(field timerDelivery.budget) == 16 ]]
    (( $(field timerDelivery.claims) == $(field timerDelivery.disables) ))
    [[ $(field changedTextPages) == 0 && $(field logPaddingChanged) == false ]]
    [[ $(field toAP) == 0 && $(field pendingForIOP) == 0 ]]
    absent displayPMGR.pending
    absent dsi.pending
    check_smc "$(print -r -- "$result" | plutil -extract smc json -o - -)"
}
warning='operator(): WARNING: no color or timing modes from the link.Faking, since we have non-null VI.'
for panel words0 words1 entries in empty 0 0 460 short 8 14 503; do
    for mode requests replies first second phase seq tx rx in \
            cycle 4 4 - - requestingPower 1 128 192 wait 5 4 passive - requestingPower 1 128 192 \
            gp13-zero 6 5 0 passive requestingPower 1 128 192 gp13-one 6 5 1 passive requestingPower 1 128 192 \
            gp12-zero 6 6 0 0 powerReply 1 128 256 gp12-one 6 6 0 1 powerReply 1 128 256 \
            hpd 6 6 0 0 queried 2 256 384 modes 6 6 0 0 colorReply 4 512 640; do
        probe=dcp-panel-$panel-$mode
        result=$("$lab" "$probe" "$inputs")
        check_common
        [[ $(field stop) == wait && $(field pcOffset) == 8996 ]]
        [[ $(field dsi.panel.mode) == "$panel" && $(field dsi.panel.displayOn) == false ]]
        [[ $(field dsi.panel.reads.0.words) == "$words0" && $(field dsi.panel.reads.1.words) == "$words1" ]]
        [[ $(field dsi.log) == "$entries" && $(field dsi.full) == false ]]
        [[ $(field afk.phase) == "$phase" && $(field afk.sequence) == "$seq" ]]
        [[ $(field afkProgress.tx.reader) == "$tx" && $(field afkProgress.tx.writer) == "$tx" ]]
        [[ $(field afkProgress.rx.reader) == "$rx" && $(field afkProgress.rx.writer) == "$rx" ]]
        if (( replies == 6 )); then
            [[ $(field afk.powerResult) == 0 && $(field receivedByAP.100.endpoint) == 35 ]]
            (( $(field receivedByAP.100.data) == 0x008500c0010000c0 ))
            [[ $(field syslog.records.70.message) == 'IOMFB: Setting headless 1' ]]
            [[ $(field syslog.records.72.message) == 'IOMFB using stub Video Interface adapter' ]]
        else
            absent afk.powerResult
        fi
        if (( seq > 1 )); then
            [[ $(field afk.hpd.result) == 0 && $(field afk.hpd.connected) == true ]]
            [[ $(field afk.hpd.timingCount) == 1 && $(field afk.hpd.colorCount) == 1 ]]
            [[ $(field syslog.records.73.message) == "$warning" ]]
        else
            absent afk.hpd
        fi
        if (( seq == 4 )); then
            [[ $(field afk.timing.valid) == 1 && $(field afk.timing.fpsRaw) == 3932160 ]]
            [[ $(field afk.timing.width) == 1125 && $(field afk.timing.height) == 2436 ]]
            [[ $(field afk.color.valid) == 1 && $(field afk.color.bpp) == 32 && $(field afk.color.encoding) == 1 ]]
            [[ $(field syslog.records.75.message) == "$warning" && $(field syslog.records.77.message) == "$warning" ]]
        else
            absent afk.timing
            absent afk.color
        fi
        print "$probe reached $phase with the DSI panel off"
    done
done

for count in 2 83; do
    for mode requests replies first second in gp13 5 4 passive - gp13-zero 6 5 0 passive \
            gp13-one 6 5 1 passive gp12-zero 6 6 0 0 gp12-one 6 6 0 1; do
        probe=dcp-display-off-$mode
        result=$("$lab" "$probe" "$inputs" "$count")
        check_common
        [[ $(field afk.phase) == requestingOff && $(field afk.endResult) == 0 ]]
        [[ $(field afk.swapID) == "$count" && $(field dsi.panel.offCommand) == portZero ]]
        (( $(field afk.sequence) == 6 + count * 3 ))
        absent afk.offResult
        if (( replies == 6 )); then
            [[ $(field stop) == memoryWrite && $(field accessIPA) == 0x23b060000 && $(field pcOffset) == 893736 ]]
            [[ $(field performance.pending.store) == 1 && $(field performance.pending.width) == 4 ]]
            [[ $(field performance.pending.offset) == 0 && $(field performance.selection) == 1 ]]
            (( $(field timerDelivery.claims) == $(field timerDelivery.offStart) + 3 ))
            (( $(field fifoIO) > 1024 ))
            [[ $(field "syslog.records.$(( $(field syslog.records) - 1 )).message") == 'unplug_gated: display HPD removed' ]]
        else
            [[ $(field stop) == wait && $(field pcOffset) == 8996 ]]
            absent performance.pending
            (( $(field timerDelivery.claims) == $(field timerDelivery.offStart) + 2 ))
        fi
        print "$probe reached $requests SMC requests and $replies replies after $count swaps"
    done
done
