#!/bin/zsh
set -euo pipefail

daemon="${0:a:h:h}"
temporary="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/vphone-tcc-tests.XXXXXX")"
trap '/bin/rm -rf "$temporary"' EXIT

/usr/bin/xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror \
    -framework Foundation -lsqlite3 \
    "$daemon/Native/vphoned_tcc.m" "$daemon/Tests/TCCTests.m" \
    -o "$temporary/tcc-tests"
"$temporary/tcc-tests"
