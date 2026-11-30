// Join recorder PTS, panel render intervals and owned-app receipts on the sampler clock.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import {clockOffset} from '../f5-hold-report.mjs';
import {decode,decodeHeld} from './decode.mjs';
const root=path.resolve(process.argv[2]);
const read=f=>JSON.parse(fs.readFileSync(path.join(root,f)));
const align=read('movie-alignment.json'), holds=read('hold-report.json').trials;
const timeline=read('movie-timing.json').samples;
const frames=JSON.parse(execFileSync('ffprobe',['-v','error','-select_streams','v:0','-show_frames',
    '-show_entries','frame=pts_time','-of','json',path.join(root,'recording.mov')])).frames;
assert.deepEqual(timeline.map(f=>f.pts),frames.map(f=>Number(f.pts_time)));
const bundle='org.vphone.research.FrameReceipt';
const pid=read('motion/samples/block-0-app-launch.json').pid;
const device=read('../device.json').result;
assert.equal(read('motion/samples/clock.json').app,bundle);
assert.ok(read('../shutdown.json').result.accepted);
assert.equal(read('../vm-exit-code.txt'),0);
assert.equal(fs.statSync(path.join(root,'../final-state-handles.txt')).size,0);
assert.equal(read('../environment.json').result.root_read_only,true);
assert.deepEqual(read('../environment.json').result.libraries,read('../environment-after.json').result.libraries);
assert.equal(align.trials.length,6);
const component=read('../environment.json').result.libraries.find(v=>v.name==='libvphonefolddisplay.dylib').sha256;
const receipts=new Map();
let previousSubmit=0, previousTime=0;
for(const line of fs.readFileSync(path.join(root,'receipts.tsv'),'utf8').trim().split('\n').slice(1)) {
    const [event,...cells]=line.split('\t');
    const [id,scene,first,last,caBefore,uptime,caAfter]=cells.map(Number);
    if(event==='start') continue;
    assert.ok(['present','submit','gpu'].includes(event) && id>0 && id<=65535 && caAfter>=caBefore);
    if(event==='submit') {
        assert.ok(id===previousSubmit+1 && first>=previousTime && last>=first);
        previousSubmit=id;
        previousTime=last;
    }
    const row=receipts.get(id)??{id,scene};
    assert.ok(!row[event] && row.scene===scene);
    row[event]={first,last,caBefore,uptime,caAfter};
    receipts.set(id,row);
}
function guestBounds(receipt,start,end,offset,origin) {
    if (!receipt || !(start>0) || end<start) return null;
    return [(start+receipt.uptime-receipt.caAfter)*1000+offset.lower-origin,
        (end+receipt.uptime-receipt.caBefore)*1000+offset.upper-origin];
}
const size=120, stride=size*size*3;
function pixels(file,count) {
    const raw=execFileSync('ffmpeg',['-nostdin','-v','error','-i',file,'-vf',`scale=${size}:${size}:flags=neighbor`,
        '-fps_mode','passthrough','-enc_time_base','demux','-pix_fmt','rgb24','-f','rawvideo','-'],{maxBuffer:(count+1)*stride});
    assert.equal(raw.length,count*stride);
    return raw;
}
const imageIDs=new Map();
const layerSamples=[];
for(const line of fs.readFileSync(path.join(root,'motion/folddisplay.log'),'utf8').split('\n')) {
    const raw=line.match(/\[F5-layer-pixels\] (\{.*\})$/)?.[1];
    if (!raw) continue;
    const e=JSON.parse(raw);
    const key=[e.generation,e.role,e.layer,e.imageSample].join('/');
    if(e.png) {
        assert.equal(e.imageSample,e.sample);
        const rgb=execFileSync('ffmpeg',['-nostdin','-v','error','-i','pipe:0','-vf',`scale=${size}:${size}:flags=neighbor`,
            '-pix_fmt','rgb24','-f','rawvideo','-'],{input:Buffer.from(e.png,'base64'),maxBuffer:2*stride});
        imageIDs.set(key,decode(rgb,size));
    }
    layerSamples.push({generation:e.generation,role:e.role,layer:e.layer,sample:e.sample,sourceSample:e.imageSample,
        start:e.start,end:e.end,method:e.method,id:e.success ? imageIDs.get(key)??null : null});
}
const movie=pixels(path.join(root,'recording.mov'),timeline.length);
const rows=align.trials.map(trial=>{
    const dir='motion/samples/'+trial.name+'/';
    for(const when of ['before','after']) {
        const app=read(dir+'app-'+when+'.json');
        assert.ok(app.verified && app.pid===pid && app.bundle_id===bundle);
    }
    const origin=align.movieZeroAfterSamplerOriginMs+trial.requestMoviePTS*1000;
    const hold=holds.find(h=>h.name===trial.name);
    const samples=[...read(dir+'clock-before.json'),...read(dir+'clock-after.json')];
    assert.ok(samples.every(s=>s.boot_session_uuid===device.boot_session_uuid));
    const offset=clockOffset(samples);
    assert.deepEqual(offset,hold.clockOffset);
    const events=hold.events.filter(e=>e.boot_session_uuid===device.boot_session_uuid);
    const covers=events.filter(e=>e.event==='hold_direct_cover');
    assert.ok(covers.length<=1);
    const cover=covers[0];
    const same=e=>e.generation===cover?.generation && e.pid===cover?.pid;
    const off=events.find(e=>same(e) && e.event==='hold_off_request');
    const updates=events.filter(e=>e.event==='hold_frame_update' && same(e));
    const last=updates.filter(e=>e.guest_uptime_after<cover.guest_uptime_before).at(-1);
    const surfaces=updates.map(e=>({
        id:e.grid_valid && e.rgb12 ? decodeHeld(Buffer.from(e.rgb12,'base64')) : null,
        surface:e.surface_id, display:e.display, time:e.afterRequestMs,
        held:e===last && cover.surface_id===e.surface_id}));
    const movieFrames=[];
    for(const [index,{pts}] of timeline.entries()) {
        const ms=(pts-trial.requestMoviePTS)*1000;
        if(ms<0 || ms>trial.observationEndAfterRequestMs) continue;
        movieFrames.push({index,ms,id:decode(movie.subarray(index*stride,(index+1)*stride),size)});
    }
    const native=read(dir+'guest-samples.json').map(sample=>{
        const m=sample.metadata;
        if(!m?.available || !sample.file || m.source?.display_id!==m.source_after?.display_id) return {id:null};
        return {file:sample.file,panel:m.source.display_id,
            time:[m.render_started_uptime*1000+offset.lower-origin,m.render_finished_uptime*1000+offset.upper-origin],
            id:decode(pixels(path.join(root,dir,sample.file),1),size)};
    });
    const reversals=[];
    for(let i=1;i<movieFrames.length;i++) {
        const a=movieFrames[i-1], b=movieFrames[i];
        if(a.id!==null && b.id!==null && a.id>b.id) {
            reversals.push({from:a.id,to:b.id,prevMs:a.ms,ms:b.ms,
                afterRelease:off ? a.ms>off.afterRequestMs.upper+1000/600 : null});
        }
    }
    const layers=layerSamples.filter(e=>e.generation===cover?.generation &&
        e.start*1000+offset.lower>=origin-500 && e.end*1000+offset.upper<=origin+trial.observationEndAfterRequestMs+500)
        .map(e=>({...e,time:[e.start*1000+offset.lower-origin,e.end*1000+offset.upper-origin]}));
    const frames=[...receipts.values()].filter(r=>r.submit).map(r=>({
        id:r.id,scene:r.scene,submit:guestBounds(r.submit,r.submit.first,r.submit.last,offset,origin),
        gpu:guestBounds(r.gpu,r.gpu?.first,r.gpu?.last,offset,origin),
        presented:guestBounds(r.present,r.present?.first,r.present?.first,offset,origin),
        callback:guestBounds(r.present,r.present?.last,r.present?.last,offset,origin)}));
    for (const {id} of [...movieFrames,...native,...layers]) if(id!==null) assert.ok(receipts.get(id)?.submit,'No matching submission for '+id);
    const ids=new Set([...movieFrames,...native,...surfaces,...layers].map(r=>r.id));
    return {name:trial.name,handoff:hold.handoffVerdict,clockUncertaintyMs:offset.uncertaintyMs,
        cover:cover?.afterRequestMs??null,off:off?.afterRequestMs??null,reason:off?.reason??null,
        surfaces,layers,movieFrames,native,reversals,receipts:frames.filter(r=>ids.has(r.id) ||
            (r.submit[1]>=-500 && r.submit[0]<=trial.observationEndAfterRequestMs+500))};
});
console.log(JSON.stringify({boot:device.boot_session_uuid,component,pid,
    submitted:[...receipts.values()].filter(r=>r.submit).length,
    callbacks:[...receipts.values()].filter(r=>r.present).length,
    positivePresentedTimes:[...receipts.values()].filter(r=>r.present?.first>0).length,rows},null,2));
