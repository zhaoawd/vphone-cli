#!/bin/zsh
set -euo pipefail

out=${1:a}
inputs=${2:a}
cd "${0:a:h}"
probes=(gfx-asc-control gfx-asc-timer gfx-asc-ipi gfx-asc-mailbox gfx-asc-aon0 gfx-asc-aon1)
h5=(gfx-asc-cpu gfx-asc-svc gfx-asc-fifo)
hello=(gfx-asc-receive gfx-asc-reply)
irq=(gfx-asc-held gfx-asc-irq gfx-asc-claim-read)
inbox=(gfx-asc-adjacent gfx-asc-event gfx-asc-status gfx-asc-inbox)
pages=(gfx-map-counter gfx-map-status gfx-map-send gfx-map-reply gfx-map-vector)
timed=(gfx-asc-fifo "${hello[@]}" "${irq[@]}" "${inbox[@]}" "${pages[@]}")
rounds=1
case "${3:-}" in
    '') probes=(gfx-mmio-map "${probes[@]}" "${h5[@]}" "${hello[@]}" "${irq[@]}" "${inbox[@]}" "${pages[@]}") ;;
    --repeat) rounds=50 ;;
    --repeat-h5) rounds=50; probes=("${h5[@]}") ;;
    --repeat-hello) rounds=50; probes=(gfx-asc-fifo "${hello[@]}") ;;
    --repeat-irq) rounds=50; probes=("${irq[@]}") ;;
    --repeat-inbox) rounds=50; probes=("${inbox[@]}") ;;
    --repeat-map) rounds=50; probes=("${pages[@]}") ;;
    *) exit 2 ;;
esac

typeset -A first matches
failed=0
for ((run=1; run<=rounds; ++run)); do
    for probe in "${probes[@]}"; do
        if ! report=$("$out/vphone-t8110-lab" "$probe" "$inputs") ||
            ! print -r -- "$report" | "$out/T8110Tests" --gfx-observation "$probe" >/dev/null; then
            print -u2 -r -- "$probe round $run failed validation"
            failed=$((failed+1))
            continue
        fi
        # Each FIFO probe reads the counter at least twice. Check both
        # members above before excluding their durations from equality.
        if (( rounds > 1 && ${timed[(Ie)$probe]} )); then
            report=$(print -r -- "$report" | sed -E 's/^    "counterTicks" : [0-9]+,$/    "counterTicks" : 0,/')
        fi
        if [[ -z "${first[$probe]-}" ]]; then
            first[$probe]=$report
        elif [[ "$report" != "${first[$probe]}" ]]; then
            print -u2 -r -- "$probe round $run differs from the first valid pair"
            # Retain the first changed fields even on a successful exit.
            diff -u <(print -r -- "${first[$probe]}") <(print -r -- "$report") \
                | sed -n '3,26p' >&2 || :
            failed=$((failed+1))
            continue
        fi
        matches[$probe]=$((${matches[$probe]:-0}+1))
    done
done
for probe in "${probes[@]}"; do
    print -r -- "$probe checked ${matches[$probe]:-0}/$rounds matching a000/b000 pairs"
done
(( failed == 0 ))
