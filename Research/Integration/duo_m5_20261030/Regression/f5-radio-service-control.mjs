// Replay enabled, temporarily disabled, then restored cold boots of the same VM.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {reportFirstClose} from './f5-gps-simulator.mjs';

const label = 'com.apple.WirelessRadioManager';
const dirs = process.argv.slice(2);
assert.ok(dirs.length >= 3, 'Pass the baseline, disabled trial(s), and restored trial');
const boots = new Set();
let components, otherOverrides;

const summaries = dirs.map((dir, index) => {
    const enabled = index === 0 || index === dirs.length - 1;
    const read = name => fs.readFileSync(path.join(dir, name), 'utf8');
    const json = name => JSON.parse(read(name));
    const target = name => json('target/' + name + '.json');
    const device = json('device.json').result;
    const env = json('environment.json').result;
    const sequence = target('sequence');
    assert.equal(read('vm-exit-code.txt').trim(), '0');
    assert.equal(read('final-state-handles.txt').trim(), '');
    assert.equal(env.root_read_only, true);
    assert.equal(boots.has(sequence.boot), false);
    boots.add(sequence.boot);
    const identity = [device.udid, device.ios_build, device.agent.binary_hash, env.libraries];
    components ??= identity;
    assert.deepEqual(identity, components);
    for (const domain of ['mobile', 'root']) assert.equal(target(domain).simulatorKey, false);

    const job = target('status');
    assert.equal(job.label, label);
    assert.equal(job.enabled, enabled);
    assert.equal(job.running, enabled);
    const overrides = target('overrides');
    assert.equal(overrides[label] ?? false, !enabled);
    assert.equal(job.override, Object.hasOwn(overrides, label));
    const rest = Object.fromEntries(Object.entries(overrides).filter(([name]) => name !== label));
    otherOverrides ??= rest;
    assert.deepEqual(rest, otherOverrides, 'Another service override changed');
    if (enabled) {
        assert.equal(job.program, '/usr/sbin/WirelessRadioManagerd');
        assert.ok(job.pid > 0);
    } else {
        assert.equal(job.loaded, false);
        assert.deepEqual(target('radio-pids'), []);
    }

    const close = reportFirstClose(device, sequence, read('target/stream.log'), read('target/fold.log'));
    const late = sequence.rows.filter(row => row.e === 'lateQuery');
    assert.equal(late.length, 1);
    assert.ok(late[0].uptime >= 60);
    const watchdog = read('target/watchdog.log').trim().split('\n').filter(Boolean);
    const restarts = watchdog.filter(line => line.includes('did not answer, killed it'));
    assert.ok(restarts.every(line => line.includes('vphoned[' + device.agent.pid + ':')));
    const resumedQueries = [];
    if (fs.existsSync(path.join(dir, 'target/resume-load.json'))) {
        assert.equal(enabled, false);
        const load = target('resume-load');
        assert.ok(load.verified && load.loaded);
        assert.deepEqual(load.services.map(service => service.label), [label]);
        const resumedPID = load.services[0].pid;
        assert.ok(resumedPID > 0);
        for (let i = 1; i <= 3; i++) {
            const time = target('resume-time-' + i);
            const radio = target('resume-job-' + i);
            assert.equal(time.boot_session_uuid, sequence.boot);
            assert.ok(time.uptime_seconds > late[0].uptime);
            assert.ok(radio.enabled && radio.running && radio.pid === resumedPID);
            const locationd = Number(read('target/resume-locationd-' + i + '.pid').trim());
            assert.ok(Number.isInteger(locationd) && locationd > 0);
            const ok = read('target/resume-location-query-' + i + '.json').trim();
            const err = read('target/resume-location-query-' + i + '.err').trim();
            assert.notEqual(Boolean(ok), Boolean(err));
            const response = JSON.parse(ok || err);
            assert.equal(response.ok, Boolean(ok));
            resumedQueries.push({uptime: time.uptime_seconds, radioPID: radio.pid,
                locationd, result: response.ok ? response.result : response.error});
        }
    }
    return {run: path.basename(dir), enabled, override: overrides[label] ?? null, resumedQueries,
        first: close.firstQuery, firstPID: close.oldLocationd, queryEndPID: close.queryEndPID,
        late: late[0].error ?? late[0].value, latePID: late[0].pid, lateUptime: late[0].uptime,
        watchdogRestarts: restarts.length, ariWaiting: close.ariWaiting,
        closeUptime: close.closeUptime, coordinatorDelayMs: close.coordinatorDelayMs,
        panel: close.finalPanel, boot: close.boot};
});
console.log(JSON.stringify(summaries, null, 2));
