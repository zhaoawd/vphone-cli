#!/bin/zsh
# vphone-tier: build
set -euo pipefail
tests=${0:a:h}
out="$tests/../../.build/touchscreen-tests"
mkdir -p "$out"
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -framework Foundation "$tests/TouchscreenTests.m" -o "$out/touchscreen-tests"
"$out/touchscreen-tests"
