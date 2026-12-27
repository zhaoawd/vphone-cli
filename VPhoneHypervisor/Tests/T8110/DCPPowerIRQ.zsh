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
    for key in afk afkProgress pipe.log pipe.updates pipe.program performance; do
        print -r -- "$1" | plutil -extract "$key" xml1 -o - - || return 1
    done
    if [[ ${2:-} == after ]]; then
        print -r -- "$1" | plutil -extract dsi.panel xml1 -o - - | plutil -remove offCommand -o - -
    else
        print -r -- "$1" | plutil -extract dsi.panel xml1 -o - -
    fi
}
check_power_table() {
    local result=$1 input=$2 selected
    [[ $(field input) == "$input" && $(field reads) == 3459 && $(field uploads) == 2 ]]
    [[ $(field differences) == 3456 && $(field firstValue) == 0 ]]
    [[ $(field uploads.0.first) == 0 && $(field uploads.0.last) == 15098488 ]]
    [[ $(field uploads.1.first) == 0 && $(field uploads.1.last) == 524287 ]]
    [[ $(field uploads.0.crc32) == 2377178564 && $(field uploads.1.crc32) == 564669949 ]]
    case $input in
        first) selected=0 ;;
        last) selected=1 ;;
        zero)
            [[ $(field lastValue) == 0 && $(field crc32) == 1615601299 ]]
            return ;;
        *) return 1 ;;
    esac
    [[ $(field lastValue) == "$(field "uploads.$selected.last")" ]]
    [[ $(field crc32) == "$(field "uploads.$selected.crc32")" ]]
}
check_panel_command() {
    local index=$1 next=$(( $1 + 1 ))
    [[ $(field "$index.offset") == 108 && $(field "$index.value") == "$2" ]]
    [[ $(field "$index.write") == true && $(field "$next.write") == false ]]
    [[ $(field "$next.offset") == 116 && $(field "$next.value") == 21 ]]
}
check_panel_log() {
    local result=$1
    check_panel_command 513 21269
    case $suffix in
        link|link-timer|sleep) check_panel_command 515 10245 ;;
    esac
    if [[ $suffix == sleep ]]; then check_panel_command 517 4101; fi
}
check_after_dsi() {
    local trace start i value word=0 reads=41 state=empty entries=515
    case $suffix in
        link|link-timer) state=linkEmpty; entries=517 ;;
        sleep) state=sleepEmpty; entries=519 ;;
    esac
    [[ $(field dsi.panel.offCommand) == "$state" && $(field dsi.log) == "$entries" ]]
    check_panel_log "$(print -r -- "$result" | plutil -extract dsi.log json -o - -)"
    case $suffix in
        dsi) [[ $(field accessIPA) == 0x2300489b8 && $(field pipe.pending.window) == 0 ]] ;;
        mode) [[ $(field accessIPA) == 0x230897f8c && $(field pipe.pending.store) == 0 ]] ;;
        masks) [[ $(field accessIPA) == 0x230845004 && $(field pipe.pending.window) == 1 ]] ;;
        bank-zero) [[ $(field accessIPA) == 0x23084892c && $(field pipe.pending.store) == 64 ]] ;;
        bank-idle|bank-timer|bank-echo)
            absent pipe.pending
            absent accessIPA
            [[ $(field timerDelivery.budget) == 16 && $(field physicalTimerControl) == 1 ]]
            [[ $(field timerDelivery.disables) == "$(field timerDelivery.claims)" ]] ;;
        bank-prior)
            [[ $(field accessIPA) == 0x230848024 && $(field pipe.pending.store) == 536903680 ]]
            [[ $(field pipe.pending.window) == 1 && $(field pipe.pending.width) == 4 ]] ;;
        bank-control)
            [[ $(field accessIPA) == 0x230984010 && $(field pipe.pending.store) == 0 ]]
            [[ $(field pipe.pending.window) == 1 && $(field pipe.pending.width) == 4 ]] ;;
        bank-writes|m3-zero)
            [[ $(field accessIPA) == 0x2301d405c && $(field pipe.pending.window) == 0 ]]
            absent pipe.pending.store ;;
        m3-echo)
            [[ $(field accessIPA) == 0x2309d405c && $(field pipe.pending.window) == 1 ]]
            [[ $(field pipe.pending.store) == 131072 ]] ;;
        m3-cycle)
            [[ $(field accessIPA) == 0x230911000 && $(field pipe.pending.window) == 1 ]]
            absent pipe.powerTable
            absent pipe.pending.store ;;
        table-*)
            [[ $(field accessIPA) == 0x230915e6c && $(field pipe.pending.window) == 1 ]]
            [[ $(field pipe.pending.offset) == 1138284 && $(field pipe.pending.width) == 4 ]]
            absent pipe.powerTable.tailReads
            check_power_table "$(print -r -- "$result" | plutil -extract pipe.powerTable json -o - -)" "${suffix#table-}"
            absent pipe.pending.store ;;
        tail-zero|link|link-timer|sleep)
            absent pipe.pending
            check_power_table "$(print -r -- "$result" | plutil -extract pipe.powerTable json -o - -)" last
            [[ $(field pipe.powerTable.tailReads) == 228 ]]
            case $suffix in
                tail-zero|link-timer)
                    value=10245
                    if [[ $suffix == link-timer ]]; then value=4101; fi
                    [[ $(field accessIPA) == 0x23100006c && $(field dsi.pending.offset) == 108 ]]
                    [[ $(field dsi.pending.width) == 4 && $(field dsi.pending.store) == "$value" ]] ;;
                link)
                    absent accessIPA
                    [[ $(field physicalTimerControl) == 1 ]] ;;
                sleep)
                    [[ $(field accessIPA) == 0x2310000c4 && $(field dsi.pending.offset) == 196 ]]
                    [[ $(field dsi.pending.width) == 4 && $(field dsi.pending.store) == 0 ]] ;;
            esac ;;
    esac
    case $suffix in
        bank-timer) reads=$size ;;
        bank-echo) word=64 ;;
        bank-prior|bank-control|bank-writes|m3-*|table-*|tail-zero|link|link-timer|sleep)
            for i in 205 206; do
                [[ $(field "pipe.log.$i.offset") == 297260 && $(field "pipe.log.$i.window") == 1 ]]
                [[ $(field "pipe.log.$i.write") == true && $(field "pipe.log.$i.value") == 81 ]]
            done
            word=81 ;;
    esac
    trace=$(print -r -- "$result" | plutil -extract pipe.offIRQ.log json -o - -)
    local result=$trace
    if (( size >= 30 )); then
        [[ $(field 28.offset) == 297400 && $(field 29.offset) == 294972 ]]
    fi
    if (( size >= 35 )); then
        for i start in 30 622476 31 1605516 32 1048460 33 1187724 34 284772; do
            [[ $(field "$i.window") == 1 && $(field "$i.offset") == "$start" ]]
            [[ $(field "$i.write") == true && $(field "$i.value") == 0 ]]
        done
    fi
    if (( size >= 39 )); then
        [[ $(field 36.offset) == 297400 && $(field 36.value) == 0 && $(field 36.window) == 1 ]]
    fi
    if (( size >= 41 )); then
        [[ $(field 39.offset) == 297260 && $(field 39.value) == 64 && $(field 39.write) == true ]]
        for ((i=40; i<reads; ++i)); do
            [[ $(field "$i.offset") == 297264 && $(field "$i.window") == 1 ]]
            [[ $(field "$i.write") == false && $(field "$i.value") == "$word" ]]
        done
        if (( word == 81 && size >= 42 )); then
            [[ $(field 41.offset) == 294948 && $(field 41.window) == 1 ]]
            [[ $(field 41.write) == true && $(field 41.value) == 536903680 ]]
        fi
        if (( word == 81 && size >= 47 )); then
            for i start value in 42 1589264 0 43 1589268 0 44 1916936 2 45 1917000 0 46 1917020 131073; do
                [[ $(field "$i.offset") == "$start" && $(field "$i.window") == 1 ]]
                [[ $(field "$i.write") == true && $(field "$i.value") == "$value" ]]
            done
            if (( size >= 48 )); then
                value=131073
                if [[ $suffix == m3-zero ]]; then value=0; fi
                [[ $(field 47.offset) == 1917020 && $(field 47.window) == 0 ]]
                [[ $(field 47.write) == false && $(field 47.value) == "$value" ]]
            fi
            if (( size == 52 )); then
                for i start value in 48 1917020 131072 49 1917008 131073 51 1917008 131072; do
                    [[ $(field "$i.offset") == "$start" && $(field "$i.window") == 1 ]]
                    [[ $(field "$i.write") == true && $(field "$i.value") == "$value" ]]
                done
                [[ $(field 50.offset) == 1917008 && $(field 50.window) == 0 ]]
                [[ $(field 50.write) == false && $(field 50.value) == 131073 ]]
            fi
        fi
    fi
}
for count in 2 83; do
    probe=dcp-display-off
    control=$("$lab" "$probe" "$inputs" "$count")
    expected=$(prior "$control")
    for suffix step size stop pc in \
            zero zero 5 wait 8996 irq bit10 8 memoryRead 2204004 read read 9 memoryWrite 985372 \
            controls controls 27 memoryRead 2204004 status status 28 memoryWrite 755504 \
            dsi status 28 memoryRead 1751204 mode status 30 memoryWrite 1399528 \
            masks status 35 memoryRead 2196292 bank-zero status 39 memoryWrite 1750668 \
            bank-idle status 41 wait 8996 bank-timer status 41 wait 8996 bank-echo status 41 wait 8996 \
            bank-prior status 41 memoryWrite 1752632 bank-control status 42 memoryWrite 2162328 \
            bank-writes status 47 memoryRead 1340392 m3-zero status 48 memoryRead 1340392 \
            m3-echo status 48 memoryWrite 1340600 m3-cycle status 52 memoryRead 1608928 \
            table-first status 52 memoryRead 1609008 table-last status 52 memoryRead 1609008 \
            table-zero status 52 memoryRead 1609008 tail-zero status 52 memoryWrite 755504 \
            link status 52 wait 8996 link-timer status 52 memoryWrite 755504 sleep status 52 memoryWrite 768364; do
        probe=dcp-display-off-$suffix
        result=$("$lab" "$probe" "$inputs" "$count")
        if [[ $suffix == bank-timer ]]; then
            start=$(field timerDelivery.offStart)
            (( start > 0 && start < 16 && $(field timerDelivery.claims) == 16 ))
            (( size += 16 - start ))
        elif [[ $suffix == link-timer || $suffix == sleep ]]; then
            start=$(field timerDelivery.offStart)
            (( start > 0 && start < 16 && $(field timerDelivery.budget) == 16 ))
            (( $(field timerDelivery.claims) == start + 1 && $(field timerDelivery.disables) == start + 1 ))
        else
            absent timerDelivery.offStart
        fi
        if [[ $suffix == sleep ]]; then
            [[ $(field timerDelivery.sleepTicks) == 1 ]]
        else
            absent timerDelivery.sleepTicks
        fi
        if [[ $step == status && $suffix != status ]]; then
            check_after_dsi
            actual=$(prior "$result" after)
        else
            actual=$(prior "$result")
        fi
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
        case $suffix in
            status|tail-zero|link-timer|sleep) ;;
            *) absent dsi.pending ;;
        esac
        print "$probe recorded $size IRQ accesses after $count swaps without a power reply"
    done
done
