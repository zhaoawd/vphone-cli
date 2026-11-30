// Check the opaque cover between its commit and release requests on the same boot and generation.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {execFileSync} from 'node:child_process';
import path from 'node:path';
const read = f => JSON.parse(fs.readFileSync(f));
const gate = read(process.argv[2]);
assert.ok(['36806b4584c60e2504e167eba398b22909017edf658d735a46b3f6b5000739ed',
    '2d6c9f64e8d11ef0cafd3a4f20bb20ee2e037861bf086286c340ac198f177eb4'].includes(gate.expectedFoldHash));
const actions = [];
for (const {round, boot, trials, controlHits} of gate.reports) {
    assert.ok(controlHits > 0);
    const run = path.dirname(round);
    const status = name => read(path.join(run,name));
    assert.equal(status('device.json').result.boot_session_uuid, boot);
    assert.ok(status('shutdown.json').result.accepted);
    assert.equal(fs.statSync(path.join(run,'final-state-handles.txt')).size, 0);
    assert.equal(fs.readFileSync(path.join(run,'vm-exit-code.txt'),'utf8').trim(), '0');
    const timeline = read(path.join(round,'movie-timing.json')).samples;
    const size = 12*12*3;
    const grids = execFileSync('ffmpeg', ['-nostdin','-v','error','-i',path.join(round,'recording.mov'),
        '-vf','format=rgb24,scale=12:12:flags=neighbor','-fps_mode','passthrough','-pix_fmt','rgb24','-f','rawvideo','-'],
        {maxBuffer:(timeline.length+1)*size});
    assert.equal(grids.length, timeline.length*size);
    const align = read(path.join(round,'movie-alignment.json')).trials;
    const holds = read(path.join(round,'hold-report.json')).trials;
    for (const t of trials) {
        const h = holds.find(v => v.name === t.name);
        const a = align.find(v => v.name === t.name);
        assert.equal(h.handoffVerdict,'confirmed');
        const covers = h.events.filter(e => e.event === 'hold_direct_cover' && e.boot_session_uuid === boot);
        assert.ok(covers.length <= 1);
        const cover = covers[0];
        const off = cover && h.events.find(e => e.event === 'hold_off_request' && e.pid === cover.pid &&
            e.generation === cover.generation && e.boot_session_uuid === boot);
        const postflight = h.events.find(e => e.event === 'native_mode_postflight' && e.pid === off?.pid);
        const row = {boot, name:t.name, installed:!!cover, released:!!off, dark:a.darkSamples.length,
            home:t.homeFrames.length, scanned:t.scannedFrames, longestMs:t.pageCounter.longestPlateauMs,
            reversals:t.pageCounter.reversals, failures:t.failures};
        if (cover && off) {
            assert.equal(cover.inner_owns, t.name.endsWith('-open'));
            const start = a.requestMoviePTS + cover.afterRequestMs.upper/1000;
            const end = a.requestMoviePTS + off.afterRequestMs.lower/1000;
            const frames = timeline.filter(f => f.pts > start && f.pts < end);
            const preceding = h.events.filter(e => e.event === 'hold_frame_update' && e.generation === cover.generation &&
                e.boot_session_uuid === boot && e.pid === cover.pid && e.guest_uptime_after < cover.guest_uptime_before).at(-1);
            row.lastSurfaceMatches = !!preceding && preceding.surface_id === cover.surface_id;
            if (row.lastSurfaceMatches && preceding.rgb12 && frames.length) {
                const grid = Buffer.from(preceding.rgb12,'base64');
                assert.equal(grid.length, size);
                const index = timeline.indexOf(frames[0]);
                row.framesMatchingLastGrid = frames.filter((_,i) => {
                    const at = (index+i)*size;
                    return grid.reduce((sum,v,c) => sum+Math.abs(v-grids[at+c]),0)/size < 3;
                }).length;
            }
            Object.assign(row, {releaseReason:off.reason, coverMs:(off.guest_uptime_before-cover.guest_uptime_after)*1000,
                releaseMinusPostflightMs:postflight ? (off.guest_uptime_before-postflight.guest_uptime_after)*1000 : null,
                containedFrames:frames.length, distinctLuma:new Set(frames.map(f => f.hash)).size,
                reversalsWhileCovered:t.pageCounter.reversals.filter(r => r.prevPTS > start && r.pts < end),
                reversalsAfterRelease:t.pageCounter.reversals.filter(r => r.prevPTS > a.requestMoviePTS + off.afterRequestMs.upper/1000)});
        }
        actions.push(row);
    }
}
console.log(JSON.stringify(actions, null, 2));
