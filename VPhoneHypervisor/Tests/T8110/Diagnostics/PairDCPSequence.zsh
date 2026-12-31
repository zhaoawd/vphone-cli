#!/bin/zsh
set -euo pipefail
here=${0:A:h}

# The existing volume script calls this file as its lab. Only a successful
# 1,024-frame command gets a second run, serially on the same test image.
if [[ ${1:-} != --pair && -n ${T8110_PAIR_BIN:-} ]]; then
    recorder=$T8110_PAIR_BIN/RecordDCP
    if [[ $1 == dcp-frames-metal && ${5:-} == 1024 ]]; then
        "$recorder" "$@" || exit $?
        export T8110_RECORD_LAB="$T8110_PAIR_LAB" T8110_RECORD_DIR="$T8110_PAIR_DIR"
        exec "$recorder" "$@" >/dev/null
    else
        exec "$recorder" "$@"
    fi
fi

if [[ ${1:-} != --pair || $# != 7 ]]; then
    print -ru2 -- "usage: ${0:t} --pair bin-directory first-lab second-lab inputs shaders new-results-directory"
    exit 64
fi
export T8110_PAIR_BIN=${2:A} T8110_RECORD_LAB=${3:A} T8110_PAIR_LAB=${4:A} T8110_SHADERS=${6:A}
inputs=${5:A}
out=${7:A}
export T8110_RECORD_DIR="$out/first" T8110_PAIR_DIR="$out/second"
unset T8110_LIVE_GFX_INPUTS T8110_LIVE_DCP_INPUTS T8110_DCP_TIMING
mkdir "$out"
mkdir "$T8110_RECORD_DIR" "$T8110_PAIR_DIR"
zsh "$here/../StorageVolume.zsh" "${0:A}" "$inputs" --sequence
"$T8110_PAIR_BIN/CompareDCPSequence" "$T8110_RECORD_DIR" "$T8110_PAIR_DIR" | tee "$out/pairs.txt"
