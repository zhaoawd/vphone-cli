#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-wake-hpd.XXXXXXXX")
function cleanup_wake_hpd() {
    rm -f "$out"/{pending,hpd}.json
    rmdir "$out"
}
trap cleanup_wake_hpd EXIT
trap 'print -u2 "DCP wake HPD assertion failed in $probe ($count swaps) at $0:$LINENO"' ZERR
function field() { plutil -extract "$1" raw -o - "$file"; }
function absent() {
    if plutil -type "$1" "$file" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
function same_field() {
    plutil -extract "$1" xml1 -o - "$file" | cmp - <(plutil -extract "$1" xml1 -o - "$out/pending.json")
}

# Check the exact end and split packet cases, and the 0xff and 0x00 echoes.
for count tx cursor next wraps in \
        2   2304  1472  1600 0 \
        5   4032  2240  2368 0 \
        6   4608  2496  2624 0 \
        8   5760  3008  3136 0 \
        59  2816 16064     0 0 \
        82 16064  5760  5888 1 \
        249 15488 16128  128 3 \
        253  1664  1024 1152 4; do
    sequence=$((3 * count + 9))
    header=$((((sequence & 255) << 8) | 2))
    word4=0
    if (( count == 5 || count == 6 )); then
        header=$((header | 0x41000000))
        word4=4294967295
    fi
    doorbell=$(((0x85 << 48) | (cursor << 32) | (next << 16) | cursor))
    for probe name in dcp-display-off-on-hpd-pending pending dcp-display-off-on-hpd hpd; do
        file=$out/$name.json
        "$lab" "$probe" "$inputs" "$count" > "$file"
        [[ $(field stop) == wait && $(field pcOffset) == 8996 && $(field pendingForIOP) == 0 ]]
        [[ $(field changedTextPages) == 0 && $(field logPaddingChanged) == false ]]
        [[ $(field afk.sequence) == "$sequence" && $(field afk.swapID) == "$count" ]]
        [[ $(field afk.powerResult) == 0 && $(field afk.offResult) == 0 && $(field afk.wakeResult) == 0 ]]
        [[ $(field afk.hpd.connected) == true && $(field afk.finalHPD.connected) == false ]]
        [[ $(field afk.offHPDWord52) == "$((count == 2 ? 256 : 0))" ]]
        [[ $(field afkProgress.tx.reader) == "$tx" && $(field afkProgress.tx.writer) == "$tx" ]]
        [[ $(field afkProgress.rx.writer) == "$next" ]]
        if [[ $name == pending ]]; then
            [[ $(field afk.phase) == querying && $(field afk.query) == 3 && $(field afk.rxWraps) == "$wraps" ]]
            [[ $(field afk.readCursor) == "$cursor" && $(field afkProgress.rx.reader) == "$cursor" ]]
            [[ $(field toAP) == 1 && $(field toAP.0.endpoint) == 35 && $(field toAP.0.data) == "$doorbell" ]]
            [[ $(field pendingOffWords) == 16 && $(field pendingOffWords.0) == "$header" ]]
            for i value in 1 "$word4" 2 0 3 0 4 24 5 12591108 8 1 9 0 10 0 11 3 12 20 13 1 14 1 15 1; do
                [[ $(field "pendingOffWords.$i") == "$value" ]]
            done
            absent afk.wakeHPD
            absent afk.wakeHPDHeader
            absent afk.wakeHPDFields
        else
            [[ $(field afk.phase) == queried && $(field toAP) == 0 ]]
            [[ $(field afk.readCursor) == "$next" && $(field afkProgress.rx.reader) == "$next" ]]
            [[ $(field afk.wakeHPD.result) == 0 && $(field afk.wakeHPD.connected) == true ]]
            [[ $(field afk.wakeHPD.timingCount) == 1 && $(field afk.wakeHPD.colorCount) == 1 ]]
            [[ $(field afk.wakeHPDHeader) == "$header" ]]
            [[ $(field afk.wakeHPDFields.word4) == "$word4" && $(field afk.wakeHPDFields.word36) == 0 ]]
            [[ $(field afk.rxWraps) == "$((wraps + (cursor > next)))" ]]
            if (( cursor > next )); then
                [[ $(field afk.rxWraps.$wraps.sequence) == "$sequence" ]]
                [[ $(field afk.rxWraps.$wraps.from) == "$cursor" && $(field afk.rxWraps.$wraps.to) == "$next" ]]
            fi
            absent afk.query
            absent pendingOffWords
            for key in afk.hpd afk.finalHPD afk.finalHPDFields afk.wakeFields smc pipe displayPMGR performance dsi; do
                same_field "$key"
            done
        fi
        print "$probe verified the post-wake HPD message after $count swaps"
    done
done
