// Align page plateaus to the observed handoff. Keep clock uncertainty at both boundaries.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const read = file => JSON.parse(fs.readFileSync(file));
const results = [];
const boots = new Set();
for (const file of process.argv.slice(2)) {
    const gate = read(file);
    const [report] = gate.reports;
    assert.equal(gate.reports.length, 1);
    assert.ok(report.controlHits > 0 && !boots.has(report.boot));
    boots.add(report.boot);
    const {round} = report;
    assert.equal(fs.readFileSync(path.join(round, 'driver-exit.txt'), 'utf8').trim(), '0');
    const run = path.dirname(round);
    assert.equal(read(path.join(run, 'device.json')).result.boot_session_uuid, report.boot);
    const before = read(path.join(run, 'environment.json')).result;
    const after = read(path.join(run, 'environment-after.json')).result;
    assert.ok(before.root_read_only && after.root_read_only);
    assert.deepEqual(before.libraries, after.libraries);
    assert.equal(before.libraries.find(l => l.name === 'libvphonefolddisplay.dylib').sha256, gate.expectedFoldHash);
    const radio = read(path.join(run, 'target/status.json'));
    assert.ok(radio.enabled && radio.running && radio.override === false);
    for (const domain of ['root','mobile']) assert.equal(read(path.join(run, 'target', domain+'.json')).simulatorKey, false);
    assert.ok(read(path.join(run, 'shutdown.json')).result.accepted);
    assert.equal(fs.readFileSync(path.join(run, 'vm-exit-code.txt'), 'utf8').trim(), '0');
    assert.equal(fs.statSync(path.join(run, 'final-state-handles.txt')).size, 0);
    const holds = read(path.join(round, 'hold-report.json')).trials;
    const align = read(path.join(round, 'movie-alignment.json')).trials;
    for (const t of report.trials) {
        const h = holds.find(v => v.name === t.name);
        const a = align.find(v => v.name === t.name);
        assert.equal(h.handoffVerdict, 'confirmed');
        assert.ok(Array.isArray(t.homeFrames) && t.scannedFrames > 0);
        const owner = h.events.find(e => e.event === 'hold_follow_owner');
        if (owner) assert.equal(owner.boot_session_uuid, report.boot);
        const same = e => e.boot_session_uuid === report.boot && e.pid === owner?.pid && e.generation === owner?.generation;
        const release = h.events.find(e => e.event === 'hold_off_request' && same(e));
        const dissolve = h.events.find(e => e.event === 'hold_close_dissolve' && same(e));
        const postflight = h.events.find(e => e.event === 'native_mode_postflight' && e.pid === owner?.pid);
        const p = t.pageCounter;
        const handoff = owner?.afterRequestMs;
        let preMs = null, postMs = null;
        if (handoff) {
            const earliest = a.requestMoviePTS + handoff.lower/1000;
            const latest = a.requestMoviePTS + handoff.upper/1000;
            preMs = Math.max(0, ...p.plateaus.map(s => (Math.min(s.end, earliest) - s.start)*1000));
            postMs = Math.max(0, ...p.plateaus.map(s => (s.end - Math.max(s.start, latest))*1000));
        }
        results.push({run:path.basename(path.dirname(round)), boot:report.boot, hash:gate.expectedFoldHash, name:t.name,
            confirmedDissolve:!!dissolve, releaseMs:release?.afterRequestMs ?? null,
            releaseMinusPostflightMs:release && postflight ? (release.guest_uptime_before - postflight.guest_uptime_after)*1000 : null,
            reversals:p.reversals.map(r => ({...r, afterDissolveAtLeastMs:dissolve
                ? (r.pts - a.requestMoviePTS)*1000 - dissolve.afterRequestMs.upper : null})), longestMs:p.longestPlateauMs, preMs, postMs, unreadable:p.unreadable,
            frames:p.frames, home:t.homeFrames.length, scanned:t.scannedFrames, dark:a.darkSamples.length, failures:t.failures});
    }
}
assert.ok(results.length > 0);
console.log(JSON.stringify(results, null, 2));
