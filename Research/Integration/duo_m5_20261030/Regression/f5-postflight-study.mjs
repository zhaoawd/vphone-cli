// Fixed observations were transcribed from every frame of the second opening, in movie order.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {nativeRGBGrid} from './f5-native-rgb-grid.mjs';

const [lab, option] = process.argv.slice(2);
assert.ok(option === undefined || option === '--require-four-boots');
if (!lab) throw Error('Expected a directory containing the recorded postflight study');
const observations = {"ref1":[[0,213],[4,214],[5,215],[10,216],[12,217],[23,218],[26,219],[40,217],[72,237],[75,238]],"live1":[[0,214],[3,215],[7,216],[11,217],[65,219],[75,237]]};
observations.live5 = [[0,189],[3,190],[6,191],[28,198],[30,199],[33,200],[36,201],[39,202],
    [42,203],[45,204],[48,205],[51,206],[54,207],[57,208],[60,209]];
observations.ref2 = [[0,190],[2,191],[5,192],[9,193],[14,192],[24,193],[31,200],[33,201],
    [36,202],[39,203],[42,204],[45,205],[48,206],[51,207],[54,208],[57,209],[60,210],[63,211]];
const hashes = {
    live5:'9aff976a88d374cfbbb70cbaf9bb4df4f07793032283fa6b9a47bf3d1e21cd60',
    ref2:'7901607872ce4c6cb839e8a95fa4b27df962cb7a1a5c787ab2602a326217c41e',
    ref1:'ef2eb9c4033b3b615c5e39785425ccb481f74836ebb88aafc84c229bb2c0b648',
    live1:'b7a4ee69a6d9790ae77e3f36db9a980925376778c36b5bfb93a6dfa0be597ab6',
};
// Visible counters transcribed from the archived native PNGs. Two values
// denote two visible numbers in a blend. Exact file hashes bind the annotations.
const nativeFrames = {
    ref1: [
        ['guest-14.png', 1, [219], '58f58e5246012d648a9a8a4984e7e8e56415490ac163c3761f19d17830113528'],
        ['guest-15.png', 7, [217], 'b72e6f9c4b3411fca44bb4783102116b1170c9f58e244abe8b5e9999272ed3b6'],
        ['guest-16.png', 7, [220], 'f1b899c803269514a30d5fce1352ccbf54c1f362da0a68f0dfd970d50359161d'],
        ['guest-17.png', 7, [217, 235], '7f97b2d36581e698e0db6812ec417d7cf96bad97299fa3b216ea06d4124c35d3'],
    ],
    live1: [
        ['guest-14.png', 7, [217], '90820c6c71e6d6b627a95adb77729cc32175e183bc33352325a58eee1e18b559'],
        ['guest-15.png', 7, [219], 'dd6f200bad7b66de162f020473964ae948b50771616fb7de01dfae70f8f65017'],
        ['guest-16.png', 7, [219], 'cf42cafb570a8e8834b0bfff22d9cdf0ea2007618e190644525d20d4ae8e5432'],
    ],
};
// These mixed frames have two overlapping positions of the fixture bar. Compare
// equally sized, non-overlapping edge patches, calibrated on the single-page
// frames from the same MOV. The brighter edge identifies the dominant page.
const mixed = {
    live5: [{first:18,last:27,edges:[[37,191],[87,192]]}],
    ref2: [{first:13,last:17,edges:[[45,192],[95,193]]},
        {first:24,last:30,edges:[[45,192],[95,193]]}],
};
const boots = new Set();
let baseline;
const names = option ? ['ref1','live1','live5','ref2'] : ['ref1','live1'];
for (const name of names) {
    const run=path.join(lab,'runs/watch-recording-'+name+'-B'), round=path.join(run,'round-1');
    const read=f=>JSON.parse(fs.readFileSync(path.join(round,f)));
    const device=read('../device.json').result;
    const boot=device.boot_session_uuid;
    assert.ok(boot && !boots.has(boot));
    boots.add(boot);
    const env=read('../environment.json').result;
    const identity = [device.udid,device.ios_build,device.agent.binary_hash,env.libraries];
    baseline ??= identity;
    assert.deepEqual(identity,baseline);
    assert.equal(env.root_read_only,true);
    assert.deepEqual(read('../environment-after.json').result.libraries,env.libraries);
    assert.equal(env.libraries.find(lib=>lib.name==='libvphonefolddisplay.dylib').sha256,'deabafef53e09062200c06109cb89a78a486925c79053497f3bb889daf60890a');
    assert.equal(fs.readFileSync(path.join(run,'vm-exit-code.txt'),'utf8').trim(),'0');
    const trial=read('hold-report.json').trials.find(t=>t.name==='0-2-open');
    const at=e=>e.guest_uptime_before;
    const get=ev=>trial.events.find(e=>e.event===ev);
    const owner=get('hold_follow_owner'), post=get('native_mode_postflight'), off=get('hold_off_request');
    assert.equal(owner.boot_session_uuid,boot);
    assert.ok(owner.retain_outgoing && owner.inner_owns && trial.handoffVerdict==='confirmed');
    assert.equal(owner.postflight_refresh,name.startsWith('live'));
    const pages=trial.events.filter(e=>e.event==='inner_hold_page' && e.generation===owner.generation && at(e)>at(post) && at(e)<at(off));
    assert.equal(pages.length>0,owner.postflight_refresh);
    assert.ok(pages.every(e=>e.postflight_refresh && e.grid_valid));
    const ids=fs.readFileSync(path.join(round,'motion/folddisplay.log'),'utf8').split('\n')
        .filter(l=>l.includes('[F5-mask-id] ')).map(l=>JSON.parse(l.split('[F5-mask-id] ')[1]));
    assert.ok(ids.length && ids.every(e=>e.gen===owner.generation));
    const layers=[...new Map(ids.flatMap(e=>e.items).map(i=>[i.leaf,i])).values()];
    const aligned=read('movie-alignment.json');
    const zero=aligned.movieZeroAfterSamplerOriginMs;
    const toMovieRange=(start,end)=>[(1000*start+trial.clockOffset.lower-zero)/1000,
        (1000*end+trial.clockOffset.upper-zero)/1000];
    const moviePTS=e=>toMovieRange(at(e),e.guest_uptime_after);
    const target=aligned.trials.find(t=>t.name===trial.name);
    const all=read('movie-timing.json').samples.map(s=>s.pts);
    const times=all.filter(p=>p>=target.requestMoviePTS-.2 && p<=target.requestMoviePTS+target.observationEndAfterRequestMs/1000);
    const movie=path.join(round,'recording.mov');
    assert.equal(createHash('sha256').update(fs.readFileSync(movie)).digest('hex'),hashes[name]);
    const actual=JSON.parse(execFileSync('ffprobe',['-v','error','-select_streams','v:0','-show_entries',
        'frame=best_effort_timestamp_time','-of','json',movie],{encoding:'utf8'})).frames.map(f=>Number(f.best_effort_timestamp_time));
    assert.deepEqual(actual,all);
    const start=all.indexOf(times[0]), count=times.length, frameBytes=240*200*3;
    const raw=execFileSync('ffmpeg',['-nostdin','-v','error','-i',movie,'-vf',`select='between(n,${start},${start+count-1})',scale=240:200`,
        '-fps_mode','passthrough','-threads','1','-frames:v',String(count),'-pix_fmt','rgb24','-f','rawvideo','-'],{maxBuffer:count*frameBytes+1024});
    assert.equal(raw.length,count*frameBytes);
    const labels=observations[name];
    assert.equal(labels[0][0],0);
    assert.ok(labels.at(-1)[0]<count);
    const receipts=new Set(fs.readFileSync(path.join(round,'motion/ticks.tsv'),'utf8').trim().split('\n').map(l=>Number(l.split('\t')[1])));
    const spans=[],reversals=[];
    for (let i=0;i<labels.length;i++){
        const [first,digit]=labels[i], last=(labels[i+1]?.[0]??count)-1;
        assert.ok(last>=first && (digit==null || receipts.has(digit)));
        if (digit==null) continue;
        if (i && labels[i-1][1]!=null && digit<labels[i-1][1]) reversals.push({from:labels[i-1][1],to:digit,previousPTS:times[first-1],pts:times[first]});
        // Independently locate the fixture's 100-unit green bar. Only count
        // frames with an unambiguous scanline as corroboration of the digit.
        let matched=0, strongestOther=0, blended=0;
        for(let j=first;j<=last;j++){
            const blend=mixed[name]?.find(range=>j>=range.first && j<=range.last);
            if (blend) {
                const strengths=blend.edges.map(([center,tick])=>{
                    let sum=0;
                    for(let y=70;y<=80;y++) for(let x=center-1;x<=center+1;x++)
                        sum+=raw[j*frameBytes+(y*240+x)*3+1];
                    return {tick,green:sum/33};
                }).sort((a,b)=>b.green-a.green);
                assert.ok(strengths[0].green-strengths[1].green>8);
                assert.equal(strengths[0].tick,digit);
                blended++;
                continue;
            }
            const frequencies=new Map();
            for(let y=60;y<=125;y+=3){
                const runs=[];let x0=-1;
                for(let x=0;x<=240;x++){
                    const p=j*frameBytes+(y*240+x)*3;
                    const green=x<240 && Math.abs(raw[p]-112)<26 && Math.abs(raw[p+1]-212)<26 && Math.abs(raw[p+2]-173)<26;
                    if(green){if(x0<0)x0=x;}
                    else if(x0>=0){if(x-x0>=44 && x-x0<=64)runs.push([x0,x-x0]);x0=-1;}
                }
                if(runs.length!==1)continue;
                const [left,width]=runs[0];
                const candidates=Array.from({length:17},(_,r)=>r).filter(r=>
                    left>=r*.17*(width-1)-1 && left<=r*.17*(width+2)+1.5);
                if(candidates.length!==1)continue;
                const [residue]=candidates;
                frequencies.set(residue,1+(frequencies.get(residue)??0));
            }
            const ranked=[...frequencies].sort((a,b)=>b[1]-a[1]);
            if(ranked.length===1 && ranked[0][1]>=4){if(ranked[0][0]===digit%17)matched++;else strongestOther++;}
        }
        spans.push({tick:digit,first,last,frames:last-first+1,start:times[first],end:times[last],
            ms:Math.round(1000*(times[last]-times[first])),barMatches:matched,blended,otherBars:strongestOther});
    }
    if (name === 'ref1' || name === 'live1') {
        assert.ok(spans.every(s=>s.barMatches===s.frames && s.otherBars===0));
    } else {
        // Numeric labels of transitional wide-screen frames are transcribed from
        // the pinned MOV. Report separately how many had a unique color reading.
        assert.ok(spans.every(s=>s.otherBars===0));
        const partial = spans.filter(s=>s.barMatches+s.blended!==s.frames);
        assert.deepEqual(partial.map(s=>[s.tick,s.first,s.last,s.barMatches]),
            name==='live5' ? [[198,28,29,1]] : [[200,31,32,0]]);
        assert.equal(spans.reduce((sum,s)=>sum+s.blended,0),name==='live5'?10:12);
    }
    assert.equal(spans.reduce((total,s)=>total+s.frames,0),count);
    if (name==='ref1') {
        assert.equal(layers.length,2);
        assert.notEqual(layers[0].overlay,layers[1].overlay);
        assert.equal(layers[0].proxy,layers[1].proxy);
        assert.deepEqual(reversals.map(r=>[r.from,r.to]),[[219,217]]);
    } else if (name==='live1') {
        assert.equal(pages.length,5);
        assert.equal(reversals.length,0);
    }
    const frameTick = 1/600;
    const sampleDir = 'motion/samples/' + trial.name;
    const samples = read(sampleDir + '/guest-samples.json');
    const native = (nativeFrames[name] ?? []).map(([file, display, counters, hash]) => {
        const {metadata} = samples.find(sample => sample.file === file);
        assert.ok(metadata.available);
        assert.equal(metadata.source.display_id, display);
        assert.equal(metadata.source_after.display_id, display);
        const png = fs.readFileSync(path.join(round, sampleDir, file));
        assert.equal(createHash('sha256').update(png).digest('hex'), hash);
        assert.ok(counters.every(counter => receipts.has(counter)));
        const pts = toMovieRange(metadata.render_started_uptime, metadata.render_finished_uptime);
        assert.ok(pts[0] <= pts[1]);
        // Require the complete render interval to fall inside a verified MOV plateau.
        const plateau = spans.find(s => s.start + frameTick < pts[0] && pts[1] < s.end - frameTick);
        assert.ok(plateau, file);
        return {file, display, counters, pts, movieCounter: plateau.tick};
    });
    const frameDistances = [];
    const masks = ids.map(row => ({phase: row.phase, pts: toMovieRange(row.start,row.end),
        overlays: row.items.map(item => item.overlay)}));
    if (name === 'ref1') {
        const lcd = trial.events.filter(e => e.event === 'hold_frame_update' && e.display === 'LCD' &&
            e.boot_session_uuid === boot && e.generation === owner.generation && e.pid === owner.pid);
        const last = lcd.at(-1);
        assert.ok(last.guest_uptime_after < at(owner) && last.render_source === 'excluded_contexts');
        for (const [file,expected] of [['guest-12.png',true],['guest-14.png',false]]) {
            const {metadata} = samples.find(s => s.file === file);
            const png = path.join(round,sampleDir,file);
            if (expected) assert.equal(createHash('sha256').update(fs.readFileSync(png)).digest('hex'),
                '58859e1ec447f36e99fb4f2c4fb0fd612dcf589f36dcdb34e3804e19cdf2eb98');
            assert.ok(metadata.available && !metadata.resized && metadata.source.display_id===1);
            assert.deepEqual(metadata.source,metadata.source_after);
            assert.ok(last.guest_uptime_after < metadata.render_started_uptime);
            const {rgb12} = nativeRGBGrid(png,metadata.width,metadata.height);
            assert.equal(last.rgb12===rgb12,expected);
        }
        // Use the same output size and pixel format as the decoded MOV above.
        // Independent native renders can resemble a composite without proving
        // which buffer was presented to the host at the frame boundary.
        const [reversal] = reversals;
        for (const [pts,expectedFile] of [[reversal.previousPTS,'guest-14.png'],[reversal.pts,'guest-15.png']]) {
            const offset = times.indexOf(pts)*frameBytes;
            assert.ok(offset>=0);
            const errors = {};
            for (const file of ['guest-12.png','guest-14.png','guest-15.png']) {
                const scaled = execFileSync('ffmpeg',['-nostdin','-v','error','-i',path.join(round,sampleDir,file),
                    '-vf','scale=240:200','-frames:v','1','-pix_fmt','rgb24','-f','rawvideo','-']);
                assert.equal(scaled.length,frameBytes);
                let difference = 0;
                for (let i=0;i<frameBytes;i++) difference += Math.abs(scaled[i]-raw[offset+i]);
                errors[file] = difference/frameBytes;
            }
            assert.ok(Object.keys(errors).filter(f=>f!==expectedFile).every(f=>errors[f]>errors[expectedFile]));
            frameDistances.push({pts,errors});
        }
        const firstReplacement = masks.find(row => row.overlays.includes(layers[1].overlay));
        assert.equal(firstReplacement.phase, 'did_change');
        const between = masks.filter(row => row.pts[0] > reversals[0].pts + frameTick &&
            row.pts[1] < firstReplacement.pts[0]);
        assert.equal(between.length, 3);
        for (const row of between) assert.deepEqual(row.overlays, [layers[0].overlay]);
        assert.deepEqual(native.map(sample => sample.movieCounter), [219,217,217,217]);
        assert.ok(native[1].pts[1] < firstReplacement.pts[0]);
        assert.ok(firstReplacement.pts[1] < native[3].pts[0]);
    } else if (name==='live1') {
        const advance = spans.find(s => s.tick === 219).start;
        const firstSubmit = moviePTS(pages[0]);
        assert.deepEqual(native.map(sample => sample.movieCounter), [217,217,219]);
        assert.ok(native[1].pts[1] < firstSubmit[0]);
        assert.ok(firstSubmit[0] <= advance + frameTick && advance - frameTick <= firstSubmit[1]);
        assert.ok(spans.find(s => s.tick === 237).start + frameTick < moviePTS(off)[0]);
    }
    const reveals=trial.events.filter(e=>e.event==='reveal_decision').map(e=>({method:e.selector,original:e.original,returned:e.returned}));
    const longest=spans.reduce((a,b)=>a.ms>b.ms?a:b);
    assert.equal(longest.frames,{ref1:32,live1:54,live5:22,ref2:10}[name]);
    if (name==='ref2') assert.deepEqual(reversals.map(r=>[r.from,r.to]),[[193,192]]);
    if (name==='live5') assert.deepEqual(reversals,[]);
    assert.equal(reveals.length,2);
    assert.ok(reveals.every(e=>e.method==='_shouldDeferEffectUntilRevealForContext:displayContentModeCoordinator:' &&
        e.original===e.returned));
    let home;
    if (option) {
        const report = JSON.parse(fs.readFileSync(path.join(lab,'home-'+name+'.json')));
        const [scan] = report.reports;
        assert.equal(scan.boot,boot);
        assert.equal(scan.round,path.resolve(round));
        assert.equal(report.expectedFoldHash,env.libraries.find(l=>l.name==='libvphonefolddisplay.dylib').sha256);
        const opening = scan.trials.find(t=>t.name===trial.name);
        assert.ok(scan.controlHits>0 && opening.scannedFrames>count);
        assert.deepEqual(opening.homeFrames,[]);
        home = {scanned:opening.scannedFrames,detected:opening.homeFrames.length,controlHits:scan.controlHits};
    }
    console.log(JSON.stringify({name,boot,home,layers,reveals,postPages:pages.length,postToOffMs:Math.round(1000*(at(off)-at(post))),
        postPTS:moviePTS(post),offPTS:moviePTS(off),lastPostPageToOffMs:pages.length?Math.round(1000*(at(off)-at(pages.at(-1)))):null,
        reason:off.reason,strict:read('source-report.json').trials.find(t=>t.name===trial.name).failures,
        count,longest,reversals,spans,native,masks,frameDistances,postPagePTS:pages.map(moviePTS)}));
}
