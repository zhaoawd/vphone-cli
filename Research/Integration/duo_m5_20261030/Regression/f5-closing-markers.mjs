// Align the two project-layer markers and optical page counts on the recording clock.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const [round, reader, output] = process.argv.slice(2);
if (!round || !reader || !output) throw Error('Expected <round-1> <F5AnimationFrames executable> <new output directory>');
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const save = (name, value) => fs.writeFileSync(path.join(output, name), JSON.stringify(value, null, 2) + '\n');
const boot = read('../device.json').result.boot_session_uuid;
const libraries = read('../environment.json').result.libraries;
assert.deepEqual(libraries, read('../environment-after.json').result.libraries);
const hash = libraries.find(item => item.name === 'libvphonefolddisplay.dylib').sha256;
const trial = '0-1-closed';
const alignment = read('movie-alignment.json');
const request = alignment.trials.find(item => item.name === trial).requestMoviePTS;
const pts = read('movie-timing.json').samples.map(sample => sample.pts);
const handoffs = fs.readFileSync(path.join(round, 'motion/handoff.tsv'), 'utf8').trim().split('\n');
const owner = handoffs.find(line => line.split('\t')[0] === trial)?.split('\t')[1];
const match = /^cover@(\d+)$/.exec(owner);
assert.ok(match, 'Missing cover ownership observation');
const end = request + Math.max(1.8, Number(match[1]) / 1000 + 1.2);
const first = pts.findIndex(t => t >= request - 0.4);
const last = pts.findLastIndex(t => t <= end);
assert.ok(first >= 0 && last > first);
fs.mkdirSync(output);
const folder = 'motion/samples/' + trial;
const zero = alignment.movieZeroAfterSamplerOriginMs;
const native = read(folder + '/guest-samples.json')
    .filter(s => s.file && s.received >= 1000 * (request - 0.18) + zero && s.sent <= 1000 * end + zero);
const file = name => path.join(round, folder, name);
// The supplied interval selects frames for OCR. Its length is not a measured freeze.
save('window.json', {trials: [{name: trial, repeatedMovieLuma: [{start: pts[first], end: pts[last],
    containedGuestRequests: [], containedOutgoingRequests: []}]}]});
const counts = JSON.parse(execFileSync(reader, [round, '--include-closes', '--report', path.join(output, 'window.json'),
    ...native.map(s => file(s.file))]));
const readings = counts.intervals[0].samples.filter(s => s.source === 'movie');
const width = 240, height = 200, size = width * height * 3;
function pixels(input, select, frames) {
    const filter = [...select, 'scale=240:200:flags=area'].join(',');
    return execFileSync('ffmpeg', ['-nostdin', '-v', 'error', '-i', input, '-vf', filter,
        '-fps_mode', 'passthrough', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], {maxBuffer: size * (frames + 1)});
}
function observe(data) {
    assert.equal(data.length, size);
    function patch(left, right, top, bottom, matches) {
        let count = 0, minX = width, maxX = -1;
        for (let y = top; y < bottom; y++) for (let x = left; x < right; x++) {
            const i = 3 * (y * width + x);
            if (matches(data[i], data[i+1], data[i+2])) {
                count++;
                minX = Math.min(x, minX);
                maxX = Math.max(x, maxX);
            }
        }
        return count >= 40 && maxX - minX >= 5 ? {minX, maxX, count} : null;
    }
    function rgb(x0) {
        const sum = [0, 0, 0];
        for (let y = 125; y < 140; y++) for (let x = x0; x < x0 + 5; x++) {
            const i = 3 * (y * width + x);
            for (let c = 0; c < 3; c++) sum[c] += data[i + c];
        }
        return sum.map(v => Math.round(v / 75));
    }
    return {
        holdFixed: patch(19, 39, 24, 40, (r,g,b) => r > 177 && b > 177 && g < 75),
        holdMoving: patch(45, 100, 24, 40, (r,g,b) => r < 80 && g > 176 && b > 176),
        mirrorFixed: patch(19, 39, 42, 59, (r,g,b) => b > 180 && g < 115 && r < 65 && b-g > 105),
        mirrorMoving: patch(45, 100, 42, 59, (r,g,b) => r > 190 && g > 65 && g < 180 && b < 65),
        // Left of, inside and right of the hold aperture, on the same page scanlines.
        rgb: [rgb(40), rgb(60), rgb(80)],
        apertureEdges: [rgb(42), rgb(50), rgb(70), rgb(78)]
    };
}
const video = pixels(path.join(round, 'recording.mov'), [`select='between(n,${first},${last})'`], last-first+1);
assert.equal(video.length, size * (last-first+1));
const movie = pts.slice(first, last+1).map((t, i) => {
    const reading = readings.find(s => s.pts === t);
    assert.ok(reading, 'Missing movie frame ' + t);
    return {pts: t, tick: reading.tick ?? null, ...observe(video.subarray(i * size, (i+1) * size))};
});
const captures = native.map(s => {
    const ref = counts.references.find(v => path.basename(v.source) === s.file);
    assert.ok(ref, 'Missing native reference ' + s.file);
    return {file: s.file, display: s.metadata.source.display_id, pts: [(s.sent-zero)/1000, (s.received-zero)/1000],
        tick: ref.tick ?? null, ...observe(pixels(file(s.file), [], 1))};
});
save('aligned.json', {boot, hash, trial, request, movie, captures, pageReceipts: counts.intervals[0].pageReceipts});
