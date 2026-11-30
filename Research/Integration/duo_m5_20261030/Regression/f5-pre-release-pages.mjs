// Compare images rendered before release with the existing Safari movie acceptance results.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {isDeepStrictEqual} from 'node:util';

const [gatePath, reader, emptyWindow] = process.argv.slice(2);
const json = file => JSON.parse(fs.readFileSync(file, 'utf8'));
assert.deepEqual(json(emptyWindow).trials, []);
const gate = json(gatePath);
const boots = new Set();
const rows = [];

for (const {round, boot, trials, controlHits} of gate.reports) {
    const read = file => json(path.join(round, file));
    assert.ok(!boots.has(boot) && controlHits > 0);
    boots.add(boot);
    assert.equal(read('../device.json').result.boot_session_uuid, boot);
    assert.equal(read('../environment.json').result.libraries.find(
        entry => entry.name === 'libvphonefolddisplay.dylib').sha256, gate.expectedFoldHash);
    const holds = read('hold-report.json').trials;
    const files = [];
    const samplesToDecode = [];
    const bootRows = [];
    for (const trial of trials.filter(t => t.name.endsWith('-open'))) {
        const folder = 'motion/samples/' + trial.name;
        const before = read(folder + '/app-before.json');
        const after = read(folder + '/app-after.json');
        assert.ok(before.verified && after.verified && before.pid === after.pid);
        assert.equal(before.bundle_id, 'com.apple.mobilesafari');
        assert.equal(after.bundle_id, before.bundle_id);
        for (const when of ['before', 'after']) {
            const clock = read(folder + '/clock-' + when + '.json');
            assert.ok(clock.length && clock.every(c => c.boot_session_uuid === boot));
        }
        const hold = holds.find(h => h.name === trial.name);
        assert.equal(hold.handoffVerdict, 'confirmed');
        const events = hold.events.filter(e => e.boot_session_uuid === boot);
        const covers = events.filter(e => e.event === 'hold_direct_cover' && e.inner_owns);
        assert.equal(covers.length, 1);
        const cover = covers[0];
        const generation = events.filter(e => e.pid === cover.pid && e.generation === cover.generation);
        const releases = generation.filter(e => e.event === 'hold_off_request');
        assert.equal(releases.length, 1);
        const off = releases[0];
        assert.ok(off.guest_uptime_before > cover.guest_uptime_after);
        const submits = generation.filter(e => e.event === 'inner_hold_page' &&
            e.guest_uptime_before > cover.guest_uptime_after && e.guest_uptime_after < off.guest_uptime_before);
        const pre = [], post = [];
        for (const [index, {file, metadata: m}] of read(folder + '/guest-samples.json').entries()) {
            if (!file || !m?.available || m.resized !== false || m.source?.display_id !== 7 ||
                m.source.name !== 'VPhone Duo Inner' || !isDeepStrictEqual(m.source, m.source_after) ||
                m.width !== m.source.bounds_pixels?.width || m.height !== m.source.bounds_pixels?.height) continue;
            const start = m.render_started_uptime, end = m.render_finished_uptime;
            assert.ok(Number.isFinite(start) && Number.isFinite(end) && start <= end);
            // Exclude captures crossing either boundary. Preserve original indices across dropped samples.
            const inCover = start > cover.guest_uptime_after && end < off.guest_uptime_before;
            if (!inCover && !(start > off.guest_uptime_after && post.length < 2)) continue;
            const sample = {index, file, start, end, page:null};
            (inCover ? pre : post).push(sample);
            files.push(path.join(round, folder, file));
            samplesToDecode.push(sample);
        }
        bootRows.push({boot, trial:trial.name, innerSubmissions:submits.length, pre, post,
            reversals:trial.pageCounter.reversals, plateauMs:trial.pageCounter.longestPlateauMs,
            home:trial.homeFrames.length, scanned:trial.scannedFrames});
    }
    if (files.length) {
        const report = JSON.parse(execFileSync(reader, [round, '--report', emptyWindow, ...files], {encoding:'utf8'}));
        assert.equal(report.references.length, files.length);
        for (const [index, reference] of report.references.entries()) {
            assert.equal(reference.source, samplesToDecode[index].file);
            samplesToDecode[index].page = reference.tick ?? null;
        }
    }
    for (const row of bootRows) {
        row.pairs = row.pre.flatMap((b, i) => {
            const a = row.pre[i - 1];
            if (!a || b.index !== a.index + 1 || b.start <= a.end ||
                !Number.isInteger(a.page) || !Number.isInteger(b.page)) return [];
            return [[a.page, b.page]];
        });
        rows.push(row);
    }
}
assert.ok(rows.length);
console.log(JSON.stringify({component:gate.expectedFoldHash, rows}, null, 2));
