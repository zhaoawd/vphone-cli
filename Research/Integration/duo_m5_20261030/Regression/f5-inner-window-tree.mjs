// Associate SpringBoard's four local scene snapshots with an opening, preserving the clock bounds.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const [round, name = '0-2-open'] = process.argv.slice(2);
const read = file => JSON.parse(fs.readFileSync(path.join(round,file)));
const boot = read('../device.json').result.boot_session_uuid;
const trial = read('hold-report.json').trials.find(t => t.name === name);
assert.ok(name.endsWith('-open') && trial?.handoffVerdict === 'confirmed');
const follows = trial.events.filter(e => e.event === 'hold_follow_owner' && e.inner_owns && e.retain_outgoing);
assert.equal(follows.length, 1, 'Expected one B-arm opening');
const [owner] = follows;
assert.equal(owner.boot_session_uuid, boot);
const first = trial.events.find(e => e.event === 'inner_hold_page' && e.pid === owner.pid && e.generation === owner.generation);
assert.ok(first);
const action = read('motion/samples/'+name+'/action.json').action;
const alignment = read('movie-alignment.json');
const timing = read('movie-timing.json').samples;
// Use only the bytes captured for this boot. The guest log is cumulative across boots.
let offset = read('log-size.json').result.size;
const chunks = [];
let end;
for (let i = 0; i === 0 || offset < end; i++) {
    const chunk = read(i ? 'log-tail-'+i+'.json' : 'current-log-response.json').result;
    end ??= chunk.total;
    assert.equal(chunk.encoding,'base64');
    const bytes = Buffer.from(chunk.content,'base64');
    const next = chunk.truncated ? chunk.next_offset : chunk.total;
    assert.ok(bytes.length && next === offset + bytes.length && next <= end);
    chunks.push(bytes);
    offset = next;
}
const bytes = Buffer.concat(chunks);
assert.ok(bytes.equals(fs.readFileSync(path.join(round,'motion/folddisplay.log'))));
const marker = '[F5-inner-tree] ';
const snapshots = bytes.toString().split('\n').filter(s => s.includes(marker))
    .map(s => JSON.parse(s.slice(s.indexOf(marker)+marker.length)))
    .filter(s => s.pid === owner.pid && s.generation === owner.generation);
assert.deepEqual(snapshots.map(s => s.phase).sort(), ['did_change','first_inner','first_plus_400','postflight_plus_150']);
const phases = snapshots.sort((a,b)=>a.start-b.start).map(s => {
    assert.ok(s.end >= s.start && !s.truncated && s.windows.length);
    const lower = s.start * 1000 + trial.clockOffset.lower, upper = s.end * 1000 + trial.clockOffset.upper;
    const pts = [lower,upper].map(t => (t-alignment.movieZeroAfterSamplerOriginMs)/1000);
    const switcher = s.windows.find(w => w.class === 'SBMainSwitcherWindow' && w.display === 7);
    const candidates = [];
    if (switcher) {
        const nodes = new Map(switcher.nodes.map(n => [n.id,n]));
        for (const n of switcher.nodes) {
            if (n.contents !== 'CASlotProxy' && n.delegate !== 'SBSwitcherSnapshotImageView' && n.delegate !== 'SBPortalView') continue;
            const chain = [];
            for (let p = n; p; p = nodes.get(p.parent)) chain.push(p);
            const hasPresentation = chain.every(p => p.presentOpacity != null && p.presentHidden != null);
            candidates.push({id:n.id, context:switcher.context, classes:chain.map(p=>p.delegate ?? p.type),
                contents:n.contents, modelAlpha:chain.reduce((a,p)=>p.hidden ? 0 : a*p.opacity,1),
                presentationAlpha:hasPresentation ? chain.reduce((a,p)=>p.presentHidden ? 0 : a*p.presentOpacity,1) : null});
        }
    }
    return {...s, candidates, afterRequestMs:[lower-action.sent, upper-action.sent],
        latencyMs:(s.start-s.origin-s.delay)*1000, sampleMs:(s.end-s.start)*1000,
        movieFrames:timing.filter(f=>f.pts>=pts[0] && f.pts<=pts[1]).map(f=>f.pts)};
});
console.log(JSON.stringify({boot,trial:name,generation:owner.generation,clockUncertaintyMs:trial.clockOffset.uncertaintyMs,phases},null,2));
