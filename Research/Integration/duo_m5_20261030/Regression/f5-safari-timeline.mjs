// Correlate a single fixture's Web Inspector events with the host's HTTP
// receipts. Receipt boundaries identify page ticks, not scanout timestamps.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const round = path.resolve(process.argv[2]);
const motion = path.join(round, 'motion');
const read = file => fs.readFileSync(path.join(motion, file), 'utf8').trim();
const url = read('page.txt');
const clock = JSON.parse(read('samples/clock.json'));
const receipts = new Map(read('ticks.tsv').split('\n').map(line => {
    const [time, tick] = line.split('\t').map(Number);
    return [tick, time];
}));
const marks = new Map();
const events = {Paint: new Set(), Composite: new Set()};
function collect(record) {
    const tick = /^f5-tick-(\d+)$/.exec(record.data?.message);
    if (record.type === 'TimeStamp' && tick) {
        assert.ok(record.stackTrace?.callFrames?.some(frame => frame.url === url), 'Unmatched fixture');
        marks.set(Number(tick[1]), record.startTime);
    } else if (Object.hasOwn(events, record.type)) {
        assert.ok(Number.isFinite(record.startTime) && record.endTime >= record.startTime);
        events[record.type].add(record.startTime);
    }
    for (const child of record.children ?? []) collect(child);
}
for (const line of read('timeline.jsonl').split('\n')) collect(JSON.parse(line));
const timed = [...marks].filter(([tick]) => receipts.has(tick)).sort(([a], [b]) => a - b);
assert.ok(timed.length > 1 && timed.every(([, t], i) => Number.isFinite(t) && (!i || t > timed[i - 1][1])),
    'Missing or non-advancing WebKit timestamps');
function renderingWindow(starts, first, last) {
    const times = [...starts].filter(t => t >= first && t <= last).sort((a, b) => a - b);
    const bounds = [first, ...times, last];
    const gaps = bounds.slice(1).map((t, i) => t - bounds[i]);
    return {events:times.length, maxGapMs:Math.round(Math.max(...gaps) * 1000)};
}

const report = [];
for (const dir of fs.readdirSync(path.join(motion, 'samples')).filter(name => /^0-[1-3]-(open|closed)$/.test(name)).sort()) {
    const {action} = JSON.parse(read('samples/' + dir + '/action.json'));
    const start = clock.epoch_ms_at_monotonic_zero + action.sent;
    const end = clock.epoch_ms_at_monotonic_zero + action.received + clock.observe_ms;
    const within = timed.filter(([tick]) => receipts.get(tick) >= start && receipts.get(tick) <= end);
    assert.ok(within.length > 1, 'Missing tick receipts for ' + dir);
    const [firstTick, first] = within[0], [lastTick, last] = within.at(-1);
    report.push({trial:dir, firstTick, lastTick, matchedTicks:within.length,
        maxTickGapMs:Math.round(Math.max(...within.slice(1).map(([, t], i) => 1000 * (t - within[i][1])))),
        paint:renderingWindow(events.Paint, first, last), composite:renderingWindow(events.Composite, first, last)});
}
assert.equal(report.length, 6);
console.log(JSON.stringify({matchedTicks:timed.length, paints:events.Paint.size, composites:events.Composite.size, trials:report}, null, 2));
