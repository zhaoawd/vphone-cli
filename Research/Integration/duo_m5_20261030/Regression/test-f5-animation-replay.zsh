#!/bin/zsh
# Replay archived Duo runs without booting or modifying a VM.
set -euo pipefail
reg=${0:a:h}
archive=${1:?Usage: test-f5-animation-replay.zsh <original .build directory> <new output directory>}
archive=${archive:A}
out=${2:?Expected a new output directory}
out=${out:A}
mkdir "$out"
swiftc -parse-as-library "$reg/F5AnimationFrames.swift" -o "$out/read-frames"
formal="$archive/duo-opening-switch-20261119"
probe="$archive/duo-opening-aux-after-black-20261119/watch-recording-1"
paired="$archive/duo-opening-aux-transaction-20261119/watch-recording-1"
for n in 1 2 3; do
    round="$formal/watch-recording-$n/round-1"
    references=()
    if (( n == 3 )); then
        references=("$round/motion/samples/0-2-open/guest-18.png" "$round/motion/samples/0-2-open/guest-19.png")
    fi
    "$out/read-frames" "$round" "${references[@]}" > "$out/formal$n.json"
done
"$out/read-frames" "$paired/round-1" "$paired/adjacent-0-2-open-504/second-guest.png" > "$out/paired.json"

# The commit log identifies this LCD surface as 1398 x 2034 BGRA.
digest=4c623c3777dc062a52c15dabaced671e568d9e397258330fcb779253d8e58f52
node --input-type=module - "$probe/commit-pixels/$digest.z" "$digest" "$out/earlier.bgra" <<'JS'
import fs from 'node:fs';
import {inflateSync} from 'node:zlib';
import {createHash} from 'node:crypto';
const [file, hash, output] = process.argv.slice(2);
const pixels = inflateSync(fs.readFileSync(file));
if (pixels.length !== 1398 * 2034 * 4 || createHash('sha256').update(pixels).digest('hex') !== hash)
    throw Error('LCD commit pixels do not match the recorded surface');
fs.writeFileSync(output, pixels);
JS
ffmpeg -v error -f rawvideo -pixel_format bgra -video_size 1398x2034 -i "$out/earlier.bgra" -frames:v 1 "$out/earlier.png"
"$out/read-frames" "$probe/round-1" "$out/earlier.png" "$probe/paired-0-1-open-51/second-guest.png" \
    "$probe/paired-0-1-open-51/second_content-guest.png" > "$out/probe.json"

jq -e '[.intervals[0].samples[] | select(.source=="movie") | .tick] == [45,45,45,45,45,45,45]' "$out/formal1.json"
jq -e '[.intervals[0].samples[] | select(.source=="movie") | .tick] == [null,null,null,null,null,null]' "$out/formal2.json"
jq -e '([.intervals[0].samples[] | .tick] == [190,190,190,190,190,190,190,191,193]) and
    ([.intervals[0].pageReceipts[].tick] == [191,192]) and ([.references[].tick] == [190,191])' "$out/formal3.json"
jq -e '(.references[0].tick == 184) and ([.intervals[0].samples[] | select(.source=="movie_after") | .tick][0] == 184)' "$out/paired.json"
jq -e '([.references[].tick] == [45,46,46]) and
    ([.intervals[0].samples[] | select(.source=="movie") | .tick] == [46,46,46,46,46,46,46]) and
    ([.intervals[0].samples[] | select(.source=="movie_after") | .tick][0] == 45)' "$out/probe.json"
