#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/vphone-dcp-wake-pipe.XXXXXXXX")
function cleanup_wake_pipe() {
    rm -f "$out"/{notify,read,writes,restore,swap,program,size,acd38,acd7c}.json
    rmdir "$out"
}
trap cleanup_wake_pipe EXIT
trap 'print -u2 "DCP wake pipe assertion failed in $probe ($count swaps) at $0:$LINENO"' ZERR
function pipe_field() { plutil -extract "$1" raw -o - "$file"; }
function no_pipe_field() {
    if plutil -type "$1" "$file" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
function compare_pipe_field() {
    plutil -extract "$1" xml1 -o - "$file" | cmp - <(plutil -extract "$1" xml1 -o - "$out/notify.json")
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
        acd7c    13727 108 0x50038 0         0xf091c; do
        probe=dcp-display-off-on-$mode
        file=$out/$mode.json
        "$lab" "$probe" "$inputs" "$count" > "$file"
        [[ $(pipe_field afk.phase) == requestingWake && $(pipe_field afk.swapID) == "$count" ]]
        [[ $(pipe_field stop) == memoryWrite && $(pipe_field pcOffset) == "$((pc))" ]]
        [[ $(pipe_field pipe.pending.window) == 1 && $(pipe_field pipe.pending.width) == 4 ]]
        [[ $(pipe_field pipe.pending.reason) == unsupported && $(pipe_field pipe.pending.offset) == "$((offset))" ]]
        [[ $(pipe_field pipe.pending.store) == "$((value))" && $(pipe_field pipe.wake.step) == "$mode" ]]
        [[ $(pipe_field pipe.wake.read) == 0 && $(pipe_field pipe.wake.writes) == "$writes" ]]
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
        for key in afk afkProgress displayPMGR performance smc dsi pipe.log pipe.tunables pipe.program \
                   pipe.swapTables pipe.offIRQ pipe.powerTable; do
            compare_pipe_field "$key"
        done
        [[ $(pipe_field changedTextPages) == 0 && $(pipe_field logPaddingChanged) == false ]]
        print "$probe matched $writes tunable and $programmed program stores after $count swaps"
    done
done
