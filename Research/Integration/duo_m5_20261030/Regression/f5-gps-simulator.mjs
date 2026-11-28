// Replay one diagnostic first close. These timings are separate from the F5 gate.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';

export function reportFirstClose(device, sequence, stream, fold) {
    assert.ok(device.boot_session_uuid && device.boot_session_uuid === sequence.boot, 'Different VM boots');
    const event = name => {
        const matches = sequence.rows.filter(row => row.e === name);
        assert.equal(matches.length, 1, 'Expected one ' + name);
        return matches[0];
    };
    const old = event('pid').pid;
    assert.ok(Number.isSafeInteger(old) && old > 0);
    const close = event('closed');
    assert.equal(close.provider.current_angle, 0);
    const ack = close.provider.updated_at;
    assert.ok(Number.isFinite(ack));
    const oldLogs = stream.split('\n').filter(line =>
        new RegExp(' locationd(?:\\([^)]*\\))?\\[' + old + '\\] <\\w+>:').test(line));
    const waiting = oldLogs.some(line => line.includes('waiting for registration reply to come back'));
    assert.ok(oldLogs.length > 0, 'No startup logs for initial locationd');
    const transitions = fold.split('\n').flatMap(line => {
        const marker = '[DEBUG-f5-hold] ';
        const index = line.indexOf(marker);
        if (index < 0) return [];
        const info = JSON.parse(line.slice(index + marker.length));
        if (info.boot_session_uuid !== sequence.boot || info.event !== 'transition_perform') return [];
        return [{time:parseFloat(line), info}];
    });
    const before = transitions.filter(row => row.time < ack).at(-1);
    assert.ok(before, 'No coordinator identity before the close');
    const first = transitions.find(({time, info}) => time >= ack && time < ack + 5 &&
        info.pid === before.info.pid && info.owner === 1 && info.transition_style === '.continuousSnapshot');
    const query = event('firstQuery');
    const last = event('final');
    return {
        boot:sequence.boot, oldLocationd:old, queryEndPID:query.afterPid,
        simulatorMarker:oldLogs.some(line => line.endsWith('#Warning,GpsSimulatorTestMode,1')),
        ariWaiting:waiting, firstQuery:query.error ?? query.value,
        closeLocationd:event('closeClock').pid, closeUptime:event('closeClock').uptime,
        coordinatorDelayMs:first ? Math.round((first.time-ack)*1000) : null,
        springBoardPIDs:[...new Set(transitions.map(row => row.info.pid))],
        finalPanel:last.display ?? null, finalAngle:last.pose?.fold_angle ?? null,
    };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
    const read = file => fs.readFileSync(path.join(process.argv[2],file),'utf8');
    console.log(JSON.stringify(reportFirstClose(JSON.parse(read('device.json')).result,
        JSON.parse(read('target/sequence.json')), read('target/stream.log'), read('target/fold.log')),null,2));
}
