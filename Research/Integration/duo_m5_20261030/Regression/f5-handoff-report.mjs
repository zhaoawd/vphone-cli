// Match each f5-clock transition with the guest FoldDisplay events around
// its fold request: whether the panel actually changed hands, and when the
// power handoff and the last-frame hold started and ended (ms after the
// request). Needs clock.json (f5-clock.mjs with an epoch origin) and the
// guest log read after the run.
import fs from 'node:fs';
import path from 'node:path';
import { clockOffset } from './f5-hold-report.mjs';

const [root, logPath, mode] = process.argv.slice(2);
if (!root || !logPath || (mode && mode !== '--require-handoff')) {
    throw Error('Usage: f5-handoff-report.mjs <f5-clock output> <folddisplay.log> [--require-handoff]');
}
const { epoch_ms_at_monotonic_zero: origin, sweep_s: sweep = 0, guest_clock: calibrated } = JSON.parse(fs.readFileSync(path.join(root, 'clock.json')));
const lines = fs.readFileSync(logPath, 'utf8').split('\n');
const ownership = [];
for (const line of lines) {
    if (!line.includes('[DEBUG-f5-hold]') || !line.includes('hold_follow_owner')) continue;
    const match = line.match(/^(\d+\.\d{3}) \[DEBUG-f5-hold\] (\{.*\})$/);
    if (!match) continue;
    const event = JSON.parse(match[2]);
    if (event.event === 'hold_follow_owner') ownership.push({ wall: Number(match[1]) * 1000, event });
}
const events = lines
    .map(line => line.match(/^(\d+\.\d{3}) inner display: (.*)$/))
    .filter(Boolean).map(([, t, text]) => ({ t: Number(t) * 1000, text }));
const trials = fs.readdirSync(root).filter(name => /^\d+-\d+-(open|closed)$/.test(name))
    .map(name => {
        const file = path.join(root, name, 'action.json');
        return { name, action: fs.existsSync(file) ? JSON.parse(fs.readFileSync(file)).action : null };
    }).sort((a, b) => (a.action?.sent ?? Infinity) - (b.action?.sent ?? Infinity));
let missing = !trials.length;
console.log(['trial', 'owner', 'hold_on', 'hold_off', 'hold_reason', 'handoff', 'events', 'hold_ms', 'expected_owner', 'capture_before', 'capture_after', 'verdict'].join('\t'));
for (const [index, { name, action }] of trials.entries()) {
    if (!action) { missing = true; continue; }
    const duration = Math.min(2500 + sweep * 1000, (trials[index + 1]?.action?.sent ?? Infinity) - action.sent);
    // Text logs use the guest wall clock. Anchor them at this fold's monotonic
    // ownership trace when available. Guest and host wall clocks can diverge.
    let sent = origin + action.sent;
    let timedOwner;
    if (calibrated && ownership.length) {
        const clock = ['before', 'after'].flatMap(when =>
            JSON.parse(fs.readFileSync(path.join(root, name, `clock-${when}.json`))));
        const offset = clockOffset(clock);
        const matches = ownership.filter(({ event }) =>
            event.boot_session_uuid === clock[0].boot_session_uuid &&
            event.guest_uptime_before * 1000 + offset.lower >= action.sent &&
            event.guest_uptime_after * 1000 + offset.upper <= action.sent + duration);
        timedOwner = null;
        if (matches.length === 1) {
            const {wall, event} = matches[0];
            const anchor = event.guest_uptime_after * 1000 + (offset.lower + offset.upper) / 2;
            sent = wall - (anchor - action.sent);
            timedOwner = event.inner_owns === true ? 'inner display' : event.inner_owns === false ? 'cover' : null;
        }
    }
    const end = sent + duration;
    const near = events.filter(e => e.t >= sent - 2 && e.t < end);
    const at = e => e ? Math.round(e.t - sent) : '-';
    const expected = name.endsWith('-open') ? 'inner display' : 'cover';
    const opposite = name.endsWith('-open') ? 'cover' : 'inner display';
    const owner = near.findLast(e => e.text.startsWith('panel owned by the '));
    const readPanel = when => {
        const file = path.join(root, name, `panel-${when}.json`);
        return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file)).panel ?? 'unavailable' : '-';
    };
    const before = readPanel('before');
    const after = readPanel('after');
    const logMatches = owner?.text === `panel owned by the ${expected}` && (timedOwner === undefined || timedOwner === expected);
    const captureMatches = before === opposite && after === expected;
    const hasCaptures = before !== '-' || after !== '-';
    const valid = action.response.ok && logMatches && (!hasCaptures || captureMatches);
    if (!valid) missing = true;
    const verdict = valid ? 'confirmed' : captureMatches ? 'log_mismatch' : 'unconfirmed';
    const on = near.find(e => e.text.startsWith('hold on'));
    const off = near.find(e => e.text.startsWith('hold off') && (!on || e.t >= on.t));
    const handoff = near.find(e => e.text.startsWith('handoff released'));
    console.log([name, owner ? `${owner.text.replace('panel owned by the ', '')}@${at(owner)}` : 'none',
        at(on), at(off), off ? off.text.match(/\((.*)\)/)?.[1] ?? '-' : '-',
        handoff ? `${handoff.text.match(/\((.*)\)/)?.[1]}@${at(handoff)}` : '-', near.length,
        off?.text.match(/ after (\d+) ms$/)?.[1] ?? '-', expected, before, after, verdict].join('\t'));
}
if (missing && mode === '--require-handoff') process.exitCode = 1;
