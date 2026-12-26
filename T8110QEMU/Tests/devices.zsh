#!/bin/zsh
set -euo pipefail

tests=${0:a:h}
machine="$tests/../hw/arm/apple-silicon/t8110.c"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/t8110-devices.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

# Compile the machine's MMIO handlers with a minimal host bus, without QEMU.
sed -n '/^#define T8110_DRAM_BASE /p; /^#define T8110_SHADOW_BASE /p' \
    "$tests/../include/hw/arm/apple-silicon/t8110.h" > "$tmp/devices.inc"
sed -n '
    /^typedef struct T8110SPMIState {/,/^} T8110SPMIState;/p
    /^static void spmi_push_rsp(/,/^};/p
    /^typedef struct SimpleVirtioBlkState {/,/^} SimpleVirtioBlkState;/p
    /^typedef struct SimpleVirtioSegment {/,/^};/p
    /^static uint64_t t8110_dram_size(/,/^}/p
' "$machine" >> "$tmp/devices.inc"

"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -I"$tmp" "$tests/devices.c" -o "$tmp/devices"
"$tmp/devices"
