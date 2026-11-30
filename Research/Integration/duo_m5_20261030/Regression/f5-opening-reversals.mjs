// Read the Safari fixture's counter in adjacent MOV frames around each opening.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const [round, reader, ...references] = process.argv.slice(2);
const includeCloses = references[0] === '--include-closes';
if (includeCloses) references.shift();
if (!reader) throw Error('Expected <round> <compiled F5AnimationFrames> [reference.png ...]');
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const {samples} = read('movie-timing.json');
const actions = read('movie-alignment.json').trials.filter(t => t.name.endsWith('-open') || (includeCloses && t.name.endsWith('-closed')));
assert.ok(actions.length, 'Recording has no aligned openings');
const trials = actions.map(({name, requestMoviePTS, observationEndAfterRequestMs}) => {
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
    output = JSON.parse(execFileSync(reader, [round, ...(includeCloses ? ['--include-closes'] : []), '--report', report, ...references], {encoding:'utf8'}));
} finally {
    fs.rmSync(tmp, {recursive:true});
}
const results = output.intervals.map(({trial, samples:readings}) => {
    const frames = readings.filter(s => s.source === 'movie');
    const {requestMoviePTS} = actions.find(o => o.name === trial);
    const observed = frames.filter(s => s.pts >= requestMoviePTS);
    assert.ok(observed.length >= 2);
    const reversals = [];
    for (let i = 1; i < frames.length; i++) {
        const prev = frames[i-1], curr = frames[i];
        if (Number.isInteger(prev.tick) && Number.isInteger(curr.tick) && curr.tick < prev.tick) {
            reversals.push({from:prev.tick, to:curr.tick, prevPTS:prev.pts, pts:curr.pts});
        }
    }
    // Bound each plateau by observed PTS. An unreadable digit breaks a counter plateau.
    const first = samples.findIndex(s => s.pts === observed[0].pts);
    assert.ok(first >= 0);
    const plateaus = {tick:[], luma:[]};
    const start = {tick:0, luma:0};
    let maxGapMs = 0, readablePairs = 0;
    for (let i = 0; i < observed.length; i++) {
        assert.equal(samples[first+i].pts, observed[i].pts);
        if (i) maxGapMs = Math.max(maxGapMs, 1000 * (observed[i].pts - observed[i-1].pts));
        const next = observed[i+1];
        if (Number.isInteger(observed[i].tick) && Number.isInteger(next?.tick)) readablePairs++;
        for (const key of ['tick','luma']) {
            const same = key === 'tick' ? Number.isInteger(observed[i].tick) && next?.tick === observed[i].tick :
                next && samples[first+i].hash === samples[first+i+1].hash;
            if (same) continue;
            if (i > start[key]) plateaus[key].push({start:observed[start[key]].pts, end:observed[i].pts,
                spanMs:1000 * (observed[i].pts - observed[start[key]].pts), frames:i - start[key] + 1});
            start[key] = i+1;
        }
    }
    return {trial, frames:frames.length, readable:frames.filter(s => Number.isInteger(s.tick)).length, reversals,
        observation:{requestMoviePTS, frames:observed.length, readable:observed.filter(s => Number.isInteger(s.tick)).length,
            readablePairs, maxGapMs, plateaus}};
});
console.log(JSON.stringify({[includeCloses ? 'actions' : 'openings']:results, references:output.references}, null, 2));
