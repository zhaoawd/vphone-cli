import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const reporter = fileURLToPath(new URL('./f5-handoff-report.mjs', import.meta.url));
test('calibrated handoff requires the current boot, ownership trace, ownership log and both panels', t => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'f5-owner-'));
    t.after(() => fs.rmSync(root, {recursive: true, force: true}));
    const trial = path.join(root, '0-1-open');
    fs.mkdirSync(trial);
    const save = (name, value) => fs.writeFileSync(path.join(trial, name), JSON.stringify(value));
    save('../clock.json', {epoch_ms_at_monotonic_zero: 12000, guest_clock: true});
    save('action.json', {action: {sent: 1000, response: {ok: true}}});
    save('panel-before.json', {panel: 'cover'});
    save('panel-after.json', {panel: 'inner display'});
    for (const [when, time] of [['before', 900], ['after', 4000]]) {
        save('clock-' + when + '.json', [{sent: time, received: time + 10, guest_uptime_ms: time, boot_session_uuid: 'a'}]);
    }
    const run = (boot, inner, time, text = 'inner display') => {
        const trace = {event: 'hold_follow_owner', boot_session_uuid: boot, inner_owns: inner,
            guest_uptime_before: time, guest_uptime_after: time};
        const file = path.join(root, 'fold.log');
        fs.writeFileSync(file, '12.175 inner display: panel owned by the ' + text +
            '\n12.180 [DEBUG-f5-hold] ' + JSON.stringify(trace) + '\n');
        return spawnSync(process.execPath, [reporter, root, file, '--require-handoff'], {encoding: 'utf8'});
    };
    assert.equal(run('a', true, 1.18).status, 0); // The guest wall clock is ~1 s behind.
    for (const result of [run('b', true, 1.18), run('a', false, 1.18), run('a', true, 4),
        run('a', true, 1.18, 'cover')]) assert.equal(result.status, 1);
    save('panel-after.json', {panel: 'cover'});
    assert.equal(run('a', true, 1.18).status, 1);
});
