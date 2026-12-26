#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
compute=${3:a}
texture=${4:a}
background=()
if (( $# == 5 )); then background=("${5:a}"); fi
cd "${0:a:h}"
sequence_field() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
function check_frame_sequence() {
    local mode=$1 frames=$2 result
    shift 2
    local programs=$((1 + $#))
    result=$("$lab" "$mode" "$inputs" "$compute" "$texture" "$frames" "$@")
    (( $(sequence_field frames) == frames ))
    (( $(sequence_field frameChanges) == frames - 1 ))
    (( $(sequence_field guest.irqCount) == 2 + 2 * frames ))
    (( $(sequence_field guest.timerCount) == 2 ))
    (( $(sequence_field guest.displaySwap.id) == frames ))
    (( $(sequence_field guest.displaySwap.messages) == 2 + 3 * frames ))
    (( $(sequence_field guest.displaySwap.width) == 1125 && $(sequence_field guest.displaySwap.height) == 2436 ))
    (( $(sequence_field guest.graphicsCompletion.0.stamp) == 256 * (frames + 2) ))
    (( $(sequence_field guest.graphicsCompletion.1.stamp) == 256 * (frames + 3) ))
    if [[ $mode == frames-metal ]]; then
        (( $(sequence_field surfaceChecks) == frames ))
        (( $(sequence_field distinctSurfaces) > 0 && $(sequence_field distinctSurfaces) < frames ))
        (( $(sequence_field privateDraws) == frames * programs ))
        (( $(sequence_field pipelineHits) == (frames - 1) * programs ))
        (( $(sequence_field textureUploads) == 4 ))
        (( $(sequence_field textureHits) == 5 * frames - 4 ))
        (( $(sequence_field privateAllocations) == 2 ))
        (( $(sequence_field privateReuses) == 2 * (frames - 1) ))
        (( $(sequence_field comparisons) >= 7 ))
        (( $(sequence_field maxReferenceError) <= 1 ))
    fi
    print "$mode completed $frames frames with $programs program(s) and modeled DCP swaps"
}
check_frame_sequence frames 6
check_frame_sequence frames-metal 260
if (( ${#background} )); then
    check_frame_sequence frames 6 "${background[@]}"
    check_frame_sequence frames-metal 260 "${background[@]}"
fi
