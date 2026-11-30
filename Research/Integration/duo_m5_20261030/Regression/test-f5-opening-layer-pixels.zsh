#!/bin/zsh
# Replay recorded B reversals from their original samples.
set -euo pipefail
[[ $# == 3 || ( $# == 4 && $4 == --require-held-pages ) ]] || { print -u2 'Expected <round-1> <compiled F5AnimationFrames or --fixture-glyphs> <new output directory> [--require-held-pages]'; exit 2; }
reg=${0:a:h}
node "$reg/f5-opening-layer-pixels.mjs" "$@"
node --input-type=module - "$3" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const out = process.argv[2];
const data = JSON.parse(fs.readFileSync(path.join(out,'aligned.json')));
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
if (data.boot==='6320F5C5-9276-4F6F-BE54-9487E446F4C1') {
    assert.equal(data.foldDisplaySHA256,'e7057913f3870f495fdf619b6d22f916706a0467117aea11c3ba2e1a7a74c76d');
    assert.equal(data.reversals.length,1);
    const [{previous,current}] = data.reversals;
    assert.deepEqual([previous.tick,previous.pts,current.tick,current.pts],[203,24.566667,202,24.6]);
    assert.deepEqual(data.held.map(s=>s.tick),[202,203,...Array(14).fill(202)]);
    assert.ok(data.held[1].pts[1]<previous.pts && data.held[2].pts[1]<current.pts);
    const inner = data.inner.find(s=>s.file==='guest-19.png');
    assert.equal(inner.tick,202);
    for (const [role,tick] of [['mask',202],['portal',203]]) {
        const rows = data.layers.filter(s=>s.role===role && s.tick===tick);
        assert.ok(rows.some(s=>s.pts[0]>current.pts && s.pts[1]<inner.pts[0]));
        assert.ok(rows.some(s=>s.pts[0]>inner.pts[1]));
    }
    const plateau = data.movie.filter(s=>s.pts>=current.pts && s.pts<=25.4 && s.tick!==null);
    assert.ok(plateau.length>1 && plateau.every(s=>s.tick===202));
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
