// Read the Safari fixture's counter in adjacent MOV frames around each opening.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const [round, reader, ...references] = process.argv.slice(2);
if (!reader) throw Error('Expected <round> <compiled F5AnimationFrames> [reference.png ...]');
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const {samples} = read('movie-timing.json');
const openings = read('movie-alignment.json').trials.filter(t => t.name.endsWith('-open'));
assert.ok(openings.length, 'Recording has no aligned openings');
const trials = openings.map(({name, requestMoviePTS, observationEndAfterRequestMs}) => {
    const frames = samples.filter(({pts}) => pts >= requestMoviePTS - 0.25 &&
        pts <= requestMoviePTS + observationEndAfterRequestMs / 1000);
    assert.ok(frames.length >= 2 && observationEndAfterRequestMs > 0, 'Incomplete observation for ' + name);
    return {name, repeatedMovieLuma:[{start:frames[0].pts, end:frames.at(-1).pts,
        containedGuestRequests:[], containedOutgoingRequests:[]}]};
});

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'f5-openings-'));
let output;
try {
    const report = path.join(tmp, 'windows.json');
    fs.writeFileSync(report, JSON.stringify({trials}));
    output = JSON.parse(execFileSync(reader, [round, '--report', report, ...references], {encoding:'utf8'}));
} finally {
    fs.rmSync(tmp, {recursive:true});
}
const results = output.intervals.map(({trial, samples}) => {
    const frames = samples.filter(s => s.source === 'movie');
    const reversals = [];
    for (let i = 1; i < frames.length; i++) {
        const prev = frames[i-1], curr = frames[i];
        if (Number.isInteger(prev.tick) && Number.isInteger(curr.tick) && curr.tick < prev.tick) {
            reversals.push({from:prev.tick, to:curr.tick, prevPTS:prev.pts, pts:curr.pts});
        }
    }
    return {trial, frames:frames.length, readable:frames.filter(s => Number.isInteger(s.tick)).length, reversals};
});
console.log(JSON.stringify({openings:results, references:output.references}, null, 2));
