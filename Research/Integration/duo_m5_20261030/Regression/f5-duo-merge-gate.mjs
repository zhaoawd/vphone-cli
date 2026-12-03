// Three cold boots of the English Safari motion fixture, including a calibrated
// Home Screen detector and the original per-trial native continuity checks.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {execFileSync, spawnSync} from 'node:child_process';

const reg = path.dirname(fileURLToPath(import.meta.url));
const {values, positionals} = parseArgs({options: {
    'diagnose-round': {type: 'boolean'},
    'scan-close-home': {type: 'boolean'},
    'expected-fold-hash': {type: 'string'},
}, allowPositionals: true});
const diagnostic = values['diagnose-round'];
const expectedFoldHash = values['expected-fold-hash'];
if (expectedFoldHash !== undefined) assert.match(expectedFoldHash, /^[0-9a-f]{64}$/);
const rounds = positionals.map(p => fs.realpathSync(p));
assert.equal(rounds.length, diagnostic ? 1 : 3, 'Expected three formal rounds or --diagnose-round <round>');
assert.equal(new Set(rounds).size, rounds.length, 'Repeated round directory');
const read = file => JSON.parse(fs.readFileSync(file));
const trials = ['0-1-open', '0-1-closed', '0-2-open', '0-2-closed', '0-3-open', '0-3-closed'];
const safari = 'com.apple.mobilesafari';
const boots = new Set();
let identity;

function scan(round, pageReader) {
    const get = name => read(path.join(round, name));
    const device = get('../device.json').result;
    const boot = device.boot_session_uuid;
    assert.ok(boot && !boots.has(boot), 'Expected a distinct cold boot');
    boots.add(boot);
    const libraries = get('../environment.json').result.libraries;
    const foldHash = (entries, phase) => {
        const matches = entries.filter(row => row.name === 'libvphonefolddisplay.dylib');
        const message = `Unexpected FoldDisplay hash ${phase} recording: ${round}`;
        assert.equal(matches.length, 1, message);
        assert.match(matches[0].sha256, /^[0-9a-f]{64}$/, message);
        return matches[0].sha256;
    };
    const before = foldHash(libraries, 'before');
    if (expectedFoldHash !== undefined) {
        assert.equal(before, expectedFoldHash, `Unexpected FoldDisplay hash before recording: ${round}`);
    }
    if (!diagnostic || expectedFoldHash !== undefined) {
        const after = foldHash(get('../environment-after.json').result.libraries, 'after');
        assert.equal(after, before, `Unexpected FoldDisplay hash after recording: ${round}`);
    }
    const candidate = {device: device.udid, build: device.ios_build, agent: device.agent.binary_hash,
        libraries: libraries.map(({name, sha256}) => [name, sha256]).sort((a,b) => a[0].localeCompare(b[0]))};
    assert.ok(candidate.device && candidate.build);
    assert.match(candidate.agent, /^[0-9a-f]{64}$/);
    identity ??= candidate;
    assert.deepEqual(candidate, identity, 'Guest components changed between cold boots');
    const clock = get('motion/samples/clock.json');
    assert.ok(clock.app === safari && clock.guest_clock && !clock.aod);
    assert.ok(clock.guest_capture === 'native' || (diagnostic && clock.guest_capture === null));
    if (!diagnostic) {
        assert.equal(clock.sweep_s, 0, 'Formal runs use the original hinge action');
        assert.equal(fs.readFileSync(path.join(round,'driver-exit.txt'),'utf8').trim(), '0', 'Driver did not complete');
    }
    let original = trials.map(name => ({name, failures: ['native_continuity_unmeasured']}));
    if (clock.guest_capture === 'native') {
        const strict = spawnSync(process.execPath, [path.join(reg, 'f5-source-report.mjs'), round, '--require-native-continuity'],
            {encoding:'utf8', maxBuffer:64*1024*1024});
        if (strict.error || ![0,1].includes(strict.status) || !strict.stdout) throw strict.error ?? Error(strict.stderr);
        original = JSON.parse(strict.stdout).trials;
    }
    assert.deepEqual(original.map(t=>t.name).sort(), [...trials].sort());
    const alignment = get('movie-alignment.json');
    const origin = alignment.movieZeroAfterSamplerOriginMs;
    const movie = path.join(round, 'recording.mov');
    const pts = JSON.parse(execFileSync('ffprobe', ['-v','error','-select_streams','v:0','-show_frames',
        '-show_entries','frame=pts_time','-of','json',movie])).frames.map(f=>Number(f.pts_time));
    assert.deepEqual(pts, get('movie-timing.json').samples.map(f=>f.pts), 'Archived PTS do not match decoded movie');
    assert.ok(pts.length && pts.every((p,i)=>Number.isFinite(p) && (!i || p>pts[i-1])));
    const selections = [];
    const windows = trials.filter(name=>name.endsWith('-open') || values['scan-close-home']).map(name=>{
        const folder = 'motion/samples/'+name;
        const before = get(folder+'/app-before.json'), after = get(folder+'/app-after.json');
        assert.ok(before.verified && after.verified && before.bundle_id === safari && after.bundle_id === safari &&
            before.pid > 0 && before.pid === after.pid, 'Safari foreground unverified: '+name);
        for (const side of ['before','after']) {
            const samples = get(folder+'/clock-'+side+'.json');
            assert.ok(samples.length && samples.every(s=>s.boot_session_uuid===boot));
        }
        const action = get(folder+'/action.json').action;
        const start = (action.sent-origin)/1000;
        const aligned = alignment.trials.find(t=>t.name===name);
        const hinge = name.split('-').at(-1);
        const expectedRequest = action.params.hinge === hinge || (diagnostic && action.params.position === hinge);
        assert.ok(action.response.ok && expectedRequest && Math.abs(start-aligned.requestMoviePTS)<0.00001);
        const end = (get(folder+'/panel-after.json').received-origin)/1000;
        assert.ok(end >= start + aligned.observationEndAfterRequestMs/1000 && pts.at(-1) >= end);
        // Include the frame already on screen at request time through the last
        // frame presented before the post-settle panel sample finished.
        const first = pts.findLastIndex(p=>p<=start), last = pts.findLastIndex(p=>p<=end);
        assert.ok(first >= 0 && last > first && (!selections.length || first > selections.at(-1).last));
        selections.push({first,last});
        return {name, first, last, start, end};
    });
    // The driver returns Home before launching Safari. Verify that Home labels
    // are actually readable on this run, independently of the opening results.
    const controlEnd = windows[0].first-1;
    assert.ok(controlEnd >= 1);
    const expr = ['between(n,0,'+controlEnd+')*not(mod(n,6))',
        ...selections.map(({first,last})=>'between(n,'+first+','+last+')')].join('+');
    const indices = pts.flatMap((_,i)=>(i<=controlEnd && i%6===0) || selections.some(w=>i>=w.first && i<=w.last) ? [i] : []);
    const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'vphone-safari-frames-'));
    try {
        execFileSync('ffmpeg', ['-nostdin','-v','error','-i',movie,'-map','0:v:0','-vf',"select='"+expr+"',setpts=N/TB",
            '-fps_mode','passthrough','-q:v','2','-start_number','0',path.join(temp,'%06d.jpg')]);
        const files = fs.readdirSync(temp).sort().map(f=>path.join(temp,f));
        assert.equal(files.length,indices.length);
        const recognized = JSON.parse(execFileSync('swift',[path.join(reg,'F5HomeScreenLabels.swift'),...files],{maxBuffer:32*1024*1024}));
        assert.deepEqual(recognized.map(hit=>hit.file),files);
        const home = recognized.flatMap(({labels},i)=>labels.length>=3 ? [{index:indices[i],pts:pts[indices[i]],labels}] : []);
        const controlHits = home.filter(frame=>frame.index<=controlEnd).length;
        const {actions} = JSON.parse(execFileSync(process.execPath, [path.join(reg, 'f5-opening-reversals.mjs'),
            round, pageReader(), '--include-closes'], {encoding:'utf8'}));
        assert.deepEqual(actions.map(a => a.trial).sort(), [...trials].sort(), 'Incomplete counter report');
        const results = original.map(t=>{
            const window = windows.find(w=>w.name===t.name);
            const failures = [...t.failures];
            const action = actions.find(a => a.trial === t.name);
            const obs = action.observation;
            const reversals = action.reversals.filter(r => r.prevPTS >= obs.requestMoviePTS);
            const pageCounter = {plateaus:obs.plateaus.tick, frames:obs.frames, readable:obs.readable, unreadable:obs.frames-obs.readable,
                readablePairs:obs.readablePairs, reversals, longestPlateauMs:Math.max(0, ...obs.plateaus.tick.map(p => p.spanMs))};
            if (!obs.readablePairs) failures.push('page_counter_unverified');
            if (reversals.length) failures.push('page_counter_reversed');
            if (!window) return {name:t.name, pageCounter, failures};
            const frames = home.filter(f=>f.index>=window.first && f.index<=window.last);
            if (frames.length) failures.push('safari_home_screen_visible');
            if (!controlHits) failures.push('home_screen_detector_unverified');
            return {...window, scannedFrames:window.last-window.first+1, homeFrames:frames, pageCounter, failures};
        });
        return {round, boot, controlHits, trials:results};
    } finally {
        fs.rmSync(temp,{recursive:true,force:true});
    }
}
// Build the Vision reader once, after identity and recording validation.
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'vphone-counter-reader-'));
const binary = path.join(scratch, 'read-frames');
function pageReader() {
    if (!fs.existsSync(binary)) execFileSync('swiftc', ['-parse-as-library', path.join(reg, 'F5AnimationFrames.swift'), '-o', binary]);
    return binary;
}
let reports;
try {
    reports = rounds.map(round => scan(round, pageReader));
} finally {
    fs.rmSync(scratch, {recursive:true, force:true});
}
const passed = reports.flatMap(r=>r.trials).filter(t=>!t.failures.length).length;
const total = reports.length * trials.length;
console.log(JSON.stringify({mode:diagnostic ? 'diagnostic' : 'merge',expectedFoldHash,guest:identity,passed,total,reports},null,2));
if (passed !== total) process.exitCode=1;
