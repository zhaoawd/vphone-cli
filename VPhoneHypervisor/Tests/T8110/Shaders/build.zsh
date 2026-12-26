#!/bin/zsh
set -euo pipefail

# Compile our own test programs only. Xcode may mount the Metal toolchain on demand.
src=${0:a:h}
out=${1:a}
compiler=$(xcrun -sdk iphoneos metal --version)
tools=$(printf '%s\n' "$compiler" | sed -n 's/^InstalledDir: //p')
if [[ ! -x "$tools/metal-tt" ]]; then
    print -u2 "The optional Xcode Metal Toolchain is required for G14P compilation."
    exit 1
fi
mkdir -p "$out"
cd "$out"
"$tools/metal" -target air64-apple-ios27.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -fmodules-cache-path="$out/modules" -std=metal3.2 -c "$src/Arithmetic.metal" -o Arithmetic.air
"$tools/metallib" Arithmetic.air -o Arithmetic.metallib
for function_name in vphone_double vphone_solid vphone_scale vphone_sum vphone_limit vphone_clamp; do
    sed "s/@FUNCTION@/$function_name/g" "$src/Compute.mtlp-json.in" > "$function_name.mtlp-json"
    "$tools/metal-tt" -target air64-apple-ios27.0 -arch applegpu_g14p -disable-disk-cache \
        "$function_name.mtlp-json" -o "$function_name.gpulib"
done

"$tools/metal" -target air64-apple-ios27.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -fmodules-cache-path="$out/modules" -std=metal3.2 -c "$src/Triangle.metal" -o Triangle.air
"$tools/metallib" Triangle.air -o Triangle.metallib
for pair in clip:amber clip:cyan color:fill clip:read uv:tex uv:fade uv:tint uv:mix color:wash color:pre uv:reverse color:cap; do
    vertex=${pair%:*}
    fragment=${pair#*:}
    sed "s/@VERTEX@/vphone_$vertex/g;s/@FUNCTION@/vphone_$fragment/g" "$src/Render.mtlp-json.in" > "draw_$fragment.mtlp-json"
    "$tools/metal-tt" -target air64-apple-ios27.0 -arch applegpu_g14p -disable-disk-cache \
        "draw_$fragment.mtlp-json" -o "draw_$fragment.gpulib"
done
