// Select WindowServer events on the MOV timeline. Keep events with no pixels.
import fs from 'node:fs';
import path from 'node:path';
const [round, reportFile] = process.argv.slice(2);
if (!reportFile) throw Error('Expected <round-1> <interval report>');
const read = name => JSON.parse(fs.readFileSync(path.join(round, name)));
const clock = read('motion/samples/clock.json');
const {movieZeroAfterSamplerOriginMs} = read('movie-alignment.json');
const windowDir = path.join(round, '../window');
const lines = fs.readFileSync(path.join(windowDir, 'frames.tsv'), 'utf8').trimEnd().split('\n');
if (lines.shift() !== 'display_ns\treceived_ns\tstatus\tfile') throw Error('Invalid window frame index');
const events = lines.map(line => {
    const [display, received, status, file = ''] = line.split('\t');
    if (![display, received, status].every(field => /^\d+$/.test(field)) || BigInt(received) < BigInt(display) ||
        (Number(status) === 0 ? !/^window-\d+\.jpg$/.test(file) : file !== '')) throw Error('Invalid window frame');
    const fromOrigin = Number(BigInt(display) - BigInt(clock.host_uptime_ns_at_monotonic_zero)) / 1e6;
    return {pts: (fromOrigin - movieZeroAfterSamplerOriginMs) / 1000, status: Number(status), file: file || null};
});
if (!events.length || events.some((e,i) => !Number.isFinite(e.pts) || (i && e.pts < events[i-1].pts))) {
    throw Error('Missing or nonmonotonic window frames');
}
const {trials} = JSON.parse(fs.readFileSync(reportFile));
const intervals = trials.flatMap(({name, repeatedMovieLuma}) => repeatedMovieLuma.map(({start,end}) => {
    // Include the last complete frame before the interval and the first one after.
    const first = events.findLastIndex(e => e.file && e.pts < start);
    const last = events.findIndex(e => e.file && e.pts > end);
    if (first < 0 || last <= first) throw Error('Window stream did not cover interval: ' + name);
    return {trial: name, start, end, events: events.slice(first, last + 1)};
}));
console.log(JSON.stringify({windowDir, intervals}, null, 2));
