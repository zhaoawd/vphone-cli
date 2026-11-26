#!/bin/zsh
# Replay stationary controls and the first paired WindowServer/MOV failure.
set -euo pipefail
reg=${0:a:h}
lab=${1:?Expected the duo26 archive}
out=${2:?Expected a new output directory}
mkdir "$out"
swiftc -parse-as-library "$reg/F5AnimationFrames.swift" -o "$out/read"
for run in 1 2 3 profiler xctrace control; do
    round="$lab/runs/watch-recording-c26-$run/round-1"
    node "$reg/f5-pre-request-report.mjs" "$round" > "$out/before-$run.json"
    jq -e '.trials|length==6' "$out/before-$run.json" >/dev/null
done
jq -es 'map([.trials[] | select(.repeatedMovieLuma|length>0) | .name]) ==
    [["0-2-open"],["0-2-open"],[],["0-2-open"],["0-2-open"],[]]' \
    "$out"/before-{1,2,3,profiler,xctrace,control}.json
for run in 2 profiler xctrace; do
    round="$lab/runs/watch-recording-c26-$run/round-1"
    "$out/read" "$round" --report "$out/before-$run.json" > "$out/digits-$run.json"
done
jq -es 'map(.intervals[0].samples | {movie: ([.[]|select(.source=="movie")|.tick]|unique),
    native:[.[]|select(.source|startswith("outgoing/"))|.tick]}) ==
    [{movie:[168],native:[169]},{movie:[168],native:[169]},{movie:[167],native:[168]}]' \
    "$out"/digits-{2,profiler,xctrace}.json

round="$lab/runs/watch-recording-c26-window2/round-1"
node "$reg/f5-window-intervals.mjs" "$round" "$round/source-report.json" > "$out/windows.json"
jq -e '(.intervals|length)==1 and .intervals[0].trial=="0-1-open" and
    ([.intervals[0].events[]|select(.file!=null)]|length)==14' "$out/windows.json"
files=()
while IFS= read -r file; do
    src="$round/../window/$file"
    crop=$(ffmpeg -nostdin -hide_banner -loop 1 -i "$src" -t 0.17 -vf cropdetect=limit=8:round=2 -f null - 2>&1 |
        rg -o 'crop=[0-9:]+' | tail -1)
    [[ "$crop" == crop=458:718:0:0 ]]
    dst="$out/${file:r}.png"
    ffmpeg -nostdin -v error -i "$src" -vf "$crop" -frames:v 1 "$dst"
    files+=("$dst")
done < <(jq -r '.intervals[].events[]|select(.file!=null)|.file' "$out/windows.json")
"$out/read" "$round" --window-references "${files[@]}" > "$out/paired.json"
jq -e '(.references|length)==14 and all(.references[];.tick==46) and
    ([.intervals[0].samples[]|select(.source=="movie")|.tick]==[46,46,46,46,46,46,46,46])' "$out/paired.json"

# During two warm-profiler intervals, verify recognizable Home Screen labels
# in the window, MOV and inner PNG. The Safari canvas is a negative control.
round="$lab/runs/watch-recording-c26-window3/round-1"
node "$reg/f5-window-intervals.mjs" "$round" "$round/source-report.json" > "$out/warm-windows.json"
images=()
for trial in 0-1-open 0-2-open; do
    midpoint=$(jq -er --arg t "$trial" '.intervals[]|select(.trial==$t)|(.start+.end)/2' "$out/warm-windows.json")
    window=$(jq -er --arg t "$trial" --argjson pts "$midpoint" \
        '.intervals[]|select(.trial==$t)|[.events[]|select(.file!=null and .pts<=$pts)]|last.file' "$out/warm-windows.json")
    native=$(jq -er --arg t "$trial" '.trials[]|select(.name==$t)|.repeatedMovieLuma[0].containedGuestRequests[0].file' "$round/source-report.json")
    ffmpeg -v error -ss "$midpoint" -i "$round/recording.mov" -frames:v 1 "$out/$trial-movie.png"
    images+=("$round/../window/$window" "$out/$trial-movie.png" "$round/motion/samples/$trial/$native")
done
swift "$reg/F5HomeScreenLabels.swift" "$out/window-389.png" "${images[@]}" > "$out/labels.json"
jq -e 'length==7 and .[0].labels==[] and all(.[1:][]; (.labels|length)>=3)' "$out/labels.json"

for n in 1 2 3; do
    round="$lab/runs/watch-recording-c26-$n/round-1"
    node "$reg/f5-opening-native-windows.mjs" "$round" > "$out/inner-$n.json"
    while IFS= read -r index; do
        ffmpeg -nostdin -v error -i "$round/recording.mov" -vf "select=eq(n\,$index)" -frames:v 1 "$out/formal-$n-$index.png"
    done < <(jq -r '[.[].movieFrames[].index]|unique[]' "$out/inner-$n.json")
done
native=("${(@f)$(jq -r '.[].file' "$out"/inner-{1,2,3}.json)}")
swift "$reg/F5HomeScreenLabels.swift" "${native[@]}" "$out"/formal-*.png > "$out/formal-labels.json"
jq -e '[.[]|select(.file|contains("/motion/samples/"))] | length==7 and
    (map(select((.labels|length)>=3))|length)==4' "$out/formal-labels.json"
jq -e '[.[]|select(.file|contains("/motion/samples/")|not)] | length==18 and
    (map(select((.labels|length)>=3))|length)==15' "$out/formal-labels.json"
node --input-type=module - "$lab" "$out" <<'JS'
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
const [lab, out] = process.argv.slice(2);
const read = file => JSON.parse(fs.readFileSync(file));
const labels = new Map(read(path.join(out, 'formal-labels.json')).map(r => [r.file, r.labels]));
const passedWithHome = new Set();
for (const n of [1, 2, 3]) {
    const report = read(path.join(lab, 'runs', 'watch-recording-c26-' + n, 'round-1/source-report.json'));
    for (const sample of read(path.join(out, 'inner-' + n + '.json'))) {
        if (sample.movieFrames.some(({index}) => labels.get(path.join(out, 'formal-' + n + '-' + index + '.png')).length >= 3)) {
            assert.deepEqual(report.trials.find(trial => trial.name === sample.trial).failures, []);
            passedWithHome.add(n + '/' + sample.trial);
        }
    }
}
assert.equal(passedWithHome.size, 6);
JS
