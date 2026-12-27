#!/bin/zsh
set -euo pipefail

out=${1:a}
inputs=${2:a}
cd "${0:a:h}"
probes=(gfx-asc-control gfx-asc-timer gfx-asc-ipi gfx-asc-mailbox gfx-asc-aon0 gfx-asc-aon1)
rounds=1
case "${3:-}" in
    '') probes=(gfx-mmio-map "${probes[@]}" gfx-asc-cpu gfx-asc-svc) ;;
    --repeat) rounds=50 ;;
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
        if [[ -z "${first[$probe]-}" ]]; then
            first[$probe]=$report
        elif [[ "$report" != "${first[$probe]}" ]]; then
            print -u2 -r -- "$probe round $run differs from the first valid pair"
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
