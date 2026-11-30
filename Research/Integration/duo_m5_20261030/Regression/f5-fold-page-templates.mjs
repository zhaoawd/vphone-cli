// Match only the visually labelled counter images from the selected B boot.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const side = 256, frameBytes = side*side*3;
const digest = file => createHash('sha256').update(fs.readFileSync(file)).digest('hex');
function raw(file, filter, count) {
    return execFileSync('ffmpeg',['-nostdin','-v','error','-i',file,'-vf',filter+'scale=256:256',
        '-threads','1','-fps_mode','passthrough','-frames:v',String(count),'-pix_fmt','rgb24','-f','rawvideo','-'],
        {maxBuffer:frameBytes*count+65536});
}
function features(bytes) {
    assert.equal(bytes.length,frameBytes);
    // The outgoing Safari counter lies above the inner page's counter during the fade.
    const digit = (x,y) => {
        const i = (side*y+x)*3, [r,g,b] = bytes.subarray(i,i+3);
        return r>135 && Math.max(r,g,b)-Math.min(r,g,b)<33;
    };
    let left=side,right=-1,top=side,bottom=-1;
    for (let y=149; y<188; y++) for (let x=25; x<107; x++) {
        if (!digit(x,y)) continue;
        left=Math.min(left,x); right=Math.max(right,x);
        top=Math.min(top,y); bottom=Math.max(bottom,y);
    }
    if (right-left<45 || right-left>66 || bottom-top<15 || bottom-top>29) return;
    const shape=[];
    for (let y=0;y<24;y++) for (let x=0;x<60;x++)
        shape.push(digit(Math.round(left+x*(right-left)/59),Math.round(top+y*(bottom-top)/23)));
    // Measure the green bar independently on a scanline through its interior.
    const runs=[];
    let start=-1;
    for (let x=0;x<=210;x++) {
        const i=(100*side+x)*3, [r,g,b]=bytes.subarray(i,i+3);
        if (x<210 && g-r>58 && g-b>19 && b-r>28) {
            if (start<0) start=x;
        } else if (start>=0) {
            if (x-start>=40 && x-start<=64) runs.push({barLeft:start,barWidth:x-start});
            start=-1;
        }
    }
    if (runs.length!==1) return;
    return {shape,...runs[0]};
}
// Allow one normalized pixel of edge displacement from resizing and antialiasing.
// Require each digit to match in both directions so the common "20" cannot mask a different last digit.
function glyphScore(a,b) {
    const coverage = (src,dst,start) => {
        let ink=0,matched=0;
        for (let y=0;y<24;y++) for (let x=start;x<start+20;x++) {
            if (!src[y*60+x]) continue;
            ink++;
            let hit=false;
            for (let yy=Math.max(0,y-1);yy<=Math.min(23,y+1) && !hit;yy++)
                for (let xx=Math.max(start,x-1);xx<=Math.min(start+19,x+1);xx++)
                    if (dst[yy*60+xx]) { hit=true; break; }
            if (hit) matched++;
        }
        return ink ? matched/ink : 0;
    };
    return Math.min(...[0,20,40].flatMap(start=>[coverage(a,b,start),coverage(b,a,start)]));
}
export function decodeFixturePages(round,times,files,boot) {
    const lab = name => files.find(f=>path.basename(f)===name);
    const sparse = boot==='EE2DE8A3-8013-4CEE-BA4E-3F4C2DBC3C9E';
    assert.ok(sparse || boot==='333580B4-681E-4E85-82D3-5CA467BC7CAC');
    const labels = sparse ? [
        [207,lab('mask-2-1.png'),'096c11c2e0fab5b2154a55d376aed96f3744f406e25592ffe719095e8b9a59e1'],
        [208,lab('portal-1-1.png'),'23b02f79c945c284d28aa4c46e89351fb0b0a762d8e61b2db0c1ce5e74789a99'],
    ] : [
        [203,lab('mask-2-1.png'),'0dcb7123ade504fe45f7aebb732cb59c50b9c1e61c447ed81976372f8b9df943'],
        [204,path.join(round,'motion/samples/0-2-open/guest-17.png'),'011ace00cfa72f4e10faad4b9a7b11451726e1b483ef4a658c6da8b2749f8a66'],
        [207,lab('portal-1-2.png'),'aede79f9bf09788cdfa3afe54aa6aa997f97e825bdea54765c3f01be408c3d58'],
    ];
    const templates = labels.map(([tick,file,hash])=>{
        assert.equal(digest(file),hash);
        const ref=features(raw(file,'',1));
        assert.ok(ref);
        return {tick,ref};
    });
    const ticks=fs.readFileSync(path.join(round,'motion/ticks.tsv'),'utf8').trim().split('\n').map(l=>Number(l.split('\t')[1]));
    assert.ok(templates.every(t=>ticks.includes(t.tick)));
    function read(bytes) {
        const f=features(bytes);
        if (!f) return null;
        const matches=templates.filter(({ref})=>Math.abs(f.barLeft-ref.barLeft)<=4 &&
            Math.abs(f.barWidth-ref.barWidth)<=5 && glyphScore(f.shape,ref.shape)>=0.90);
        const values=new Set(matches.map(ref=>ref.tick));
        return values.size===1 ? matches[0].tick : null;
    }
    const mov=path.join(round,'recording.mov');
    const pts=JSON.parse(execFileSync('ffprobe',['-v','error','-select_streams','v:0','-show_entries',
        'frame=best_effort_timestamp_time','-of','json',mov],{encoding:'utf8'})).frames.map(f=>Number(f.best_effort_timestamp_time));
    const first=pts.indexOf(times[0].pts);
    assert.ok(first>=0);
    assert.deepEqual(pts.slice(first,first+times.length),times.map(t=>t.pts));
    const buf=raw(mov,`select='between(n,${first},${first+times.length-1})',`,times.length);
    assert.equal(buf.length,times.length*frameBytes);
    const samples=times.map(({pts},i)=>({pts,source:'movie',tick:read(buf.subarray(i*frameBytes,(i+1)*frameBytes))}));
    const references=files.map(file=>({source:path.basename(file),tick:read(raw(file,'',1))}));
    return {intervals:[{samples}],references};
}
