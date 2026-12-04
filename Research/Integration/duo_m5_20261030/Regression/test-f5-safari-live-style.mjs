import test from 'node:test';
import assert from 'node:assert/strict';
import {trialStyle, verifySettings} from './f5-safari-live-style.mjs';

const window = {boot:'boot-a', offset:{lower:-2,upper:2}, start:900, end:1200, opening:true};
const event = {boot_session_uuid:'boot-a', guest_uptime_before:1, guest_uptime_after:1.001,
    coordinator:'SBFDisplayContentModeTransitionCoordinator', event:'transition_perform', owner:0, transition_style:'.continuousLive'};

test('recognizes a coordinator Live event in the opening request window', () => {
    assert.equal(trialStyle([event],window).matchesLive,true);
});

test('preserves Snapshot as an observed style and rejects it for a Live opening', () => {
    const result = trialStyle([{...event,transition_style:'.continuousSnapshot'}],window);
    assert.ok(result.verified);
    assert.equal(result.matchesLive,false);
});

test('excludes events from a different boot and rejects an ambiguous match', () => {
    const other = {...event,boot_session_uuid:'boot-b'};
    assert.equal(trialStyle([other],window).verified,false);
    assert.equal(trialStyle([other,event],window).matchesLive,true);
    assert.equal(trialStyle([event,event],window).verified,false);
});

test('requires known style, matching departing panel and a contained clock interval', () => {
    for (const delta of [{owner:1},{transition_style:null},{transition_style:'unavailable'},{coordinator:'other'},{guest_uptime_before:0.901}]) {
        assert.equal(trialStyle([{...event,...delta}],window).verified,false);
    }
    const closing = trialStyle([{...event,owner:1,transition_style:'.continuousSnapshot'}],{...window,opening:false});
    assert.ok(closing.verified);
    assert.equal(closing.matchesLive,false);
});

test('accepts only Live for opening and Snapshot for closing in a Safari Live trial', () => {
    for (const opening of [true, false]) {
        for (const style of ['.continuousLive', '.continuousSnapshot', '.unknown']) {
            const row = {...event, owner: opening ? 0 : 1, transition_style: style};
            const scope = {...window, opening};
            const expected = opening ? '.continuousLive' : '.continuousSnapshot';
            assert.equal(trialStyle([row], scope).matchesExpectedStyle, style === expected);
            assert.equal(trialStyle([row, row], scope).matchesExpectedStyle, false);
        }
    }
});

test('requires a single verified Live transition on each side for the Live closing experiment', () => {
    for (const opening of [true, false]) {
        const scope = {...window, opening, liveClose: true};
        const live = {...event, owner: opening ? 0 : 1, transition_style: '.continuousLive'};
        assert.equal(trialStyle([live], scope).matchesExpectedStyle, true);
        assert.equal(trialStyle([{...live, transition_style: '.continuousSnapshot'}], scope).matchesExpectedStyle, false);
        assert.equal(trialStyle([live, live], scope).matchesExpectedStyle, false);
    }
});

test('checks the closing probe and coordinator in the same process and bounded request interval', () => {
    const row = {...event, event:'safari_style_probe', pid:42, direction:'closed', original_blur:true,
        applied_blur:true, snapshot_available:false};
    const scope = {boot:window.boot, offset:window.offset, after:900, before:1200, direction:'closed', coordinatorPID:42};
    assert.equal(verifySettings([row],scope),row);
    for (const delta of [{pid:43},{boot_session_uuid:'boot-b'},{direction:'open'},{applied_blur:false},
        {snapshot_available:true},{guest_uptime_before:0.901},{guest_uptime_after:1.199}]) {
        assert.throws(() => verifySettings([{...row,...delta}],scope));
    }
    assert.throws(() => verifySettings([row,row],scope));
});

test('requires Snapshot on both panels for a native Safari recording', () => {
    for (const opening of [true, false]) {
        const scope = {...window, opening, liveOpen: false};
        const snapshot = {...event, owner: opening ? 0 : 1, transition_style: '.continuousSnapshot'};
        assert.equal(trialStyle([snapshot], scope).matchesExpectedStyle, true);
        assert.equal(trialStyle([{...snapshot, transition_style: '.continuousLive'}], scope).matchesExpectedStyle, false);
        assert.equal(trialStyle([], scope).matchesExpectedStyle, false);
    }
});
