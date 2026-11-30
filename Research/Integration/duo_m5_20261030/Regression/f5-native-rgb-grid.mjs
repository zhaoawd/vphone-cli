import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';

function rgbGrid(bytes, width, height, side) {
    const result = [];
    for (let y = 0; y < side; y++) {
        for (let x = 0; x < side; x++) {
            const row = Math.floor((2 * y + 1) * height / (2 * side));
            const col = Math.floor((2 * x + 1) * width / (2 * side));
            const index = (row * width + col) * 3;
            result.push(bytes[index], bytes[index + 1], bytes[index + 2]);
        }
    }
    return Buffer.from(result);
}

export function nativeRGBGrid(file, width, height) {
    const bytes = execFileSync('ffmpeg', ['-nostdin','-v','error','-i', file,
        '-f','rawvideo','-pix_fmt','rgb24','pipe:1'], {maxBuffer:width * height * 3 + 65536});
    assert.equal(bytes.length, width * height * 3);
    return {rgb12:rgbGrid(bytes, width, height, 12).toString('base64'),
        maxRGB8:Math.max(...rgbGrid(bytes, width, height, 8))};
}
