// Verify which transition the coordinator actually performed in each Safari trial.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {clockOffset} from './f5-hold-report.mjs';

export function trialStyle(events, {boot, offset, start, end, opening}) {
    const matches = events.filter(row => row.event === 'transition_perform' && row.boot_session_uuid === boot &&
        row.coordinator === 'SBFDisplayContentModeTransitionCoordinator')
        .map(row => ({style:row.transition_style ?? null, owner:row.owner,
            lower:row.guest_uptime_before*1000 + offset.lower, upper:row.guest_uptime_after*1000 + offset.upper}))
        .filter(row => row.upper >= start && row.lower <= end);
    const [event] = matches;
    const verified = matches.length === 1 && event.lower >= start && event.upper <= end &&
        event.lower <= event.upper && event.owner === (opening ? 0 : 1) && typeof event.style === 'string' && event.style.startsWith('.');
    const expectedStyle = opening ? '.continuousLive' : '.continuousSnapshot';
    return {events:matches, verified, matchesLive:verified && event.style === '.continuousLive',
        matchesExpectedStyle:verified && event.style === expectedStyle};
}

export function readStyles(round) {
    const json = name => JSON.parse(fs.readFileSync(path.join(round, name), 'utf8'));
    const boot = json('../device.json').result.boot_session_uuid;
    assert.ok(boot, 'Missing boot session');
    const marker = '[DEBUG-f5-hold] ';
    const events = fs.readFileSync(path.join(round,'motion/folddisplay.log'),'utf8').split('\n')
        .filter(line=>line.includes(marker)).map(line=>JSON.parse(line.slice(line.indexOf(marker)+marker.length)));
    const trials = [];
    for (let index = 1; index <= 3; index++) {
        for (const direction of ['open','closed']) {
            const name = '0-'+index+'-'+direction;
            const get = file => json('motion/samples/'+name+'/'+file+'.json');
            const before = get('app-before'), after = get('app-after');
            assert.ok(before.verified && after.verified && before.bundle_id === 'com.apple.mobilesafari' &&
                before.bundle_id === after.bundle_id && before.pid > 0 && before.pid === after.pid, name+': Safari foreground');
            const clocks = [...get('clock-before'),...get('clock-after')];
            assert.ok(clocks.length && clocks.every(c=>c.boot_session_uuid===boot), name+': boot session');
            const {action} = get('action');
            const opening = direction === 'open';
            const end = get('panel-after').received;
            assert.ok(action.response.ok && (action.params.hinge ?? action.params.position) === direction &&
                Number.isFinite(action.sent) && Number.isFinite(end) && end > action.sent, name+': action');
            trials.push({name, opening, ...trialStyle(events,{boot,offset:clockOffset(clocks),start:action.sent,end,opening})});
        }
    }
    return trials;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
    const trials = readStyles(process.argv[2]);
    console.log(JSON.stringify(trials,null,2));
    if (!trials.every(t => t.matchesExpectedStyle)) process.exitCode = 1;
}
