#!/bin/zsh
set -euo pipefail
cd "${0:a:h:h}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/t8110-psci.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
# Build the production PSCI handler against a single-owner BQL.
sed -n '/^static bool ohv_handle_psci(/,/^}/p' accel/ohv/ohv-all.c > "$tmp/psci.inc"
clang -std=c11 -Wall -Wextra -Werror -I"$tmp" Tests/psci.c -o "$tmp/test"
"$tmp/test"
