// Regression for the paired Safari cold boot with distinct mask and portal pixels.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
const [round,alignedPath]=process.argv.slice(2);
const read=f=>JSON.parse(fs.readFileSync(path.join(round,f)));
const aligned=JSON.parse(fs.readFileSync(alignedPath));
const hash='787e6cc710f41ac5512ef862cafc67c88faf39a21efe7dd38ac6c335a985d03e';
assert.equal(aligned.foldDisplaySHA256,hash);
assert.equal(aligned.boot,read('../device.json').result.boot_session_uuid);
assert.equal(read('../vm-exit-code.txt'),0);
assert.ok(read('../shutdown.json').result.accepted);
const trial=read('hold-report.json').trials.find(row=>row.name===aligned.trial);
assert.equal(trial.handoffVerdict,'confirmed');
const events=trial.events.filter(e=>e.boot_session_uuid===aligned.boot && e.generation===aligned.generation);
const cover=events.find(e=>e.event==='hold_direct_cover' && e.inner_owns);
const off=events.find(e=>e.event==='hold_off_request' && e.pid===cover.pid);
const last=events.filter(e=>e.event==='hold_frame_update' && e.pid===cover.pid &&
    e.guest_uptime_after<cover.guest_uptime_before).at(-1);
assert.equal(last.surface_id,cover.surface_id);
const offset=aligned.requestMoviePTS, tick=1/600;
const window=[offset+cover.afterRequestMs.upper/1000+tick,offset+off.afterRequestMs.lower/1000-tick];
const release=[offset+off.afterRequestMs.lower/1000,offset+off.afterRequestMs.upper/1000];
const times=read('movie-timing.json').samples;
const byPTS=new Map(aligned.movie.map(row=>[row.pts,row.tick]));
const grid=Buffer.from(last.rgb12,'base64');
assert.equal(grid.length,432);
const movie=execFileSync('ffmpeg',['-nostdin','-v','error','-i',path.join(round,'recording.mov'),
    '-vf','format=rgb24,scale=12:12:flags=neighbor','-fps_mode','passthrough','-enc_time_base','demux','-pix_fmt','rgb24','-f','rawvideo','-'],
    {maxBuffer:432*(times.length+1)});
assert.equal(movie.length,432*times.length);
const held=[];
for(const [i,{pts}] of times.entries()) {
    if(pts<=window[0] || pts>=window[1]) continue;
    const error=grid.reduce((s,v,j)=>s+Math.abs(v-movie[i*432+j]),0)/432;
    assert.ok(error<3);
    assert.equal(byPTS.get(pts),193);
    held.push({pts,meanChannelError:error});
}
assert.ok(held.length>0);
assert.equal(aligned.reversals.length,1);
const {previous,current}=aligned.reversals[0];
assert.deepEqual([previous.tick,current.tick],[193,192]);
assert.equal(times.findIndex(f=>f.pts===current.pts),times.findIndex(f=>f.pts===previous.pts)+1);
assert.ok(previous.pts>release[1]+tick);
const mask=aligned.layers.filter(l=>l.role==='mask' && l.success);
const portal=aligned.layers.filter(l=>l.role==='portal' && l.success);
assert.deepEqual(mask.map(l=>l.tick),[192,192,192]);
assert.deepEqual(portal.map(l=>l.tick),[193,193]);
assert.ok(mask.some(l=>l.pts[1]<current.pts) && mask.some(l=>l.pts[0]>current.pts));
assert.ok(portal.at(-1).pts[1]<current.pts && current.pts-portal.at(-1).pts[1]<0.01);
const inner=aligned.inner.find(s=>s.tick===192 && s.displayID===7 && s.pts[0]<=current.pts && s.pts[1]>=current.pts);
assert.ok(inner);
console.log(JSON.stringify({boot:aligned.boot,release,previous,current,inner,
    lastSurface:last.surface_id,held,mask:mask.map(l=>[l.sample,l.tick,l.pts]),
    portal:portal.map(l=>[l.sample,l.tick,l.pts])},null,2));
