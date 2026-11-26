// Relate host receipt times to the intervals occupied by recognized Home frames.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const read = file => JSON.parse(fs.readFileSync(file));
const report = read(process.argv[2]);
assert.equal(report.reports.length, 1, 'Expected one diagnostic round');
const [{round, trials}] = report.reports;
const clock = read(path.join(round, 'motion/samples/clock.json'));
const alignment = read(path.join(round, 'movie-alignment.json'));
const origin = clock.epoch_ms_at_monotonic_zero + alignment.movieZeroAfterSamplerOriginMs;
const pts = read(path.join(round, 'movie-timing.json')).samples.map(s => s.pts);
const rows = fs.readFileSync(path.join(round, 'motion/viewport.tsv'), 'utf8').trim().split('\n').map(line => {
    const [epoch, tick, visibility, width, height, visualWidth, visualHeight] = line.split('\t');
    return {pts: (Number(epoch) - origin) / 1000, tick: Number(tick), visibility,
        viewport: width+'x'+height, visual: visualWidth+'x'+visualHeight};
});
const ticks = fs.readFileSync(path.join(round,'motion/ticks.tsv'),'utf8').trim().split('\n');
assert.equal(ticks.length, rows.length);
assert.ok(ticks.every((line,i) => {
    const [epoch, tick] = line.split('\t').map(Number);
    return (epoch-origin)/1000 === rows[i].pts && tick === rows[i].tick;
}));
const results = trials.filter(t => t.homeFrames).map(t => {
    const frames = new Set(t.homeFrames.map(f => f.index));
    const before = rows.filter(row => row.pts < t.start).at(-1);
    const after = rows.filter(row => row.pts <= t.end).at(-1);
    assert.ok(before && after && after.pts >= t.start);
    const during = rows.filter(row => row.pts >= t.start && row.pts <= t.end);
    const receivedDuringHome = during.filter(row => frames.has(pts.findLastIndex(p => p <= row.pts)));
    const firstFinalSize = during.find(row => row.viewport === after.viewport && row.visual === after.visual);
    return {name:t.name, before, after, firstFinalSize, receivedDuringHome};
});
console.log(JSON.stringify(results,null,2));
