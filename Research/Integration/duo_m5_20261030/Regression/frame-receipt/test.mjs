import assert from 'node:assert/strict';
import {decode} from './decode.mjs';
const size=120;
function fixture(id,broken=false) {
    const rgb=Buffer.alloc(size*size*3,50);
    const guards=[0x00ffff,0x00ff00,0xff0000,0xffff00];
    for(let y=12;y<108;y++) for(let x=10;x<110;x++) {
        const row=Math.floor((y-12)/24),col=Math.floor((x-10)/10);
        const white=((id>>(8-col+(row%2===0 ? 8 : 0)))&1) ^ Number(row>=2) ^ Number(broken && row===3 && col===3);
        const color=col===0 ? guards[row] : col===9 ? 0xff00ff : white ? 0xeeeeee : 0x121212;
        rgb.writeUIntBE(color,3*(y*size+x),3);
    }
    return rgb;
}
for(const id of [0,1,255,256,0x1234,0xffff]) assert.equal(decode(fixture(id),size),id);
assert.equal(decode(fixture(35,true),size),null);
assert.equal(decode(Buffer.alloc(size*size*3),size),null);
const {contrast}=await import('./decode.mjs');
const a=fixture(164), b=fixture(165);
assert.deepEqual(contrast(a,size,0),[18,238]);
assert.deepEqual(contrast(b,size,0),[238,18]);
const mixed=Buffer.from(a.map((v,i)=>(v+b[i])/2));
assert.deepEqual(contrast(mixed,size,0),[128,128]);
assert.equal(decode(mixed,size),null);
const {decodeHeld}=await import('./decode.mjs');
function grid(id) {
    const bytes=Buffer.alloc(432);
    const image=fixture(id);
    for(let row=0;row<4;row++) for(let dy=0;dy<2;dy++) for(let x=0;x<12;x++) {
        if(x===1 || x===10) continue;
        const cell=x===0 ? 0 : x===11 ? 9 : x-1;
        const at=((20+row*24)*size+15+10*cell)*3;
        bytes.set(image.subarray(at,at+3),((row*2+2+dy)*12+x)*3);
    }
    return bytes;
}
assert.equal(decodeHeld(grid(295)),295);
const corrupt=grid(295);
corrupt.fill(127,3*(8*12+2),3*(8*12+3));
assert.equal(decodeHeld(corrupt),null);
console.log('Frame ID, held grid and mixture checks passed');
