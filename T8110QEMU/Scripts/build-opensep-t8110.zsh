#!/bin/zsh
# Build OpenSEP.bin for PLATFORM=t8110 (A15 Bionic — iPhone 13 mini / D16AP)
# from pinned OpenSEP commit bcb8aadee76e90c4318550d278f1921bd0d28c62.
set -euo pipefail

opensep_src="${OPENSEP_SRC_DIR:-/tmp/t8110-OpenSEP}"
out_bin="${1:-$opensep_src/build/OpenSEP.bin}"

llvm_bin="/opt/homebrew/opt/llvm/bin"
lld_bin="/opt/homebrew/opt/lld/bin"
if [[ ! -x "$llvm_bin/clang" || ! -x "$lld_bin/ld.lld" ]]; then
    print -u2 "Missing Homebrew llvm/lld at $llvm_bin / $lld_bin"
    exit 1
fi

if [[ ! -d "$opensep_src" ]]; then
    print -u2 "Missing OpenSEP source directory at $opensep_src"
    exit 1
fi

export PATH="$llvm_bin:$lld_bin:/opt/homebrew/bin:$PATH"
make -C "$opensep_src" clean >/dev/null
make -C "$opensep_src" PLATFORM=t8110 CC="$llvm_bin/clang" LD="$lld_bin/ld.lld" OBJCOPY="$llvm_bin/llvm-objcopy"

if [[ "$out_bin" != "$opensep_src/build/OpenSEP.bin" ]]; then
    mkdir -p "${out_bin:h}"
    cp -f "$opensep_src/build/OpenSEP.bin" "$out_bin"
fi

/usr/bin/shasum -a 256 "$out_bin"
