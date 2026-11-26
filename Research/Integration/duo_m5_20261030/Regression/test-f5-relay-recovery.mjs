import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';

test('matches a closing transition to the restarted Crane service and the same SpringBoard consumer', t => {
    const run = fs.mkdtempSync(path.join(os.tmpdir(), 'f5-relay-'));
    t.after(() => fs.rmSync(run, {recursive:true, force:true}));
    fs.mkdirSync(path.join(run, 'target'));
    const write = (file, data) => fs.writeFileSync(path.join(run, file), data);
    const boot = 'boot-a';
    const epoch = Date.UTC(2026, 10, 27, 0, 0, 0) / 1000;
    write('device.json', JSON.stringify({result:{boot_session_uuid:boot, agent:{pid:125}}}));
    write('target/sequence.json', JSON.stringify({boot, rows:[{e:'relay', old:79, new:400, ms:10},
        {e:'closed', ms:20, provider:{current_angle:0, updated_at:epoch + .5}}]}));
    write('watchdog.log', '2026-11-27 00:00:00.000 vphoned[125:12] locationd watchdog: locationd 79 did not answer, killed it');
    write('target/fold.log', (epoch + 2.415) + ' [DEBUG-f5-hold] ' +
        JSON.stringify({boot_session_uuid:boot, pid:37, event:'transition_perform', owner:1, transition_style:'.continuousSnapshot'}));
    const lines = [
        'Nov 27 00:00:02.300000 locationd[400] <Notice>: [Crane] Virtual service opened',
        'Nov 27 00:00:02.395000 SpringBoard(CoreMotion)[37] <Debug>: New IOHIDServiceClientRef for usage pair {65292, 33}',
        'Nov 27 00:00:02.400000 SpringBoard(CoreMotion)[37] <Notice>: Device,usagePage,65292,usage,33,hidserviceref,old,<private>,new,<private>',
    ];
    const replay = events => {
        write('target/subscribe.log', events.join('\n'));
        return spawnSync(process.execPath, [fileURLToPath(new URL('f5-relay-recovery.mjs', import.meta.url)), run,
            path.join(run,'watchdog.log')], {encoding:'utf8', env:{...process.env, TZ:'UTC'}});
    };
    const good = replay(lines);
    assert.equal(good.status, 0, good.stderr);
    assert.equal(JSON.parse(good.stdout).bindingToCoordinatorMs, 15);
    assert.equal(JSON.parse(good.stdout).receiptToBindingMs, 1900);
    assert.notEqual(replay([lines[0].replace('[400]', '[79]'), ...lines.slice(1)]).status, 0);
    assert.notEqual(replay([lines[0], lines[1], lines[2].replace('[37]', '[42]')]).status, 0);
    assert.notEqual(replay(lines.slice(0, 2)).status, 0);
});
