#!/bin/zsh
set -euo pipefail

root="${0:a:h:h}"
test_bin=$(mktemp "${TMPDIR:-/tmp}/t8110-worker-init.XXXXXXXX")
trap 'rm -f "$test_bin"' EXIT

/usr/bin/clang -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.2 \
    -I"$root/include" -framework Hypervisor "$root/Tests/worker-init.c" -o "$test_bin"

for fault in ap-dram work-ram context storage tz0 rom early ram hv-dram hv-work hv-runtime; do
    if ! diagnostics=$("$test_bin" "$fault" "$root/Tests/worker-init.c" 2>&1); then
        print -ru2 -- "$fault failed: $diagnostics"
        exit 1
    fi
done
print "PASS: SEP worker startup failures"
