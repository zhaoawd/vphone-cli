// Join one closed posture to its new Crane service, consumer binding and coordinator.
// The guest syslog timestamps omit the year. Calibrate them to the receipt's local
// day in the same timezone; file boundaries alone do not identify a boot or PID.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const [run, watchdogFile] = process.argv.slice(2);
const read = file => fs.readFileSync(path.join(run, file), 'utf8');
const device = JSON.parse(read('device.json')).result;
const {boot, rows} = JSON.parse(read('target/sequence.json'));
assert.ok(typeof boot === 'string' && boot.length > 0);
assert.equal(boot, device.boot_session_uuid);
const relay = rows.find(r => r.e === 'relay');
assert.ok(relay?.old > 0 && relay.new > 0 && relay.old !== relay.new);
const close = rows.find(r => r.e === 'closed' && r.ms > relay.ms);
assert.equal(close?.provider.current_angle, 0);
const receipt = close.provider.updated_at * 1000;
const recovery = fs.readFileSync(watchdogFile, 'utf8').split('\n').flatMap(line => {
    const m = /^(\S+) (\S+) vphoned\[(\d+):\d+\].*locationd watchdog: locationd (\d+) did not answer, killed it/.exec(line);
    if (!m || Number(m[3]) !== device.agent.pid || Number(m[4]) !== relay.old) return [];
    const time = Date.parse(m[1] + 'T' + m[2]);
    return time <= receipt && receipt - time < 10000 ? [time] : [];
});
assert.equal(recovery.length, 1, 'Missing or ambiguous restart; check guest timezone');
const year = new Date(receipt).getFullYear();
const events = read('target/subscribe.log').split('\n').flatMap(line => {
    const m = /^(\w+\s+\d+ \d\d:\d\d:\d\d)\.(\d{6}) (locationd|SpringBoard)(?:\(([^)]+)\))?\[(\d+)\] <\w+>: (.*)$/.exec(line);
    if (!m) return [];
    const times = [year - 1, year, year + 1].map(y => Date.parse(m[1] + ' ' + y) + Number(m[2]) / 1000);
    const time = times.find(value => value >= recovery[0] && value < receipt + 10000);
    return time === undefined ? [] : [{time, process:m[3], sender:m[4], pid:Number(m[5]), message:m[6]}];
}).sort((a,b) => a.time - b.time);
const opened = events.find(e => e.process === 'locationd' && e.pid === relay.new && e.message === '[Crane] Virtual service opened');
assert.ok(opened, 'New locationd never opened the Crane service');
const coordinator = read('target/fold.log').split('\n').flatMap(line => {
    const marker = '[DEBUG-f5-hold] ';
    if (!line.includes(marker)) return [];
    const e = JSON.parse(line.slice(line.indexOf(marker) + marker.length));
    const time = parseFloat(line) * 1000;
    return e.boot_session_uuid === boot && e.event === 'transition_perform' && e.transition_style === '.continuousSnapshot' &&
        e.owner === 1 && time >= receipt && time < receipt + 10000 ? [{time, pid:e.pid}] : [];
});
assert.equal(coordinator.length, 1, 'Expected one closing transition');
const client = events.filter(e => e.process === 'SpringBoard' && e.sender === 'CoreMotion' && e.pid === coordinator[0].pid);
const available = client.find(e => e.time >= opened.time && e.message.includes('New IOHIDServiceClientRef for usage pair {65292, 33}'));
const bound = client.find(e => available && e.time >= available.time && e.message.includes('Device,usagePage,65292,usage,33,hidserviceref,old,'));
assert.ok(bound && bound.time <= coordinator[0].time + 1, 'Missing consumer binding before transition');
const ms = (a,b) => Math.round(a - b);
console.log(JSON.stringify({boot, oldPID:relay.old, newPID:relay.new, bindingEpochMs:bound.time,
    restartToBindingMs:ms(bound.time,recovery[0]), receiptToBindingMs:ms(bound.time,receipt),
    bindingToCoordinatorMs:ms(coordinator[0].time,bound.time), receiptToCoordinatorMs:ms(coordinator[0].time,receipt)}, null, 2));
