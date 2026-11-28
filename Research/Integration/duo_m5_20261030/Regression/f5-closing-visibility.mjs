// Replay the two color patches attached only to FoldDisplay's hold during the first Live close.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const [round] = process.argv.slice(2);
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const name = '0-1-closed';
const trial = read('source-report.json').trials.find(row => row.name === name);
const {action} = read('motion/samples/' + name + '/action.json');
assert.ok(action.response.ok && (action.params.hinge ?? action.params.position) === 'closed');
const boot = read('../device.json').result.boot_session_uuid;
const prefix = '[DEBUG-f5-hold] ';
const events = fs.readFileSync(path.join(round,'motion/folddisplay.log'),'utf8').split('\n')
    .filter(line => line.includes(prefix)).map(line => JSON.parse(line.slice(line.indexOf(prefix) + prefix.length)))
    .filter(e => e.boot_session_uuid === boot && e.event === 'closing_hold_visibility');
assert.ok(events.length >= 2 && events.every((e,i) =>
    e.pid === events[0].pid && e.generation === events[0].generation && e.phase === i && Number(e.opacity) === 1 - i % 2));
const phases = events.map(e => ({phase:e.phase, opacity:Number(e.opacity),
    lowerMs:e.guest_uptime_before * 1000 + trial.clockOffset.lower - action.sent,
    upperMs:e.guest_uptime_after * 1000 + trial.clockOffset.upper - action.sent}));

const aligned = read('movie-alignment.json').trials.find(row => row.name === name);
const origin = aligned.requestMoviePTS;
const timing = read('movie-timing.json').samples;
const first = timing.findIndex(frame => frame.pts >= origin - 0.2);
const last = timing.findLastIndex(frame => frame.pts <= origin + 2.8);
assert.ok(first >= 0 && last > first);
const width = 140, height = 204, stride = width * height * 3;
const filter = "select='between(n," + first + ',' + last + ")',scale=140:204:flags=area,format=rgb24";
const pixels = execFileSync('ffmpeg', ['-nostdin','-v','error','-i',path.join(round,'recording.mov'),
    '-vf',filter,'-fps_mode','passthrough','-f','rawvideo','-pix_fmt','rgb24','pipe:1'],
    {maxBuffer:stride * (last - first + 2)});
assert.equal(pixels.length, stride * (last - first + 1));
const marked = [];
for (let frame = first; frame <= last; frame++) {
    let magenta = 0, cyan = 0;
    for (let y = 24; y < 36; y++) {
        for (let x = 11; x <= 32; x++) {
            const i = (frame - first) * stride + 3 * (y * width + x);
            const r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
            if (x < 21 && r > 200 && b > 200 && g < 60) magenta++;
            if (x > 21 && r < 55 && b > 190 && g > 190) cyan++;
        }
    }
    if (magenta >= 28 && cyan >= 28) marked.push({index:frame, afterRequestMs:(timing[frame].pts - origin) * 1000});
}
console.log(JSON.stringify({boot, phases, marked,
    repetitions:trial.repeatedMovieLuma.map(r => ({startMs:r.startAfterRequestMs, endMs:r.endAfterRequestMs, frames:r.images})),
    nearBlackMovieMs:trial.movieDark.map(row => row.afterRequestMs),
    nearBlackCoverPNGs:trial.guestDark.filter(row => row.panel === 'LCD').map(row => row.file)}, null, 2));
