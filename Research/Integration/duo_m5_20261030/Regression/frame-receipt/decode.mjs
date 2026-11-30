// Four guard colors label high/low bytes and their complements. Require all four.
function guard(r, g, b) {
    if (b > 155 && g > 155 && r < 95) return 0;
    if (g > 155 && r < 95 && b < 95) return 1;
    if (r > 155 && g < 95 && b < 95) return 2;
    if (r > 155 && g > 155 && b < 95) return 3;
    if (r > 155 && b > 155 && g < 95) return 4;
    return -1;
}

function scan(bytes, size, rotated, reverse) {
    const rows = Array.from({length:4}, () => new Map());
    const offset = (x,y) => {
        if (reverse) x = size-1-x;
        return 3*(rotated ? x*size+y : y*size+x);
    };
    for (let y=0; y<size; y+=size>=96 ? 2 : 1) {
        let left=-1, leftEnd=-1, row=-1, right=-1, rightEnd=-1;
        for (let x=0; x<size; x++) {
            const p=offset(x,y), color=guard(bytes[p],bytes[p+1],bytes[p+2]);
            if (left<0 && color>=0 && color<4) { left=x; row=color; }
            if (left>=0 && leftEnd<0 && color!==row) leftEnd=x;
            if (leftEnd>=0 && right<0 && color===4) right=x;
            if (right>=0 && color!==4) {rightEnd=x; break;}
        }
        if (right<0) continue;
        if (rightEnd<0) rightEnd=size;
        const start=(left+leftEnd-1)/2, end=(right+rightEnd-1)/2, pitch=(end-start)/9;
        if (pitch<0.9 || pitch<size*0.035 || Math.abs(rightEnd-right-pitch)>Math.max(1.1,pitch*0.38) ||
            Math.abs(leftEnd-left-pitch)>Math.max(1.1,pitch*0.38)) continue;
        let value=0;
        for (let bit=1; bit<=8; bit++) {
            const p=offset(Math.round(start+bit*pitch),y);
            const c=[bytes[p],bytes[p+1],bytes[p+2]];
            if (Math.max(...c)-Math.min(...c)>45 || (Math.min(...c)<155 && Math.max(...c)>90)) {value=-1;break;}
            value=2*value+Number(Math.min(...c)>=155);
        }
        if (value>=0) rows[row].set(value,1+(rows[row].get(value)??0));
    }
    const values=rows.map(row=>[...row].filter(([,n])=>n>=(size<24 ? 1 : 2)).map(([v])=>v));
    if (values.some(v=>v.length!==1)) return null;
    const [hi,lo,invHi,invLo]=values.flat();
    return (hi^invHi)===255 && (lo^invLo)===255 ? hi*256+lo : null;
}

export function decode(bytes,size) {
    if (bytes.length!==3*size*size) throw Error('Unexpected RGB byte count');
    const candidates=new Set();
    for (const rotated of [false,true]) for (const reverse of [false,true]) {
        const id=scan(bytes,size,rotated,reverse);
        if (id!==null) candidates.add(id);
    }
    return candidates.size===1 ? [...candidates][0] : null;
}

// The held-surface sampler reads texel centers on a fixed 12-by-12 grid.
// Its first and last columns hit the outer sides of the two colored guards.
export function decodeHeld(bytes) {
    const size=12;
    if(bytes.length!==size*size*3) throw Error('Invalid held grid');
    const values=[[],[],[],[]];
    for (let y=0;y<size;y++) {
        const p=y*size*3, row=guard(...bytes.subarray(p,p+3));
        if (row<0 || row>3 || guard(...bytes.subarray(p+33,p+36))!==4) continue;
        let value=0;
        for(let x=2;x<=9;x++) {
            const c=bytes.subarray(p+x*3,p+x*3+3);
            if(Math.min(...c)>155) value=2*value+1;
            else if(Math.max(...c)<55) value*=2;
            else {value=-1;break;}
        }
        if(value>=0) values[row].push(value);
    }
    if(values.some(v=>v.length<2 || new Set(v).size!==1)) return null;
    const [hi,lo,invHi,invLo]=values.map(v=>v[0]);
    return (hi^invHi)===255 && (lo^invLo)===255 ? hi*256+lo : null;
}

// Sample both a payload bit and its inverse. Keep grayscale mixtures for
// comparisons even when strict optical decoding rejects a frame.
export function contrast(bytes,size,bit) {
    const byteRow=bit>=8 ? 0 : 1,cell=8-bit%8;
    function median(values) {
        values.sort((a,b)=>a-b);
        const n=values.length;
        return n ? (values[(n-1)>>1]+values[n>>1])/2 : null;
    }
    const measurements=[];
    for(const rotated of [false,true]) for(const reverse of [false,true]) {
        const offset=(x,y)=>3*(rotated ? (reverse ? size-1-x : x)*size+y : y*size+(reverse ? size-1-x : x));
        const rows=[[],[]];
        for(let y=0;y<size;y+=2) {
            const spans=[];
            let prev=-1;
            for(let x=0;x<size;x++) {
                const p=offset(x,y), tag=guard(bytes[p],bytes[p+1],bytes[p+2]);
                if(tag!==prev && tag>=0) spans.push({tag,lo:x,hi:x});
                else if(tag>=0) spans.at(-1).hi=x;
                prev=tag;
            }
            for(let i=0;i<spans.length-1;i++) {
                const a=spans[i],b=spans[i+1];
                if((a.tag!==byteRow && a.tag!==byteRow+2) || b.tag!==4) continue;
                const left=(a.lo+a.hi)/2,pitch=((b.lo+b.hi)/2-left)/9;
                if(pitch<size*.04 || Math.abs(a.hi-a.lo+1-pitch)>pitch*.4 ||
                    Math.abs(b.hi-b.lo+1-pitch)>pitch*.4) continue;
                const p=offset(Math.round(left+pitch*cell),y);
                const c=[bytes[p],bytes[p+1],bytes[p+2]];
                if (Math.max(...c)-Math.min(...c)<35) rows[a.tag===byteRow?0:1].push(c[1]);
            }
        }
        if(rows.every(v=>v.length>=3)) measurements.push(rows.map(median));
    }
    return measurements.length===1 ? measurements[0] : null;
}
