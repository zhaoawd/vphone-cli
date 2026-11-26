// Compare fixture-colored submissions with the movie, keeping host/guest clock uncertainty.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {clockOffset} from './f5-hold-report.mjs';

const read = file => JSON.parse(fs.readFileSync(file, 'utf8'));
const gate = read(process.argv[2]);
assert.equal(gate.reports.length, 1);
const [{round, boot, controlHits, trials}] = gate.reports;
assert.ok(controlHits > 0, 'Missing Home Screen control');
const file = name => path.join(round, name);
const prefix = '[DEBUG-f5-hold] ';
const events = fs.readFileSync(file('motion/folddisplay.log'), 'utf8').split('\n')
    .filter(line => line.includes(prefix))
    .map(line => JSON.parse(line.slice(line.indexOf(prefix) + prefix.length)))
    .filter(row => row.boot_session_uuid === boot);

const results = trials.filter(t => t.homeFrames).map(t => {
    const get = name => read(file('motion/samples/' + t.name + '/' + name + '.json'));
    const offset = clockOffset([...get('clock-before'), ...get('clock-after')]);
    const sent = get('action').action.sent;
    const timed = events.map(row => {
        const start = row.submitted ?? row.guest_uptime_before;
        const end = row.submitted ?? row.guest_uptime_after;
        return {event:row.event, source:row.source, generation:row.generation, panel:row.display,
            blue:row.canvas_blue, rgb:row.max_rgb,
            lowerMs:start*1000+offset.lower-sent, upperMs:end*1000+offset.upper-sent};
    }).filter(e => e.lowerMs >= 0 && e.upperMs < (t.end-t.start)*1000)
        .sort((a,b) => a.lowerMs-b.lowerMs);
    const hold = timed.filter(e => e.event === 'hold_on_commit');
    assert.equal(hold.length, 1, 'Expected one opening hold');
    const relevant = timed.filter(e => e.generation == null || e.generation === hold[0].generation);
    const first = (event, predicate = () => true) => relevant.find(e => e.event === event && predicate(e)) ?? null;
    const departing = first('hold_source');
    const stable = relevant.filter(e => e.event === 'inner_page_submit' && e.lowerMs >= 1700);
    assert.ok(departing?.blue >= 32 && stable.some(e => e.blue >= 32), 'Missing Safari color controls');
    const home = t.homeFrames.map(f => 1000*(f.pts-t.start));
    return {name:t.name, departing, swap:first('swap'), dissolve:first('hold_close_dissolve'),
        firstInnerHold:first('inner_hold_page'), firstCanvasPage:first('inner_page_submit', e => e.blue >= 32),
        firstTarget:first('target_content_detected'), release:first('hold_off_request'),
        firstHomeMs:home.at(0)??null, lastHomeMs:home.at(-1)??null, homeFrames:home.length, failures:t.failures};
});
console.log(JSON.stringify(results,null,2));
