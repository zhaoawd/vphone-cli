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
    local mode=$1 frames=$2 vertices=$3 result
    shift 3
    local programs=$((1 + $#))
    if [[ $vertices == generated ]]; then set -- "$@" --computed-vertices; fi
    result=$("$lab" "$mode" "$inputs" "$compute" "$texture" "$frames" "$@")
    if [[ $vertices == generated ]]; then
        (( $(sequence_field guest.submittedCompute) == 2 ))
        (( $(sequence_field guest.submittedCompute.1.threads) == 576 ))
        (( $(sequence_field guest.submittedCompute.1.outputBytes) == 9216 ))
    else
        (( $(sequence_field guest.submittedCompute) == 1 ))
    fi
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
    print "$mode completed $frames frames with $vertices positions, $programs program(s) and modeled DCP swaps"
}
for positions in inline generated; do
    check_frame_sequence frames 6 "$positions"
    check_frame_sequence frames-metal 260 "$positions"
    if (( ${#background} )); then
        check_frame_sequence frames 6 "$positions" "${background[@]}"
        check_frame_sequence frames-metal 260 "$positions" "${background[@]}"
    fi
done
