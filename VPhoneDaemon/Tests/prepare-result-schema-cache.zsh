#!/bin/zsh
set -euo pipefail

package=${1:-${0:a:h}/ResultSchema}
cd -P -- "$package"
build="$PWD/.build"
marker="$build/.result-schema-location"

if [[ ! -d "$build" ]]; then
    mkdir -p "$build"
    print 'ResultSchema cache: cold build'
elif [[ -f "$marker" && "$(<"$marker")" == "$build" ]]; then
    print 'ResultSchema cache: reused Release build at the same checkout path'
else
    # Swift and Clang embed the physical path in modules and build plans. Git
    # checkouts also reference the bare repositories by absolute path.
    for entry in "$build"/*(DN); do
        [[ ${entry:t} == repositories ]] || rm -rf -- "$entry"
    done
    print 'ResultSchema cache: reusing only Git repositories at a new checkout path'
fi
print -r -- "$build" > "$marker"
