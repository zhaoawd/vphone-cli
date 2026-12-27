#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
trap 'print -u2 "HPD assertion failed in $probe ($count swaps) at $0:$LINENO"' ZERR
field() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
absent() {
    if field "$1" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
# Exercise both fields seen after repeated IRQs, the RX wrap and the
# eight-bit command echo wrap. Keep the powered connection for comparison.
for count tx cursor next w4 w36 w52 in \
        2 2048 1280 1408 0 0 256 \
        3 2624 1536 1664 4294967295 2910386150 0 \
        4 3200 1792 1920 4294967295 1649674699 0 \
        60 3136 16128 128 4294967295 2910386150 0 \
        83 256 5824 5952 4294967295 2910386150 0; do
    (( sequence = count * 3 + 7 ))
    (( doorbell = (0x85 << 48) | (cursor << 32) | (next << 16) | cursor ))
    for probe in dcp-display-off-hpd-pending dcp-display-off-hpd; do
        result=$("$lab" "$probe" "$inputs" "$count")
        [[ $(field stop) == wait && $(field pcOffset) == 8996 && $(field pendingForIOP) == 0 ]]
        [[ $(field changedTextPages) == 0 && $(field logPaddingChanged) == false ]]
        [[ $(field afk.powerResult) == 0 && $(field afk.endResult) == 0 && $(field afk.offResult) == 0 ]]
        [[ $(field timerDelivery.sleepTicks) == 1 ]]
        [[ $(field afk.swapID) == "$count" && $(field afk.sequence) == "$sequence" ]]
        [[ $(field afk.hpd.connected) == true && $(field afk.hpd.timingCount) == 1 && $(field afk.hpd.colorCount) == 1 ]]
        [[ $(field afkProgress.tx.reader) == "$tx" && $(field afkProgress.tx.writer) == "$tx" ]]
        [[ $(field afkProgress.rx.writer) == "$next" ]]
        if [[ $probe == *-pending ]]; then
            [[ $(field afkProgress.rx.reader) == "$cursor" && $(field afk.readCursor) == "$cursor" ]]
            [[ $(field afk.phase) == querying && $(field afk.query) == 3 ]]
            [[ $(field toAP) == 1 && $(field toAP.0.endpoint) == 35 && $(field pendingOffWords) == 16 ]]
            (( $(field toAP.0.data) == doorbell && $(field pendingOffWords.0) == ((sequence & 255) << 8 | 2) ))
            [[ $(field pendingOffWords.1) == "$w4" && $(field pendingOffWords.9) == "$w36" ]]
            [[ $(field pendingOffWords.10) == 0 && $(field pendingOffWords.11) == 3 && $(field pendingOffWords.12) == 20 ]]
            [[ $(field pendingOffWords.13) == "$w52" && $(field pendingOffWords.14) == 0 && $(field pendingOffWords.15) == 0 ]]
            absent afk.finalHPD
            absent afk.finalHPDFields
            absent afk.offHPDWord52
        else
            [[ $(field afkProgress.rx.reader) == "$next" && $(field afk.readCursor) == "$next" ]]
            [[ $(field afk.phase) == queried && $(field toAP) == 0 ]]
            [[ $(field afk.finalHPDFields.word4) == "$w4" && $(field afk.finalHPDFields.word36) == "$w36" ]]
            [[ $(field afk.offHPDWord52) == "$w52" && $(field afk.finalHPD.result) == 0 ]]
            [[ $(field afk.finalHPD.connected) == false && $(field afk.finalHPD.timingCount) == 0 ]]
            [[ $(field afk.finalHPD.colorCount) == 0 ]]
            absent afk.query
            absent pendingOffWords
            if (( cursor > next )); then
                [[ $(field afk.rxWraps.0.sequence) == "$sequence" ]]
                [[ $(field afk.rxWraps.0.from) == "$cursor" && $(field afk.rxWraps.0.to) == "$next" ]]
            fi
        fi
        print "$probe verified the HPD message after $count swaps and a power-off reply"
    done
done
