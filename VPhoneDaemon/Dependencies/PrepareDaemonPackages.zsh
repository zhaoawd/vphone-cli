#!/bin/zsh
# vphone-tier: build
set -euo pipefail
packages=${1:A}
resolved=${2:A}
patch="${0:a:h}/Patches/icli-1.0.0-container-app-extensions.patch"
key=$(cat "$resolved" "$patch" | shasum -a 256 | cut -d' ' -f1)
cache="${packages:h}/PatchedPackages"
target="$cache/$key/SourcePackages"

# Keep Xcode's versioned checkout intact. Publish the patched copy only after
# git has applied the full patch. iOS and tvOS compile the same sources.
mkdir -p "$cache"
zmodload zsh/system
touch "$cache/.prepare.lock"
zsystem flock -f lock_fd "$cache/.prepare.lock"
if [[ ! -d "$target" ]]; then
    work=$(mktemp -d "$cache/prepare.XXXXXXXX")
    trap 'rm -rf "$work"' EXIT
    cp -R "$packages" "$work/SourcePackages"
    git -C "$work/SourcePackages/checkouts/icli" apply "$patch"
    mkdir -p "${target:h}"
    mv "$work/SourcePackages" "$target"
fi
print -r -- "$target"
