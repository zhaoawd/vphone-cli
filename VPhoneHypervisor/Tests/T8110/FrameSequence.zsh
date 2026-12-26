#!/bin/zsh
set -euo pipefail

lab=${1:a}
inputs=${2:a}
compute=${3:a}
texture=${4:a}
cd "${0:a:h}"
sequence_field() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
for mode in frames frames-metal; do
    frames=6
    if [[ $mode == frames-metal ]]; then frames=260; fi
    result=$("$lab" "$mode" "$inputs" "$compute" "$texture" "$frames")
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
        (( $(sequence_field pipelineHits) == frames - 1 ))
        (( $(sequence_field textureUploads) == 4 ))
        (( $(sequence_field textureHits) == 5 * frames - 4 ))
        (( $(sequence_field privateAllocations) == 2 ))
        (( $(sequence_field privateReuses) == 2 * (frames - 1) ))
        (( $(sequence_field comparisons) >= 7 ))
        (( $(sequence_field maxReferenceError) <= 1 ))
    fi
    print "$mode completed $frames successive draws and DCP swaps"
done
