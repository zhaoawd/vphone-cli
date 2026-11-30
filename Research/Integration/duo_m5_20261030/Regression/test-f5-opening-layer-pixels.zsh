#!/bin/zsh
# Replay recorded B reversals from their original samples.
set -euo pipefail
[[ $# == 3 || ( $# == 4 && $4 == --require-held-pages ) ]] || { print -u2 'Expected <round-1> <compiled F5AnimationFrames or --fixture-glyphs> <new output directory> [--require-held-pages]'; exit 2; }
reg=${0:a:h}
node "$reg/f5-opening-layer-pixels.mjs" "$@"
node --input-type=module - "$3" "$1" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {execFileSync} from 'node:child_process';
import path from 'node:path';

const out = process.argv[2];
const data = JSON.parse(fs.readFileSync(path.join(out,'aligned.json')));
if (data.boot==='0C49DDF7-1EEE-4BAD-8141-AF4887454158') {
    assert.equal(data.foldDisplaySHA256,'e7057913f3870f495fdf619b6d22f916706a0467117aea11c3ba2e1a7a74c76d');
    assert.deepEqual(data.held.map(s=>s.tick),[...Array(17).fill(217),218]);
    const portals=data.layers.filter(s=>s.role==='portal');
    assert.deepEqual(portals.map(s=>s.tick),[218,218,218]);
    const masks=data.layers.filter(s=>s.role==='mask');
    assert.deepEqual(masks.map(s=>s.tick),[217,217,null,217]);
    assert.notEqual(masks[0].layer,masks.at(-1).layer);
    const png=s=>fs.readFileSync(path.join(out,s.file));
    assert.ok(png(masks[0]).equals(png(masks.at(-1))));
    const before=data.inner.find(s=>s.file==='guest-44.png');
    const after=data.inner.find(s=>s.file==='guest-45.png');
    assert.deepEqual([before.tick,after.tick],[218,217]);
    assert.ok(before.pts[1]<after.pts[0] && after.pts[0]<=25.666667 && 25.666667<=after.pts[1]);
    assert.ok(portals.at(-1).pts[1]<25.636667 && masks.at(-1).pts[0]<=25.705 && 25.705<=masks.at(-1).pts[1]);

    // The MOV blends two page geometries. Compare patches unique to each
    // bar position, including the clear 217 and OCR-readable 218 controls.
    const round=process.argv[3];
    const times=JSON.parse(fs.readFileSync(path.join(round,'movie-timing.json'))).samples.map(s=>s.pts);
    const pts=[25.333333,25.636667,25.666667,25.705,25.733333];
    const indices=pts.map(t=>times.indexOf(t));
    assert.ok(indices.every(i=>i>=0));
    assert.deepEqual(indices.slice(2),[1,2,3].map(step=>indices[1]+step));
    const select=indices.map(i=>'eq(n,'+i+')').join('+');
    const rgb=execFileSync('ffmpeg',['-nostdin','-v','error','-i',path.join(round,'recording.mov'),
        '-vf',"select='"+select+"',scale=240:200",'-fps_mode','passthrough','-pix_fmt','rgb24','-f','rawvideo','-']);
    assert.equal(rgb.length,pts.length*240*200*3);
    const positions=[[217,112,75],[218,162,75],[226,75,99]];
    const winners=pts.map((_,i)=>{
        const strengths=positions.map(([tick,x,y])=>{
            let sum=0;
            for(let dy=-1;dy<=1;dy++) for(let dx=-1;dx<=1;dx++)
                sum+=rgb[((i*200+y+dy)*240+x+dx)*3+1];
            return {tick,green:sum/9};
        }).sort((a,b)=>b.green-a.green);
        assert.ok(strengths[0].green-strengths[1].green>8);
        return strengths[0].tick;
    });
    assert.deepEqual(winners,[217,218,217,217,226]);
    console.log('Verified adjacent dominant pages 218 to 217, native 218 to 217, and identical 217 images from two distinct mask layers.');
    process.exit(0);
}
const phaseRuns = new Map([
    ['0F45C2D6-C821-4500-BAC5-5197D072852D',[17,2,4,'guest-59.png']],
    ['1F39BCB1-A5E3-48DE-A441-B8B4604CB517',[15,3,1,'guest-46.png']],
]);
if (phaseRuns.has(data.boot)) {
    const [oldFrames,blended,newFrames,file] = phaseRuns.get(data.boot);
    assert.equal(data.foldDisplaySHA256,'e7057913f3870f495fdf619b6d22f916706a0467117aea11c3ba2e1a7a74c76d');
    assert.deepEqual(data.reversals,[]);
    assert.deepEqual(data.held.map(s=>s.tick),[...Array(oldFrames).fill(217),...Array(blended).fill(null),...Array(newFrames).fill(218)]);
    const native=data.inner.find(s=>s.file===file);
    assert.equal(native.tick,217);
    const mask=data.layers.find(s=>s.role==='mask' && s.sample===2);
    const portal=data.layers.find(s=>s.role==='portal' && s.sample===2);
    assert.equal(mask.tick,217);
    assert.equal(portal.tick,218);
    assert.ok(mask.viewStart<=native.start && native.end<=mask.end && native.end<portal.start);
    const frames=data.movie.filter(s=>native.pts[0]<=s.pts && s.pts<=native.pts[1]);
    assert.ok(frames.length>=1 && frames.every(s=>s.tick===217));
    console.log('Verified the native and submitted 217 plateau against distinct mask and portal readings.');
    process.exit(0);
}
if (data.boot==='719A3D3E-A487-4F8F-A491-640E52C7BC07') {
    assert.equal(data.foldDisplaySHA256,'e7057913f3870f495fdf619b6d22f916706a0467117aea11c3ba2e1a7a74c76d');
    assert.deepEqual(data.reversals,[]);
    const transition = data.movie.filter(s=>s.pts>=24.771667 && s.pts<=25.033333);
    assert.deepEqual(transition.map(s=>s.tick ?? null),[217,217,...Array(6).fill(null),216]);
    assert.ok(data.held.every(s=>s.file && fs.existsSync(path.join(out,s.file))));
    assert.deepEqual(data.held.map(s=>s.tick),[null,...Array(17).fill(216)]);
    for (const sample of [1,2]) {
        const pair = data.layers.filter(s=>s.sample===sample);
        assert.equal(pair.find(s=>s.role==='mask').tick,216);
        assert.equal(pair.find(s=>s.role==='portal').tick,218);
    }
    assert.equal(data.inner.find(s=>s.file==='guest-50.png').tick,216);
    console.log('Verified the 217 to 216 transition across six unreadable frames and the distinct mask and portal readings.');
    process.exit(0);
}
const capturedReversals = new Map([
    ['6320F5C5-9276-4F6F-BE54-9487E446F4C1',
        {older:202,newer:203,priorPTS:24.566667,revertedPTS:24.6,tail:[202],native:'guest-19.png',plateauEnd:25.4}],
    ['6F83CA7D-BA2A-474D-9165-4451968262BA',
        {older:218,newer:219,priorPTS:25.666667,revertedPTS:25.7,tail:[null,null],native:'guest-47.png',plateauEnd:26.03}],
]);
if (capturedReversals.has(data.boot)) {
    const {older,newer,priorPTS,revertedPTS,tail,native,plateauEnd} = capturedReversals.get(data.boot);
    assert.equal(data.foldDisplaySHA256,'e7057913f3870f495fdf619b6d22f916706a0467117aea11c3ba2e1a7a74c76d');
    assert.equal(data.reversals.length,1);
    const [{previous,current}] = data.reversals;
    assert.deepEqual([previous.tick,previous.pts,current.tick,current.pts],[newer,priorPTS,older,revertedPTS]);
    assert.ok(data.held.every(s=>s.file && fs.existsSync(path.join(out,s.file))));
    assert.deepEqual(data.held.map(s=>s.tick),[older,newer,...Array(13).fill(older),...tail]);
    assert.ok(data.held[1].pts[1]<previous.pts && data.held[2].pts[1]<current.pts);
    // Could the first two advancing submissions justify release? The next
    // submitted image and the MOV both go backwards before actual release.
    const report = JSON.parse(fs.readFileSync(path.join(process.argv[3],'hold-report.json')));
    const events = report.trials.find(t=>t.name===data.trial).events.filter(e=>
        e.boot_session_uuid===data.boot && e.generation===data.generation);
    const owners = events.filter(e=>e.event==='hold_follow_owner' && e.inner_owns);
    assert.equal(owners.length,1);
    const ownEvents = events.filter(e=>e.pid===owners[0].pid);
    const releases = ownEvents.filter(e=>e.event==='hold_off_request');
    assert.equal(releases.length,1);
    const submissions = ownEvents.filter(e=>e.event==='inner_hold_page');
    assert.equal(submissions.length,data.held.length);
    const [first,second,third] = submissions;
    assert.ok(owners[0].guest_uptime_after < first.guest_uptime_before &&
        first.guest_uptime_after < second.guest_uptime_before &&
        second.guest_uptime_after < third.guest_uptime_before &&
        third.guest_uptime_after < releases[0].guest_uptime_before);
    assert.ok(current.pts + 1/600 < data.requestMoviePTS + releases[0].afterRequestMs.lower/1000);
    // Rows 69–188 contain both the bar and the digits in these 256px submitted
    // pages. Compare decoded RGB, independent of PNG filtering or metadata.
    const body = s => execFileSync('ffmpeg',['-nostdin','-v','error','-i',path.join(out,s.file),
        '-vf','format=rgb24,crop=256:120:0:69','-frames:v','1','-f','rawvideo','-pix_fmt','rgb24','-']);
    const reverted = body(data.held[2]);
    assert.equal(reverted.length,256*120*3);
    assert.ok(!reverted.equals(body(data.held[1])));
    for (const s of data.held.slice(3,15)) assert.ok(reverted.equals(body(s)));
    const inner = data.inner.find(s=>s.file===native);
    assert.equal(inner.tick,older);
    for (const [role,tick] of [['mask',older],['portal',newer]]) {
        const rows = data.layers.filter(s=>s.role===role && s.tick===tick);
        assert.ok(rows.some(s=>s.pts[0]>current.pts && s.pts[1]<inner.pts[0]));
        assert.ok(rows.some(s=>s.pts[0]>inner.pts[1]));
    }
    const plateau = data.movie.filter(s=>s.pts>=current.pts && s.pts<=plateauEnd && Number.isInteger(s.tick));
    assert.ok(plateau.length>1 && plateau.every(s=>s.tick===older));
    console.log('Verified the reversal in submitted surfaces and MOV, with separate mask, portal and inner readings during the ensuing plateau.');
    process.exit(0);
}
if (data.boot==='EE2DE8A3-8013-4CEE-BA4E-3F4C2DBC3C9E') {
    assert.equal(data.boot,'EE2DE8A3-8013-4CEE-BA4E-3F4C2DBC3C9E');
    assert.equal(data.foldDisplaySHA256,'8cc6cedc0307a7bc4e1710d565bd701b2d1b19fa412bfedcbc101eeda81e084f');
    assert.equal(data.reversals.length,1);
    const [{previous,current}] = data.reversals;
    assert.deepEqual([previous.pts,previous.tick,current.pts,current.tick],[25.465,208,25.503333,207]);
    const samples = (role) => data.layers.filter(r=>r.role===role);
    assert.deepEqual(samples('portal').map(r=>r.tick),[208,208,208]);
    const masks = samples('mask');
    assert.deepEqual(masks.map(r=>r.tick),[207,207,null,207]);
    assert.notEqual(masks[0].layer,masks.at(-1).layer);
    assert.ok(samples('portal').at(-1).pts[1]<previous.pts && masks.at(-1).pts[0]>current.pts);
    assert.ok(fs.readFileSync(path.join(out,masks[0].file)).equals(fs.readFileSync(path.join(out,masks.at(-1).file))));
    const [first,before,after,following]=data.inner;
    assert.deepEqual([first.tick,before.tick,after.tick,following.tick],[207,208,207,null]);
    assert.ok(before.pts[1]<previous.pts && after.pts[0]<=current.pts && current.pts<=after.pts[1]);
    assert.ok(data.movie.filter(s=>s.pts<24.465 || s.pts>26).every(s=>s.tick==null));
    console.log('Verified portal 208, mask 207 and adjacent movie frames 208 to 207 with matching native inner captures.');
    process.exit(0);
}
assert.equal(data.boot,'333580B4-681E-4E85-82D3-5CA467BC7CAC');
assert.equal(data.foldDisplaySHA256,'ec2d7b8d1b4f67ebaf739724e0f1260bf9000eb75033f68786911648665f4e05');
assert.equal(data.reversals.length,1);
const [{previous,current}] = data.reversals;
assert.deepEqual([previous.pts,previous.tick,current.pts,current.tick],[24.233333,204,24.266667,203]);
const plateau = data.movie.filter(s=>s.pts>=current.pts && s.pts<=25.533333);
assert.ok(plateau.length===39 && plateau.every(s=>s.tick===203));
const at = (n, role) => data.layers.find(s=>s.sample===n && s.role===role);
const bytes = r => fs.readFileSync(path.join(out,r.file));
for (const role of ['mask','portal']) {
    const first = at(1,role);
    assert.ok(first.success && first.tick===203 && first.pts[0]<=current.pts && current.pts<=first.pts[1]);
}
assert.ok(bytes(at(1,'mask')).equals(bytes(at(1,'portal'))));
const inner = data.inner.find(s=>s.file==='guest-21.png');
assert.equal(inner.tick,203);
for (const [role,tick] of [['mask',203],['portal',207]]) {
    const before = at(3,role), after = at(4,role);
    assert.ok(before.success && after.success && before.end < inner.start && inner.end < after.start);
    assert.deepEqual([before.tick,after.tick],[tick,tick]);
}
const movie = data.movie.filter(s=>s.pts>=inner.pts[0] && s.pts<=inner.pts[1]);
assert.ok(movie.length>=2 && movie.every(s=>s.tick===203));
console.log('Verified the adjacent-frame reversal, identical layer images near its onset, and distinct layer counts bracketing the later inner capture.');
JS
