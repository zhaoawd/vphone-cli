#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-wake-modes.XXXXXXXX")
function cleanup_wake_modes() {
    rm -f "$out"/{report.json,afk.plist,words.plist}
    rmdir "$out"
}
trap cleanup_wake_modes EXIT
trap 'print -u2 "DCP wake modes failed in $probe ($count swaps) at $0:$LINENO"' ZERR
function field() { plutil -extract "$1" raw -o - "$out/report.json"; }
function afk() { plutil -extract "$1" raw -o - "$out/afk.plist"; }
function absent() {
    if plutil -type "$1" "$out/report.json" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
function advance_ring() {
    # Each query and response occupies two 64-byte blocks.
    print $(( $1 + 128 > 16192 ? 128 : ($1 + 128) % 16192 ))
}
function check_pending_list() {
    local index value expected doorbell
    [[ $(afk phase) == querying && $(afk query) == "$op" && $(field pendingOffWords) == 20 ]]
    [[ $(afk readCursor) == "$cursor" && $(field afkProgress.rx.reader) == "$cursor" ]]
    [[ $(field toAP) == 1 && $(field toAP.0.endpoint) == 35 ]]
    doorbell=$(((0x85 << 48) | (cursor << 32) | (next << 16) | cursor))
    [[ $(field toAP.0.data) == "$doorbell" ]]
    plutil -extract pendingOffWords xml1 -o "$out/words.plist" "$out/report.json"
    expected=$((high | ((sequence & 255) << 8) | 2))
    local -a record
    if (( op == 4 )); then
        record=(1 1080 2340 3932160 "$trailing" 0)
    else
        record=(1 1 1 2 32 0)
    fi
    for index value in 0 "$expected" 1 "$word4" 2 0 3 0 4 40 5 12591108 8 1 9 0 10 0 11 "$op" 12 36 13 1 \
            14 "$record[1]" 15 "$record[2]" 16 "$record[3]" 17 "$record[4]" 18 "$record[5]" 19 "$record[6]"; do
        [[ $(plutil -extract "$index" raw -o - "$out/words.plist") == "$value" ]]
    done
    absent afk.wakeColor
}

# Start at the independently observed cursors of GET_HPD. Cover the
# sequence echo wrap, both HPD formats, and exact and split RX entries.
for count txStart rxStart in \
        2 2304 1600 5 4032 2368 6 4608 2624 8 5760 3136 \
        58 2240 15936 82 16064 5888 122 6848 16128 185 10880 16064; do
    high=0
    word4=0
    trailing=5445272
    if (( count == 5 || count == 6 )); then
        high=$((0x41000000))
        word4=4294967295
        trailing=56
    fi
    for mode op in timings-pending 4 colors-pending 5 modes 5; do
        probe=dcp-display-off-on-$mode
        "$lab" "$probe" "$inputs" "$count" > "$out/report.json"
        plutil -extract afk xml1 -o "$out/afk.plist" "$out/report.json"
        sequence=$((3 * count + 6 + op))
        tx=$(advance_ring "$txStart")
        cursor=$rxStart
        if (( op == 5 )); then
            tx=$(advance_ring "$tx")
            cursor=$(advance_ring "$cursor")
        fi
        next=$(advance_ring "$cursor")
        [[ $(field stop) == wait && $(field pcOffset) == 8996 && $(field pendingForIOP) == 0 ]]
        [[ $(field changedTextPages) == 0 && $(field logPaddingChanged) == false ]]
        [[ $(afk swapID) == "$count" && $(afk sequence) == "$sequence" && $(afk writeCursor) == "$tx" ]]
        [[ $(field afkProgress.tx.reader) == "$tx" && $(field afkProgress.tx.writer) == "$tx" ]]
        [[ $(field afkProgress.rx.writer) == "$next" ]]
        [[ $(afk powerResult) == 0 && $(afk offResult) == 0 && $(afk wakeResult) == 0 ]]
        [[ $(afk hpd.connected) == true && $(afk finalHPD.connected) == false && $(afk wakeHPD.connected) == true ]]
        [[ $(afk wakeHPDFields.word4) == "$word4" && $(afk wakeHPDFields.word36) == 0 ]]
        [[ $(afk timing.word4) == 0 && $(afk color.word5) == 4294967295 ]]
        absent afk.finalTiming
        absent afk.finalColor
        if (( op == 4 )); then
            absent afk.wakeTiming
        else
            for key value in valid 1 width 1080 height 2340 fpsRaw 3932160 word5 0; do
                [[ $(afk "timing.$key") == "$value" && $(afk "wakeTiming.$key") == "$value" ]]
            done
            [[ $(afk wakeTiming.word4) == "$trailing" ]]
        fi
        if [[ $mode == modes ]]; then
            [[ $(afk phase) == colorReply && $(field toAP) == 0 ]]
            [[ $(afk readCursor) == "$next" && $(field afkProgress.rx.reader) == "$next" ]]
            for key value in valid 1 colorimetry 1 eotf 1 encoding 2 bpp 32; do
                [[ $(afk "color.$key") == "$value" && $(afk "wakeColor.$key") == "$value" ]]
            done
            [[ $(afk wakeColor.word5) == 0 ]]
            absent afk.query
            absent pendingOffWords
        else
            check_pending_list
        fi
        print "$probe verified the wake mode record after $count swaps"
    done
done
