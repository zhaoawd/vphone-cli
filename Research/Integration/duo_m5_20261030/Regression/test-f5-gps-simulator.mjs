import assert from 'node:assert/strict';
import test from 'node:test';
import {reportFirstClose} from './f5-gps-simulator.mjs';

const device = {boot_session_uuid:'test-boot'};
const sample = {boot:device.boot_session_uuid, rows:[
    {e:'pid',pid:79}, {e:'firstQuery',afterPid:79,error:'timeout'},
    {e:'closeClock',pid:420,uptime:32}, {e:'closed',provider:{current_angle:0,updated_at:500}},
    {e:'final',pose:{fold_angle:0}},
]};
const stream = [
    'Nov 28 07:55:25.1 locationd[79] <Notice>: #Warning,GpsSimulatorTestMode,1',
    'Nov 28 07:55:25.2 locationd(libARI.dylib)[79] <Debug>: waiting for registration reply to come back',
].join('\n');
function transition(time, pid) {
    return time + ' [DEBUG-f5-hold] ' + JSON.stringify({boot_session_uuid:sample.boot,
        event:'transition_perform', owner:1, transition_style:'.continuousSnapshot', pid});
}

test('keeps the first coordinator delay separate from a subsequent SpringBoard restart', () => {
    const rows = [transition(499,37),transition(500.03,37),transition(501,456)].join('\n');
    const r = reportFirstClose(device,sample,stream,rows);
    assert.equal(r.coordinatorDelayMs,30);
    assert.equal(r.simulatorMarker,true);
    assert.equal(r.ariWaiting,true);
    assert.deepEqual(r.springBoardPIDs,[37,456]);
    assert.equal(r.finalPanel,null);
});

test('does not attribute a later PID’s simulator marker, ARI wait or transition to the first PID', () => {
    const logs = stream.replaceAll('[79]','[420]')+'\nNov 28 07:55:25.0 locationd[79] <Notice>: Starting ICE client';
    const r = reportFirstClose(device,sample,logs,transition(499,37)+'\n'+transition(501,456));
    assert.equal(r.simulatorMarker,false);
    assert.equal(r.ariWaiting,false);
    assert.equal(r.coordinatorDelayMs,null);
    assert.throws(()=>reportFirstClose({boot_session_uuid:'other'},sample,logs,''));
});
