// Compare a fold's provider acknowledgement with guest coordinator and watchdog events.
// The acknowledgement is published after dispatch. It does not timestamp receipt by CoreMotion.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {clockOffset} from './f5-hold-report.mjs';

const [round, watchdogFile, selected = '0-1-closed'] = process.argv.slice(2);
assert.ok(round && watchdogFile, 'Expected <round> <vphoned watchdog log>');
const json = file => JSON.parse(fs.readFileSync(path.join(round, file), 'utf8'));
const names = [1, 2, 3].flatMap(i => ['open', 'closed'].map(h => '0-' + i + '-' + h));
const index = names.indexOf(selected);
assert.ok(index > 0, 'The selected fold needs a preceding measured fold');
const opening = selected.endsWith('-open');
const trial = (name, file) => json('motion/samples/' + name + '/' + file + '.json');
const device = json('../device.json').result;
const boot = device.boot_session_uuid;
const current = trial(selected, 'action').action;
const previous = trial(names[index - 1], 'action').action;
assert.ok(boot && device.agent.pid > 0);
for (const [action, state] of [[previous, opening ? 'closed' : 'open'], [current, opening ? 'open' : 'closed']]) {
    assert.ok(action.response.ok && action.params.hinge === state && action.response.result.source === 'coremotion' &&
        action.response.result.hinge_hid.applied && action.response.result.hinge_hid.provider_running);
}
const first = previous.response.result.hinge_hid.provider;
const last = current.response.result.hinge_hid.provider;
assert.ok(first.current_angle === (opening ? 0 : 180) && last.current_angle === (opening ? 180 : 0) && last.configuration.angle === last.current_angle &&
    last.pid === first.pid && last.service_id === first.service_id && last.dispatched > first.dispatched &&
    last.dispatch_failures === first.dispatch_failures && last.updated_at > first.updated_at, 'Unverified provider receipt');

const clocks = [...trial(selected,'clock-before'), ...trial(selected,'clock-after')];
assert.ok(clocks.length && clocks.every(c => c.boot_session_uuid === boot));
const offset = clockOffset(clocks);
const marker = '[DEBUG-f5-hold] ';
const events = fs.readFileSync(path.join(round, 'motion/folddisplay.log'), 'utf8').split('\n')
    .filter(line => line.includes(marker))
    .map(line => ({wall: parseFloat(line) * 1000, ...JSON.parse(line.slice(line.indexOf(marker) + marker.length))}))
    .filter(row => row.boot_session_uuid === boot && row.event === 'transition_perform');
assert.ok(events.length);
const differences = events.map(row => row.wall - row.guest_uptime_before * 1000);
const min = Math.min(...differences) - 1, max = Math.max(...differences) + 1;
assert.ok(max - min < 20, 'Guest clock changed during sampling');
const earliest = current.sent - offset.upper + min, latest = current.sent - offset.lower + max;
const bounds = time => [Math.floor(time - latest), Math.ceil(time - earliest)];
const receipt = last.updated_at * 1000;
const [receiptLow, receiptHigh] = bounds(receipt);
assert.ok(receiptHigh >= 0 && receiptLow <= current.received - current.sent, 'Provider receipt outside the request');
const coordinator = events.filter(e => e.owner === (opening ? 0 : 1) &&
    e.transition_style === (opening ? '.continuousLive' : '.continuousSnapshot') &&
    e.wall >= earliest - 2500 && e.wall <= latest + 4500);
const watchdog = fs.readFileSync(watchdogFile, 'utf8').split('\n').flatMap(line => {
    const match = /^(\d{4}-\d\d-\d\d) (\d\d:\d\d:\d\d\.\d+) vphoned\[(\d+):\d+\].*locationd watchdog: locationd (\d+) did not answer, killed it/.exec(line);
    if (!match || Number(match[3]) !== device.agent.pid) return [];
    // NSLog uses local guest time. Replay with TZ set to the recorded guest timezone.
    const wall = Date.parse(match[1]+'T'+match[2]);
    return Math.abs(wall - receipt) < 15000 ? [{pid:Number(match[4]), afterRequestMs:bounds(wall),
        providerReceiptAfterRestartMs:Math.round(receipt-wall)}] : [];
});
console.log(JSON.stringify({boot, rpcMs:Math.round(current.received-current.sent),
    providerReceiptAfterRequestMs:bounds(receipt), watchdog,
    coordinator:coordinator.map(e => ({afterRequestMs:bounds(e.wall), afterProviderReceiptMs:Math.round(e.wall-receipt)}))}, null, 2));
