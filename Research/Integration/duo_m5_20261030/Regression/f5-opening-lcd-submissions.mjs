// Compare native LCD PNGs with earlier hold submissions on the guest's monotonic clock.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {isDeepStrictEqual} from 'node:util';
import {nativeRGBGrid} from './f5-native-rgb-grid.mjs';

const [round, name, ...files] = process.argv.slice(2);
assert.match(name, /^0-[123]-open$/);
assert.ok(files.length, 'Expected at least one native LCD PNG');
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const folder = path.join('motion/samples', name);
const captures = read(path.join(folder, 'guest-samples.json'));
const {events} = read('hold-report.json').trials.find(trial => trial.name === name);
const swaps = events.filter(e => e.event === 'hold_follow_owner' && e.inner_owns);
assert.equal(swaps.length, 1);
const [swap] = swaps;
assert.equal(swap.boot_session_uuid, read('../device.json').result.boot_session_uuid);
const submissions = events.filter(e => e.event === 'hold_frame_update' && e.display === 'LCD' &&
    e.boot_session_uuid === swap.boot_session_uuid && e.pid === swap.pid && e.generation === swap.generation);

const samples = files.map(file => {
    assert.match(file, /^guest-\d+\.png$/);
    const {metadata: m} = captures.find(s => s.file === file);
    assert.ok(m.available && !m.resized && m.source.display_id === 1 && m.source.name === 'LCD' &&
        isDeepStrictEqual(m.source, m.source_after) && m.width === m.source.bounds_pixels.width &&
        m.height === m.source.bounds_pixels.height && m.render_finished_uptime >= m.render_started_uptime);
    const {rgb12} = nativeRGBGrid(path.join(round, folder, file), m.width, m.height);
    const matches = submissions.filter(e => e.width === m.width && e.height === m.height &&
        e.guest_uptime_after <= m.render_started_uptime && e.rgb12 === rgb12);
    return {file, start:m.render_started_uptime, end:m.render_finished_uptime, matches:matches.map(e =>
        ({surface:e.surface_id, source:e.render_source, start:e.guest_uptime_before, end:e.guest_uptime_after}))};
});
const firstInner = events.find(e => e.event === 'inner_hold_page' && e.pid === swap.pid &&
    e.boot_session_uuid === swap.boot_session_uuid && e.generation === swap.generation &&
    e.guest_uptime_before > swap.guest_uptime_after);
console.log(JSON.stringify({swapEnd:swap.guest_uptime_after, firstInnerStart:firstInner?.guest_uptime_before, samples}, null, 2));
