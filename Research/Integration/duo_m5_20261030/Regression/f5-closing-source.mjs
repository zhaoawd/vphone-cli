// Relate submitted LCD samples to native cover PNGs inside a recorded closing repetition.
import assert from 'node:assert/strict';
import {nativeRGBGrid} from './f5-native-rgb-grid.mjs';
import fs from 'node:fs';
import path from 'node:path';

const [round, name = '0-1-closed'] = process.argv.slice(2);
assert.match(name, /^0-[123]-closed$/);
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const folder = 'motion/samples/' + name;
const {action} = read(folder + '/action.json');
assert.ok(action.response.ok && (action.params.hinge ?? action.params.position) === 'closed');
const boot = read('../device.json').result.boot_session_uuid;
assert.ok(boot);
const trial = read('source-report.json').trials.find(t => t.name === name);
const offset = trial.clockOffset;
const end = read(folder + '/panel-after.json').received - action.sent;
const marker = '[DEBUG-f5-hold] ';
const events = fs.readFileSync(path.join(round, 'motion/folddisplay.log'), 'utf8').split('\n')
    .filter(line => line.includes(marker)).map(line => JSON.parse(line.slice(line.indexOf(marker) + marker.length)))
    .filter(e => e.boot_session_uuid === boot)
    .map(e => ({...e, lower:e.guest_uptime_before * 1000 + offset.lower - action.sent,
        upper:e.guest_uptime_after * 1000 + offset.upper - action.sent}))
    .filter(e => e.lower >= 0 && e.upper >= e.lower && e.upper <= end);
const starts = events.filter(e => e.event === 'hold_on_commit' && e.owner === 1);
assert.equal(starts.length, 1);
const [{pid, generation}] = starts;
const commits = events.filter(e => e.event === 'hold_frame_update' && e.display === 'LCD' &&
    e.pid === pid && e.generation === generation);
const captures = read(folder + '/guest-samples.json');

function comparePNG(file, rows) {
    assert.match(file, /^guest-\d+\.png$/);
    const meta = captures.find(s => s.file === file).metadata;
    const {width, height} = meta;
    assert.ok(meta.source.display_id === 1 && meta.source_after.display_id === 1 && !meta.resized);
    assert.ok(width === meta.source.bounds_pixels.width && height === meta.source.bounds_pixels.height);
    const {rgb12, maxRGB8} = nativeRGBGrid(path.join(round, folder, file), width, height);
    const before = rows.filter(e => e.rgb12 === rgb12 && e.guest_uptime_after <= meta.render_started_uptime);
    return {file, maxRGB8,
        precedingExactMatches:before.length, matchingSources:[...new Set(before.map(e => e.render_source))]};
}

const intervals = trial.repeatedMovieLuma.map(rep => {
    const rows = commits.filter(e => e.lower >= rep.startAfterRequestMs && e.upper <= rep.endAfterRequestMs);
    return {startAfterRequestMs:rep.startAfterRequestMs, durationMs:rep.spanMs, movieFrames:rep.images,
        updates:rows.length, surfaces:[...new Set(rows.map(e => e.surface_id))],
        clientCounts:[...new Set(rows.map(e => e.client_count))], sources:[...new Set(rows.map(e => e.render_source).filter(Boolean))],
        maxRGB:[...new Set(rows.map(e => e.max_rgb))], distinctGrids:new Set(rows.map(e => e.rgb12).filter(Boolean)).size,
        targets:rep.containedGuestRequests.map(({file}) => comparePNG(file, rows))};
});
console.log(JSON.stringify({boot, pid, generation, name, intervals}, null, 2));
