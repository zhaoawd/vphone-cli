// Replay one arm of the post-handoff LCD client experiment on a recorded boot.
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {readStyles} from './f5-safari-live-style.mjs';

const [round, reader, hash, arm] = process.argv.slice(2);
assert.ok(round && reader && ['A','B'].includes(arm), 'Expected <round> <compiled F5AnimationFrames> <FoldDisplay SHA-256> A|B');
assert.match(hash, /^[a-f0-9]{64}$/);
const reg = path.dirname(fileURLToPath(import.meta.url));
const read = file => JSON.parse(fs.readFileSync(path.join(round,file)));
const device = read('../device.json').result;
const before = read('../environment.json').result, after = read('../environment-after.json').result;
assert.ok(before.root_read_only && after.root_read_only);
assert.deepEqual(before.libraries, after.libraries);
assert.equal(read('../target/root.json').simulatorKey, false);
assert.equal(read('../target/mobile.json').simulatorKey, false);
const radio = read('../target/status.json');
assert.ok(radio.running && radio.enabled && !radio.override);
assert.equal(fs.readFileSync(path.join(round,'driver-exit.txt'),'utf8').trim(), '0');
const styles = readStyles(round, {liveClose:true, checkSettings:true});
const gate = spawnSync(process.execPath, [path.join(reg,'f5-duo-merge-gate.mjs'),'--diagnose-round','--expected-fold-hash',hash,round],
    {encoding:'utf8',maxBuffer:16*1024*1024});
if (gate.error || ![0,1].includes(gate.status) || !gate.stdout) throw gate.error ?? Error(gate.stderr);
const {guest, reports:[report]} = JSON.parse(gate.stdout);
assert.ok(report.controlHits > 0 && report.boot === device.boot_session_uuid);
const {openings} = JSON.parse(execFileSync(process.execPath, [path.join(reg,'f5-opening-reversals.mjs'),round,reader]));
const holds = read('hold-report.json').trials;
const trials = [];
for (const {name, events, handoffVerdict} of holds) {
    const opening = name.endsWith('-open');
    const follows = events.filter(e => e.event === 'hold_follow_owner' && e.inner_owns === opening);
    assert.equal(follows.length, 1, name + ': expected one owner handoff');
    const [owner] = follows;
    assert.equal(owner.boot_session_uuid, report.boot);
    assert.equal(owner.retain_outgoing, arm === 'B', name + ': runtime switch differs from requested arm');
    const decisions = events.filter(e => e.pid === owner.pid && e.generation === owner.generation &&
        e.post_swap_lcd_client === true);
    if (!opening) {
        assert.equal(decisions.length, 0, 'Matched outgoing-client condition on close');
        continue;
    }
    const held = decisions.filter(e => e.event === 'hold_lcd_retained');
    const submitted = decisions.filter(e => ['hold_frame_update','target_content_detected'].includes(e.event));
    assert.equal(submitted.length + held.length, decisions.length);
    assert.ok(decisions.every(e => e.display === 'LCD' && e.render_source === 'display_clients'));
    assert.equal(arm === 'B' ? submitted.length : held.length, 0);
    const {observation:obs, reversals} = openings.find(o => o.trial === name);
    const {homeFrames, scannedFrames, failures} = report.trials.find(t => t.name === name);
    const inner = events.find(e => e.event === 'inner_hold_page' && e.pid === owner.pid && e.generation === owner.generation);
    trials.push({name, handoffVerdict, live:styles.find(t => t.name === name).matchesExpectedStyle,
        submitted:submitted.length, retained:held.length,
        beforeFirstInner:inner ? decisions.filter(e => e.guest_uptime_after < inner.guest_uptime_before).length : null,
        frames:obs.frames, readable:obs.readable, readablePairs:obs.readablePairs,
        reversals:reversals.filter(r => r.prevPTS >= obs.requestMoviePTS), maxGapMs:obs.maxGapMs,
        longestCounterMs:Math.max(0,...obs.plateaus.tick.map(p => p.spanMs)),
        longestLumaMs:Math.max(0,...obs.plateaus.luma.map(p => p.spanMs)),
        luma150:obs.plateaus.luma.filter(p => p.spanMs >= 150), scannedFrames, homeFrames, failures});
}
assert.equal(trials.length, 3);
console.log(JSON.stringify({arm, boot:report.boot, guest, controlHits:report.controlHits, trials}, null, 2));
