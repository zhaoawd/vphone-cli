#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
trap 'print -u2 "DCP wake assertion failed in $probe ($count swaps) at $0:$LINENO"' ZERR
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-wake.XXXXXXXX")
function cleanup_dcp_wake() {
    rm -f "$out"/{hpd,on,on-pmgr,on-select,on-notify}.json
    rmdir "$out"
}
trap cleanup_dcp_wake EXIT
function wake_field() { plutil -extract "$1" raw -o - "$file"; }
function no_wake_field() {
    if plutil -extract "$1" xml1 -o - "$file" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
function compare_wake_field() {
    plutil -extract "$1" xml1 -o - "$file" | cmp - <(plutil -extract "$1" xml1 -o - "$out/$2.json")
}

# Keep the 256-access PMGR control. The next request follows a
# disconnected GET_HPD with both rings drained.
for count tx rx in 2 2176 1408 8 5632 2944 83 384 5952; do
    probe=dcp-display-off-hpd
    "$lab" "$probe" "$inputs" "$count" > "$out/hpd.json"
    for mode in on on-pmgr on-select on-notify; do
        probe=dcp-display-off-$mode
        file=$out/$mode.json
        "$lab" "$probe" "$inputs" "$count" > "$file"
        [[ $(wake_field afk.phase) == requestingWake && $(wake_field afk.sequence) == "$((8 + 3 * count))" ]]
        [[ $(wake_field afk.swapID) == "$count" && $(wake_field afk.powerResult) == 0 && $(wake_field afk.offResult) == 0 ]]
        [[ $(wake_field afk.hpd.connected) == true && $(wake_field afk.finalHPD.connected) == false ]]
        for key in afk.hpd afk.finalHPD afk.offFields afk.finalHPDFields afk.endFields dsi smc; do
            compare_wake_field "$key" hpd
        done
        if [[ $mode == on-notify ]]; then
            for key in program tunables log offIRQ powerTable; do compare_wake_field "pipe.$key" hpd; done
        else
            compare_wake_field pipe hpd
        fi
        for cursor in reader writer; do
            [[ $(wake_field afkProgress.tx.$cursor) == "$tx" && $(wake_field afkProgress.rx.$cursor) == "$rx" ]]
        done
        [[ $(wake_field toAP) == 0 && $(wake_field pendingForIOP) == 0 ]]
        [[ $(wake_field changedTextPages) == 0 && $(wake_field logPaddingChanged) == false ]]
        [[ $(wake_field displayPMGR.reset.steps) == 10 && $(wake_field performance.offNotification) == 2305843009213693952 ]]
        no_wake_field pendingOffWords
        if [[ $mode != on-notify ]]; then no_wake_field performance.wakeNotification; fi
        if [[ $mode == on || $mode == on-pmgr ]]; then no_wake_field performance.wakeSelection; fi
        if [[ $mode == on ]]; then
            [[ $(wake_field stop) == memoryRead && $(wake_field accessIPA) == 0x23b710008 ]]
            [[ $(wake_field displayPMGR.log) == 256 && $(wake_field displayPMGR.pending.offset) == 8 ]]
            no_wake_field displayPMGR.pending.store
            no_wake_field displayPMGR.wakeStart
        else
            [[ $(wake_field displayPMGR.wakeStart) == 181 && $(wake_field displayPMGR.log) == 261 ]]
            no_wake_field displayPMGR.pending
            if [[ $mode == on-pmgr ]]; then
                [[ $(wake_field stop) == memoryWrite && $(wake_field accessIPA) == 0x23b060000 ]]
                [[ $(wake_field performance.pending.width) == 4 && $(wake_field performance.pending.store) == 1 ]]
                [[ $(wake_field performance.log) == "$((15 + 8 * count))" ]]
            else
                compare_wake_field displayPMGR on-pmgr
                [[ $(wake_field performance.wakeSelection) == 1 && $(wake_field performance.offSelection) == 1 ]]
                [[ $(wake_field performance.log) == "$((18 + 8 * count))" ]]
                if [[ $mode == on-select ]]; then
                    [[ $(wake_field stop) == memoryWrite && $(wake_field accessIPA) == 0x23b3d0568 ]]
                    [[ $(wake_field performance.pending.width) == 8 && $(wake_field performance.pending.store) == 2305843009213693952 ]]
                else
                    compare_wake_field performance.log on-select
                    no_wake_field performance.pending
                    [[ $(wake_field performance.wakeNotification) == 2305843009213693952 ]]
                    [[ $(wake_field stop) == memoryRead && $(wake_field accessIPA) == 0x230846030 ]]
                    [[ $(wake_field pipe.pending.window) == 1 && $(wake_field pipe.pending.offset) == 286768 ]]
                    [[ $(wake_field pipe.pending.width) == 4 && $(wake_field pipe.pending.reason) == unsupported ]]
                fi
            fi
        fi
        print "$probe consumed a second power-on request after $count swaps"
    done
done
