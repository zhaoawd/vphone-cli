// Replay native PNGs and MOV frames without substituting request time for render time.
import fs from 'node:fs';
import path from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { clockOffset } from './f5-hold-report.mjs';
import { renderWindow } from './f5-source-report.mjs';

const [root, name] = process.argv.slice(2);
if (!root || !/^\d+-\d+-open$/.test(name)) throw Error('Expected recording round directory and opening trial');
const read = file => JSON.parse(fs.readFileSync(path.join(root, file)));
const folder = 'motion/samples/' + name;
const alignment = read('movie-alignment.json');
const trial = alignment.trials.find(row => row.name === name);
const sent = read(folder + '/action.json').action.sent;
const clock = ['before', 'after'].flatMap(when => read(folder + '/clock-' + when + '.json'));
const offset = clockOffset(clock);
const raw = fs.readFileSync(path.join(root, 'motion/dual.tsv'), 'utf8').trimEnd().split('\n');
const columns = raw.shift().split('\t');
const classified = new Map();
for (const line of raw) {
    const fields = line.split('\t');
    const get = key => fields[columns.indexOf(key)];
    if (get('trial') === name && get('source') === 'guest') classified.set(get('sample_file'), get('state'));
}
const samples = read(folder + '/guest-samples.json').filter(sample => sample.received >= sent).map(sample => {
    const bounds = renderWindow(sample, offset);
    const {source, source_after, source_attempts, render_started_uptime, render_finished_uptime} = sample.metadata ?? {};
    if (sample.file && !classified.has(sample.file)) throw Error('Missing native classification for ' + sample.file);
    return {file: sample.file ?? null, state: classified.get(sample.file) ?? 'unavailable',
        before: source?.name, after: source_after?.name, displayID: source?.display_id,
        identityStable: sample.metadata?.available === true && !!source && isDeepStrictEqual(source, source_after),
        attempts: source_attempts, sentMs: sample.sent - sent, receivedMs: sample.received - sent,
        renderTiming: bounds.timing, renderStartMs: bounds.lower - sent, renderEndMs: bounds.upper - sent,
        renderStartedUptime: render_started_uptime, renderFinishedUptime: render_finished_uptime};
});
const last = Math.max(trial.observationEndAfterRequestMs, ...samples.map(s => s.renderEndMs));
const frames = read('movie-timing.json').samples.map(({pts,dark,hash}) =>
    ({pts, ms: (pts - trial.requestMoviePTS) * 1000, dark, hash})).filter(f => f.ms >= 0 && f.ms <= last);
for (const frame of frames) {
    frame.possibleNativeRenders = samples.filter(s => s.renderTiming === 'guest_render' &&
        frame.ms >= s.renderStartMs && frame.ms <= s.renderEndMs).map(s => s.file);
}
const events = [];
for (const line of fs.readFileSync(path.join(root, 'motion/folddisplay.log'), 'utf8').split('\n')) {
    const match = line.match(/\[DEBUG-f5-hold\] (\{.*\})$/);
    if (!match) continue;
    const event = JSON.parse(match[1]);
    if (event.boot_session_uuid !== clock[0].boot_session_uuid) continue;
    const start = event.guest_uptime_before * 1000 + offset.lower - sent;
    const end = event.guest_uptime_after * 1000 + offset.upper - sent;
    if (end < 0 || start > last) continue;
    events.push({event: event.event, display: event.display, generation: event.generation,
        before: event.guest_uptime_before, after: event.guest_uptime_after, startMs: start, endMs: end,
        surfaceID: event.surface_id, maxRGB: event.max_rgb});
}
console.log(JSON.stringify({name, observationEndMs: trial.observationEndAfterRequestMs, samples, frames, events}, null, 2));
