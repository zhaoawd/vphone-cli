// Replay a single boot, retaining uncertainty for every native and layer sample.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const [roundArg, reader, outArg, option] = process.argv.slice(2);
const direct = option === '--direct-cut-pair';
assert.ok(option === undefined || option === '--require-held-pages' || direct);
if (!outArg) throw Error('Expected <round> <compiled F5AnimationFrames or --fixture-glyphs> <new output directory> [--require-held-pages|--direct-cut-pair]');
const round = path.resolve(roundArg), out = path.resolve(outArg);
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const name = '0-2-open';
const trial = read('hold-report.json').trials.find(t => t.name === name);
assert.equal(trial.handoffVerdict, 'confirmed');
const owners = trial.events.filter(e => e.event === 'hold_follow_owner' && e.inner_owns && (direct || e.retain_outgoing));
assert.equal(owners.length, 1);
const {boot_session_uuid:boot, generation} = owners[0];
assert.equal(read('../device.json').result.boot_session_uuid, boot);
const foldHash = file => {
    const result = read(file).result;
    assert.equal(result.root_read_only, true);
    const matches = result.libraries.filter(lib => lib.name === 'libvphonefolddisplay.dylib');
    assert.equal(matches.length,1);
    assert.match(matches[0].sha256,/^[a-f0-9]{64}$/);
    return matches[0].sha256;
};
const hash = foldHash('../environment.json');
assert.equal(foldHash('../environment-after.json'),hash);
if (direct) {
    assert.equal(hash,'787e6cc710f41ac5512ef862cafc67c88faf39a21efe7dd38ac6c335a985d03e');
    assert.equal(trial.events.filter(e=>e.event==='hold_direct_cover' && e.inner_owns &&
        e.generation===generation && e.pid===owners[0].pid && e.boot_session_uuid===boot).length,1);
}
const alignment = read('movie-alignment.json');
const {requestMoviePTS, observationEndAfterRequestMs} = alignment.trials.find(t => t.name === name);
const pts = (a, b) => {
    assert.ok(Number.isFinite(a) && Number.isFinite(b) && b >= a);
    return [a + (trial.clockOffset.lower - alignment.movieZeroAfterSamplerOriginMs)/1000,
        b + (trial.clockOffset.upper - alignment.movieZeroAfterSamplerOriginMs)/1000];
};
const log = fs.readFileSync(path.join(round, 'motion/folddisplay.log'));
const initialSize = read('log-size.json').result.size;
let offset = initialSize;
for (let i = 0; ; i++) {
    const page = read(i ? 'log-tail-'+i+'.json' : 'current-log-response.json').result;
    assert.equal(page.encoding, 'base64');
    const bytes = Buffer.from(page.content, 'base64');
    assert.ok(bytes.length && log.subarray(offset-initialSize,offset-initialSize+bytes.length).equals(bytes));
    offset += bytes.length;
    assert.equal(offset, page.next_offset ?? page.total);
    if (offset === initialSize + log.length) break;
}
const rows = log.toString().split('\n').flatMap(line => {
    const marker = '[F5-layer-pixels] ', index = line.indexOf(marker);
    return index < 0 ? [] : [JSON.parse(line.slice(index + marker.length))];
});
assert.ok(rows.length && rows.every(r => r.generation === generation), 'Missing or mismatched second-opening samples');
fs.mkdirSync(out);
const images = new Set();
const layers = rows.map(({png, ...r}) => {
    assert.ok(['mask','portal'].includes(r.role) && [r.sample,r.layer].every(Number.isSafeInteger));
    const file = r.imageSample == null ? null : [r.role,r.layer,r.imageSample].join('-')+'.png';
    if (png) {
        assert.equal(r.sample,r.imageSample);
        assert.ok(!images.has(file));
        fs.writeFileSync(path.join(out,file),Buffer.from(png,'base64'));
        images.add(file);
    }
    if (file) assert.ok(images.has(file));
    return {...r, file, pts:pts(r.viewStart || r.start,r.end)};
});
// Each image is copied from the surface passed with this submission. A reused
// surface ID or a nearby independent screenshot cannot identify its contents.
const submissions = trial.events.filter(e => e.event === 'inner_hold_page' &&
    e.pid === owners[0].pid && e.generation === generation && e.boot_session_uuid === boot);
const rawPages = log.toString().split('\n').flatMap(line => {
    const marker = '[DEBUG-f5-hold] ', index = line.indexOf(marker);
    if (index < 0 || !line.includes('"inner_hold_page"')) return [];
    const event = JSON.parse(line.slice(index + marker.length));
    return event.event === 'inner_hold_page' && event.generation === generation &&
        event.pid === owners[0].pid && event.boot_session_uuid === boot ? [event] : [];
});
const pageEvidence = e => [e.guest_uptime_before,e.guest_uptime_after,e.surface_id,e.held_page_png];
assert.deepEqual(submissions.map(pageEvidence),rawPages.map(pageEvidence),
    'Submitted pages disagree with the original log');
if (option === '--require-held-pages') {
    assert.ok(submissions.length && submissions.every(e => e.grid_valid && e.held_page_png),
        'Missing submitted page pixels for this opening');
}
const held = submissions.map((e,index) => {
    let file = null;
    if (e.held_page_png) {
        const png = Buffer.from(e.held_page_png,'base64');
        assert.equal(png.subarray(0,8).toString('hex'),'89504e470d0a1a0a');
        assert.equal(png.readUInt32BE(16),256);
        assert.equal(png.readUInt32BE(20),256);
        file = 'held-'+index+'.png';
        fs.writeFileSync(path.join(out,file),png);
        images.add(file);
    }
    return {file,surfaceID:e.surface_id,pts:pts(e.guest_uptime_before,e.guest_uptime_after)};
});
const dir = 'motion/samples/'+name;
const inner = read(dir+'/guest-samples.json').filter(({file,metadata:m}) => file && m.available &&
    m.source.display_id === 7 && m.source_after?.display_id === 7 &&
    m.source.name === m.source_after.name).map(({file,metadata:m}) =>
    ({file,displayID:m.source.display_id,start:m.render_started_uptime,end:m.render_finished_uptime,
        pts:pts(m.render_started_uptime,m.render_finished_uptime)}));
assert.ok(inner.length);
const times = read('movie-timing.json').samples.filter(f => f.pts >= requestMoviePTS-0.25 &&
    f.pts <= requestMoviePTS + observationEndAfterRequestMs/1000);
assert.ok(times.length > 1);
const spec = path.join(out,'window.json');
fs.writeFileSync(spec, JSON.stringify({trials:[{name,repeatedMovieLuma:[{start:times[0].pts,
    end:times.at(-1).pts,containedGuestRequests:[],containedOutgoingRequests:[]}]}]}));
const files = [...Array.from(images,f=>path.join(out,f)), ...inner.map(f=>path.join(round,dir,f.file))];
const decoded = reader === '--fixture-glyphs'
    ? (await import('./f5-fold-page-templates.mjs')).decodeFixturePages(round,times,files,boot)
    : JSON.parse(execFileSync(reader,[round,'--report',spec,...files],{encoding:'utf8'}));
const ticks = new Map(decoded.references.map(r=>[r.source,r.tick]));
for (const r of layers) r.tick = r.success ? (ticks.get(r.file) ?? null) : null;
for (const r of [...inner, ...held]) r.tick = ticks.get(r.file) ?? null;
const movie = decoded.intervals[0].samples.filter(s=>s.source === 'movie');
assert.deepEqual(movie.map(s=>s.pts),times.map(f=>f.pts));
const reversals = movie.flatMap((r,i) => i && r.pts >= requestMoviePTS && Number.isInteger(r.tick) &&
    Number.isInteger(movie[i-1].tick) && r.tick < movie[i-1].tick ? [{previous:movie[i-1], current:r}] : []);
const output = {boot,reader:reader==='--fixture-glyphs'?'labelled glyphs and green bar (boot-specific counters only)':'Vision and green bar',foldDisplaySHA256:hash,generation,trial:name,requestMoviePTS,clockUncertaintyMs:trial.clockOffset.uncertaintyMs,
    reversals, layers, inner, held, movie};
fs.writeFileSync(path.join(out,'aligned.json'), JSON.stringify(output,null,2)+'\n');
console.log(JSON.stringify({boot,generation,reversals,readableMovie:movie.filter(r=>r.tick!=null).length,
    heldSubmissions:held.length,readableHeld:held.filter(r=>r.tick!=null).length,
    readableInner:inner.filter(r=>r.tick!=null).length,roles:['mask','portal'].map(role=>{
        const samples=layers.filter(r=>r.role===role);
        return {role,samples:samples.length,images:new Set(samples.map(r=>r.file).filter(Boolean)).size,
            readable:samples.filter(r=>r.tick!=null && r.success).length};
    })},null,2));

if (option === '--require-held-pages')
    assert.ok(held.every(r => Number.isInteger(r.tick)), 'Unreadable submitted counter; see aligned.json');
