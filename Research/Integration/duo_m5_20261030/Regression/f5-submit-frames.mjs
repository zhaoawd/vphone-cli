// Match optical markers in the host MOV to individual tagged guest submissions.
import fs from 'node:fs';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

export function decode(gray) {
    if (gray.length !== 128 * 128) throw Error('Expected 128x128 gray pixels');
    let code = 0;
    for (let i = 0; i < 32; i++) {
        const x = 33 + 2*i;
        const difference = gray[33*128+x] - gray[35*128+x];
        if (Math.abs(difference) < 90) return null;
        code = (code << 1) | Number(difference > 0);
    }
    const hi = code >>> 16 & 255, lo = code >>> 8 & 255;
    if (code >>> 24 !== 0xd5 || (code & 255) !== (hi ^ lo ^ 0xb6)) return null;
    return hi*256 + lo;
}

function analyze(round, useHostSamples) {
    const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
    let trace = fs.readFileSync(path.join(round, 'motion/folddisplay.log'));
    if (!fs.existsSync(path.join(round, 'current-log-response.json'))) {
        const start = read('log-size.json').result.size;
        if (!Number.isSafeInteger(start) || start < 0 || start > trace.length) throw Error('Invalid log offset');
        trace = trace.subarray(start);
    }
    const submissions = new Map(), lastBySurface = new Map(), veils = [];
    for (const line of trace.toString().split('\n')) {
        const submission = line.match(/\[F5-submit\] gen=(\d+) id=(\d+) surface=(\d+) kind=(\w+) uptime=([.\d]+)/);
        if (submission) {
            const [gen,id,surface] = submission.slice(1,4).map(Number);
            if (submissions.has(id)) throw Error('Non-unique guest submission ID '+id);
            submissions.set(id,{gen,id,surface,kind:submission[4],uptime:Number(submission[5])});
            lastBySurface.set(surface,id);
        }
        const veil = line.match(/\[F5-veil\] gen=(\d+) surface=(\d+) inner=(\d+) uptime=([.\d]+)/);
        if (veil) {
            const gen = Number(veil[1]), id = lastBySurface.get(Number(veil[2]));
            if (submissions.get(id)?.gen !== gen) throw Error('Veil source identity missing');
            veils.push({gen,opening:veil[3]==='1',sourceID:id,uptime:Number(veil[4])});
        }
    }
    if (!veils.some(v=>v.opening)) throw Error('Missing opening veil records');
    const frames = [];
    function appendFrames(media, samples, options = []) {
        const stride = 128*128;
        // PTS come from ffprobe. Number raw frames consecutively to preserve close samples at the muxer.
        const gray = execFileSync('ffmpeg',['-v','error',...options,'-i',media,'-map','0:v:0','-vf','scale=128:128:flags=area,format=gray,settb=1/30,setpts=N','-enc_time_base','filter','-fps_mode','passthrough','-f','rawvideo','-'], {maxBuffer:(samples.length+1)*stride});
        if (gray.length !== samples.length*stride) throw Error('Frame count mismatch: '+media);
        samples.forEach((sample,i)=>{
            const id = decode(gray.subarray(i*stride,(i+1)*stride));
            if (id !== null && !submissions.has(id)) throw Error('Unregistered presentation marker '+id);
            frames.push({...sample,id});
        });
    }
    if (useHostSamples) {
        const dir = path.join(round,'motion/samples');
        for (const name of fs.readdirSync(dir).filter(n=>/^\d+-\d+-open$/.test(n)).sort()) {
            const folder = path.join(dir,name);
            const samples = read(path.relative(round,path.join(folder,'samples.json'))).filter(s=>Number.isInteger(s.frame));
            if (!samples.length || samples.some((s,i)=>s.frame !== i)) throw Error('Incomplete JPEG index');
            appendFrames(path.join(folder,'frames.mjpeg'),samples.map(s=>({trial:name,frame:s.frame,sent:s.sent,received:s.received})),['-f','mjpeg']);
        }
    } else {
        const movie = path.join(round,'recording.mov');
        const times = JSON.parse(execFileSync('ffprobe',['-v','error','-select_streams','v:0','-show_frames','-show_entries','frame=pts_time','-of','json',movie])).frames;
        appendFrames(movie,times.map(t=>({pts:Number(t.pts_time)})));
    }
    for (const veil of veils) {
        const samples=frames.filter(f=>submissions.get(f.id)?.gen===veil.gen);
        veil.markedFrames=samples.length;
        veil.distinctIDs=[...new Set(samples.map(f=>f.id))];
        // Missing marker frames during a dissolve can occur. Keep those raw samples, too.
        let highest=0;
        veil.returnsToSource=[];
        for (const f of samples) {
            if (f.id===veil.sourceID && highest>f.id) veil.returnsToSource.push({...f,afterID:highest});
            highest=Math.max(highest,f.id);
        }
    }
    return {submissions:[...submissions.values()],veils,frames};
}

if (process.argv[1] && path.resolve(process.argv[1])===fileURLToPath(import.meta.url)) {
    if (process.argv.length!==3 && !(process.argv.length===4 && process.argv[3]==='--host-samples')) throw Error('Expected tagged recording round directory [--host-samples]');
    console.log(JSON.stringify(analyze(process.argv[2], process.argv[3] === '--host-samples')));
}
