#!/bin/zsh
set -euo pipefail
src=${0:a:h}
out=${1:A}
[[ -n "${1:-}" && ! -e "$out" ]]
app="$out/Payload/FrameReceipt.app"
mkdir -p "$app"
cp "$src/Info.plist" "$app/"
rate=${2:-10}
[[ "$rate" == 10 || "$rate" == 20 ]]
plutil -replace FrameReceiptFPS -integer "$rate" "$app/Info.plist"
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=17.0 -fobjc-arc \
    -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" "$src/main.m" \
    -framework UIKit -framework Metal -framework QuartzCore -framework Foundation -o "$app/FrameReceipt"
codesign --sign - "$app"
codesign --verify --strict "$app"
(cd "$out" && /usr/bin/zip -qr FrameReceipt.ipa Payload)
