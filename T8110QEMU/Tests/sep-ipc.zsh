#!/bin/zsh
set -euo pipefail
cd "${0:a:h:h}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/t8110-ipc.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
sed -n '/^static void t8110_sep_rx_bh(/,/^}/p; /^static void t8110_sep_tx_bh(/,/^}/p' \
    hw/arm/apple-silicon/t8110.c > "$tmp/sep-bh.inc"
clang -std=c11 -Wall -Wextra -Werror -Iinclude -I"$tmp" Tests/sep-ipc.c -o "$tmp/test"
"$tmp/test"
clang -std=c11 -Wall -Wextra -Werror -Iinclude -framework Hypervisor \
    Tests/sep-worker-ipc.c -o "$tmp/worker-test"
"$tmp/worker-test"
