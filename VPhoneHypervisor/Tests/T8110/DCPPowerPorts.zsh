#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
probe=dcp-display-off-sleep
trap 'print -u2 "DCP port assertion failed in $probe ($count swaps) at $0:$LINENO"' ZERR
field() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
absent() {
    if field "$1" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
prior() {
    local key
    for key in afk afkProgress pipe performance; do
        print -r -- "$1" | plutil -extract "$key" xml1 -o - - || return 1
    done
}
check_ports() {
    local result=$1 index=519 offset write value
    [[ $(field panel.offCommand) == portZero && $(field panel.swapCommand) == sent ]]
    [[ $(field panel.displayOn) == true && $(field log) == 531 && $(field full) == false ]]
    absent pending
    for offset write value in 196 true 0 200 true 0 148 false 3 148 true 2 \
            196 true 0 200 true 0 180 true 1 160 false 15 160 true 2 160 false 2 160 true 0 4 true 0; do
        [[ $(field "log.$index.offset") == "$offset" && $(field "log.$index.write") == "$write" ]]
        [[ $(field "log.$index.value") == "$value" ]]
        (( ++index ))
    done
}
check_slot() {
    local result=$1 index=98 write value bit=2147484927
    [[ $(field log) == "$entries" ]]
    if [[ $mode == ports ]]; then
        absent reset
    else
        [[ $(field reset.input) == "$input" && $(field reset.steps) == "$steps" ]]
    fi
    if [[ $mode == av-pulse ]]; then bit=1279; fi
    for write value in false 268435711 false 268435711 false 268435711 true 255 false 255 \
            true 1279 false 1279 false 1279 true 2147484927 false $bit false $bit \
            true 1279 false 1279 false 1279 true 255 false 255 false 255 true 268435711 \
            false 268435711 false 268435711 false 268435711 true 255 false 255 true 240 false 0; do
        if (( index == entries )); then break; fi
        [[ $(field "log.$index.offset") == 16 && $(field "log.$index.write") == "$write" ]]
        [[ $(field "log.$index.value") == "$value" ]]
        (( ++index ))
    done
    (( index == entries ))
    if [[ $stop == wait ]]; then
        absent pending
    else
        [[ $(field pending.offset) == 16 && $(field pending.width) == 4 ]]
        if [[ $mode == av-pulse ]]; then absent pending.store; else [[ $(field pending.store) == "$store" ]]; fi
    fi
}
for count in 2 83; do
    probe=dcp-display-off-sleep
    result=$("$lab" "$probe" "$inputs" "$count")
    expected=$(prior "$result")
    for mode input steps entries stop pc store in \
            ports none 0 103 memoryWrite 139084 1279 av disable 3 106 memoryWrite 138336 2147484927 \
            av-reset reset 6 109 memoryWrite 138404 1279 av-pulse pulse 6 109 memoryRead 138348 - \
            av-cycle cycle 10 123 wait 8996 - av-wait cycle 10 123 wait 8996 -; do
        probe=dcp-display-off-$mode
        result=$("$lab" "$probe" "$inputs" "$count")
        [[ $(prior "$result") == "$expected" ]]
        [[ $(field stop) == "$stop" && $(field pcOffset) == "$pc" ]]
        [[ $(field afk.phase) == requestingOff && $(field afk.endResult) == 0 ]]
        absent afk.offResult
        [[ $(field changedTextPages) == 0 && $(field logPaddingChanged) == false ]]
        [[ $(field toAP) == 0 && $(field pendingForIOP) == 0 ]]
        check_ports "$(print -r -- "$result" | plutil -extract dsi json -o - -)"
        check_slot "$(print -r -- "$result" | plutil -extract displayPMGR json -o - -)"
        if [[ $stop == wait ]]; then
            absent accessIPA
            ticks=$(field timerDelivery.portWaitTicks)
            (( ticks > 1200000 && ticks <= 3000000 ))
        else
            [[ $(field accessIPA) == 0x23b710010 ]]
            absent timerDelivery.portWaitTicks
        fi
        expectedTicks=1
        requests=4
        if [[ $mode == av-wait ]]; then
            expectedTicks=2
            requests=5
            [[ $(field smc.requests.4.endpoint) == 32 && $(field smc.requests.4.data) == 7444504279156785169 ]]
        fi
        [[ $(field smc.requests) == "$requests" && $(field smc.statusReads) == "$requests" && $(field smc.replyReads) == 4 ]]
        (( $(field timerDelivery.claims) == $(field timerDelivery.offStart) + expectedTicks ))
        (( $(field timerDelivery.claims) == $(field timerDelivery.disables) && $(field timerDelivery.budget) == 16 ))
        print "$probe recorded $entries PMGR accesses and $requests SMC requests after $count swaps"
    done
done
