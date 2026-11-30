// Relate submitted LCD samples to native cover PNGs inside a recorded closing repetition.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {nativeRGBGrid} from './f5-native-rgb-grid.mjs';
import fs from 'node:fs';
import path from 'node:path';

const [round, name = '0-1-closed', option] = process.argv.slice(2);
assert.match(name, /^0-[123]-closed$/);
assert.ok(option === undefined || option === '--visible-grids');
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

function closingTimeline() {
    const zero = read('movie-alignment.json').movieZeroAfterSamplerOriginMs;
    const pts = hostMs => (hostMs - zero) / 1000;
    // The host sends each native capture before the guest renders it and
    // receives the reply after rendering ends. Intersect those bounds with
    // the clock probes from this action and this boot.
    let {lower,upper} = offset;
    let renders = 0;
    for (const {sent,received,metadata} of captures) {
        const start = metadata?.render_started_uptime, end = metadata?.render_finished_uptime;
        if (start == null || end == null) continue;
        assert.ok([sent,received,start,end].every(Number.isFinite) && sent <= received && start <= end);
        lower = Math.max(lower,sent - start * 1000);
        upper = Math.min(upper,received - end * 1000);
        renders++;
    }
    assert.ok(lower <= upper, 'Inconsistent native-render clock bounds');
    const boundaries = events.filter(e => e.pid === pid && (e.event === 'swap' ||
        (e.generation === generation && ['hold_on_commit','hold_close_dissolve','hold_follow_owner'].includes(e.event))));
    const operations = boundaries.map(e => ({event:e.event, surface:e.surface_id,
        earliest:pts(e.guest_uptime_before * 1000 + lower), latest:pts(e.guest_uptime_after * 1000 + upper)}));
    const hostSamples = read(folder + '/samples.json').filter(s => Number.isInteger(s.frame))
        .map(s => ({frame:s.frame, sent:pts(s.sent), received:pts(s.received)}));
    return {renders, clockWidthMs:upper-lower, operations, hostSamples};
}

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

// Compare normalized grid centers in the recorded composite with the submitted
// surfaces. Preserve the first following frame as a control for image changes.
function visibleGrids(rep, rows) {
    const timeline = read('movie-timing.json').samples;
    const first = timeline.findIndex(s => s.pts === rep.start);
    const last = timeline.findIndex(s => s.pts === rep.end);
    assert.ok(first >= 0 && last >= first && last + 1 < timeline.length);
    assert.equal(last - first + 1, rep.images);
    const filter = `select='between(n,${first},${last + 1})',format=rgb24,scale=12:12:flags=neighbor`;
    const movie = execFileSync('ffmpeg', ['-nostdin','-v','error','-i',path.join(round,'recording.mov'),
        '-vf',filter,'-fps_mode','passthrough','-pix_fmt','rgb24','-f','rawvideo','-']);
    const size = 12 * 12 * 3;
    assert.equal(movie.length, (rep.images + 1) * size);
    const candidates = rows.map(e => {
        const bytes = Buffer.from(e.rgb12,'base64');
        assert.ok(e.grid_valid && bytes.length === size);
        return {surface:e.surface_id, bytes};
    });
    const outgoing = rep.containedOutgoingRequests.map(({file, displayID}) => {
        assert.match(file,/^guest-\d+\.png$/);
        const {metadata} = captures.find(s => s.file === file);
        assert.ok(!metadata.resized && metadata.source.display_id === displayID &&
            metadata.source_after.display_id === displayID);
        const {rgb12} = nativeRGBGrid(path.join(round,folder,file),metadata.width,metadata.height);
        return {file, bytes:Buffer.from(rgb12,'base64')};
    });
    const frames = timeline.slice(first, last + 2).map(({pts}, index) => {
        const frame = movie.subarray(index * size, (index + 1) * size);
        const difference = bytes => bytes.reduce((sum, v, i) => sum + Math.abs(v - frame[i]), 0) / size;
        const errors = candidates.map(({surface,bytes}) => ({
            surface, meanAbsoluteRGB:difference(bytes),
        }));
        return {pts, errors, outgoing:outgoing.map(({file,bytes}) => ({file,meanAbsoluteRGB:difference(bytes)}))};
    });
    const earlierMatches = commits.filter(e => e.upper < rep.startAfterRequestMs &&
        rows.some(row => row.rgb12 === e.rgb12)).map(e => e.surface_id);
    return {frames, earlierMatches};
}

const timing = option ? closingTimeline() : null;
const intervals = trial.repeatedMovieLuma.map(rep => {
    const rows = commits.filter(e => e.lower >= rep.startAfterRequestMs && e.upper <= rep.endAfterRequestMs);
    return {startAfterRequestMs:rep.startAfterRequestMs, durationMs:rep.spanMs, movieFrames:rep.images,
        updates:rows.length, surfaces:[...new Set(rows.map(e => e.surface_id))],
        clientCounts:[...new Set(rows.map(e => e.client_count))], sources:[...new Set(rows.map(e => e.render_source).filter(Boolean))],
        maxRGB:[...new Set(rows.map(e => e.max_rgb))], distinctGrids:new Set(rows.map(e => e.rgb12).filter(Boolean)).size,
        targets:rep.containedGuestRequests.map(({file}) => comparePNG(file, rows)),
        ...(timing ? {visible:visibleGrids(rep,rows),
            overlappingHostSamples:timing.hostSamples.filter(s => s.sent <= rep.end && s.received >= rep.start)} : {})};
});
console.log(JSON.stringify({boot, pid, generation, name, intervals,
    ...(timing ? {nativeRenders:timing.renders, clockWidthMs:timing.clockWidthMs, operations:timing.operations} : {})}, null, 2));
