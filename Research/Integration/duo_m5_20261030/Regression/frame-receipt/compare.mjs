// Compare one demonstrably different bit in the synchronized raw images.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {contrast,decode} from './decode.mjs';
const [round,reportPath,name,indexArg]=process.argv.slice(2);
const report=JSON.parse(fs.readFileSync(reportPath));
const t=report.rows.find(t=>t.name===name), reversal=t.reversals[Number(indexArg??0)];
assert.ok(reversal.afterRelease);
const xor=reversal.from^reversal.to;
const bits=Array.from({length:16},(_,i)=>i).filter(bit=>xor&(1<<bit));
function measure(file,png,filter='') {
    const bytes=execFileSync('ffmpeg',['-nostdin','-v','error','-i',file,'-vf',filter+'scale=120:120:flags=neighbor',
        '-frames:v','1','-f','rawvideo','-pix_fmt','rgb24','-'],{input:png});
    return {id:decode(bytes,120),bits:bits.map(bit=>({bit,normalAndInverse:contrast(bytes,120,bit)}))};
}
const layers=[], pngs=new Map();
for(const s of fs.readFileSync(path.join(round,'motion/folddisplay.log'),'utf8').split('\n')) {
    const match=s.match(/\[F5-layer-pixels\] (\{.*\})$/);
    if(!match) continue;
    const e=JSON.parse(match[1]);
    const key=[e.generation,e.role,e.layer,e.imageSample].join('/');
    if(e.png) pngs.set(key,Buffer.from(e.png,'base64'));
    const layer=t.layers.find(l=>l.generation===e.generation && l.role===e.role && l.layer===e.layer && l.sample===e.sample);
    if(layer && e.success && pngs.has(key)) layers.push({...layer,...measure('pipe:0',pngs.get(key))});
}
const native=t.native.filter(n=>n.time && n.time[0]<reversal.ms+250 && n.time[1]>reversal.prevMs-250)
    .map(n=>({...n,...measure(path.join(round,'motion/samples',name,n.file))}));
const movie=t.movieFrames.filter(f=>f.ms>=reversal.prevMs-80 && f.ms<=reversal.ms+160)
    .map(f=>({...f,...measure(path.join(round,'recording.mov'),undefined,`select='eq(n,${f.index})',`)}));
console.log(JSON.stringify({boot:report.boot,name,reversal,bits,movie,native,layers},null,2));
