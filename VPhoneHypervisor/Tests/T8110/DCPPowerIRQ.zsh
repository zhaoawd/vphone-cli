#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
probe=dcp-display-off
trap 'print -u2 "DCP assertion failed in $probe ($count swaps) at $0:$LINENO"' ZERR
field() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
absent() {
    if field "$1" >/dev/null 2>&1; then
        print -u2 "Unexpected $1 in $probe"
        return 1
    fi
}
# Compare the complete earlier swaps, including the wrap at sequence 255.
prior() {
    local key
    for key in afk afkProgress pipe.updates performance dsi.panel; do
        print -r -- "$1" | plutil -extract "$key" xml1 -o - - || return 1
    done
}
for count in 2 83; do
    probe=dcp-display-off
    control=$("$lab" "$probe" "$inputs" "$count")
    expected=$(prior "$control")
    for suffix step size stop pc in \
            zero zero 5 wait 8996 irq bit10 8 memoryRead 2204004 read read 9 memoryWrite 985372 \
            controls controls 27 memoryRead 2204004 status status 28 memoryWrite 755504; do
        probe=dcp-display-off-$suffix
        result=$("$lab" "$probe" "$inputs" "$count")
        actual=$(prior "$result")
        [[ $expected == "$actual" ]]
        [[ $(field stop) == "$stop" && $(field pcOffset) == "$pc" ]]
        [[ $(field changedTextPages) == 0 && $(field logPaddingChanged) == false ]]
        [[ $(field pendingForIOP) == 0 && $(field toAP) == 0 && $(field dsi.full) == false ]]
        [[ $(field afk.phase) == requestingOff && $(field afk.endResult) == 0 ]]
        absent afk.offResult
        [[ $(field pipe.offIRQ.offStep) == "$step" && $(field pipe.offIRQ.pending) == false ]]
        [[ $(field pipe.offIRQ.log) == "$size" && $(field pipe.offIRQ.log.0.offset) == 284768 ]]
        if [[ $suffix == zero ]]; then
            [[ $(field pipe.offIRQ.input) == zero && $(field pipe.offIRQ.log.0.value) == 0 ]]
            absent accessIPA
            absent pipe.pending
        else
            [[ $(field pipe.offIRQ.input) == bit10 && $(field pipe.offIRQ.log.0.value) == 1024 ]]
            [[ $(field pipe.offIRQ.log.5.window) == 1 && $(field pipe.offIRQ.log.5.write) == true ]]
            [[ $(field pipe.offIRQ.log.5.value) == 1024 && $(field pipe.offIRQ.log.7.value) == 0 ]]
            if (( size >= 27 )); then
                [[ $(field pipe.offIRQ.log.9.offset) == 327684 && $(field pipe.offIRQ.log.9.value) == 262144 ]]
                [[ $(field pipe.offIRQ.log.26.offset) == 286764 && $(field pipe.offIRQ.log.26.value) == 0 ]]
            fi
            case $suffix in
                irq|controls)
                    [[ $(field accessIPA) == 0x230045004 && $(field pipe.pending.offset) == 282628 ]]
                    absent pipe.pending.store ;;
                read)
                    [[ $(field accessIPA) == 0x230050004 && $(field pipe.pending.store) == 262144 ]] ;;
                status)
                    [[ $(field pipe.offIRQ.log.27.offset) == 282628 && $(field pipe.offIRQ.log.27.write) == false ]]
                    [[ $(field accessIPA) == 0x23100006c && $(field dsi.pending.offset) == 108 ]]
                    [[ $(field dsi.pending.width) == 4 && $(field dsi.pending.store) == 21269 ]]
                    absent pipe.pending ;;
            esac
        fi
        if [[ $suffix != status ]]; then absent dsi.pending; fi
        print "$probe recorded $size IRQ accesses after $count swaps without a power reply"
    done
done
