#!/bin/zsh
set -euo pipefail

# Compare complete offline maps with the retained D16AP reports. Do not
# enter the live AP observations in APEntry.zsh or overwrite a reference.
lab=${1:a}
inputs=${2:a}
manifest=${0:a:h}/APMaps.sha256
out=$(mktemp -d "${TMPDIR:-/tmp}/t8110-ap-maps.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
cd "$out"
while read -r digest report; do
    "$lab" "${report%%.*}" "$inputs" > "$report"
done < "$manifest"
shasum -a 256 -c "$manifest"
