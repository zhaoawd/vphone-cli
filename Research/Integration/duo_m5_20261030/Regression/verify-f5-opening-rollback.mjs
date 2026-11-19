// Replay the three paired openings. Emit the identified host frames in original MOV order.
import assert from 'node:assert/strict';
import fs from 'node:fs';

const [baseline, candidate] = process.argv.slice(2);
if (!baseline || !candidate) throw Error('Expected baseline MOV report and candidate MOV report');
const rows = ['build\tgeneration\tveil_source_id\tpts_seconds\tpresented_submit_id'];

for (const [build, file] of [['old', baseline], ['fixed', candidate]]) {
    const {submissions, veils, frames} = JSON.parse(fs.readFileSync(file));
    const byID = new Map(submissions.map(submission => [submission.id, submission]));
    const openings = veils.filter(veil => veil.opening);
    assert.equal(openings.length, 3);
    assert.ok(frames.every((frame, i) => Number.isFinite(frame.pts) && (!i || frame.pts > frames[i-1].pts)));
    let reversals = 0;
    for (const veil of openings) {
        const source = byID.get(veil.sourceID);
        assert.equal(source.gen, veil.gen);
        assert.equal(source.kind, build === 'old' ? 'initial' : 'panel');
        const presented = frames.filter(frame => byID.get(frame.id)?.gen === veil.gen);
        assert.ok(presented.some(frame => frame.id === source.id));
        assert.ok(new Set(presented.map(frame => frame.id)).size > 1);
        let highest = 0;
        let reversed = false;
        for (const frame of presented) {
            rows.push([build, veil.gen, source.id, frame.pts.toFixed(6), frame.id].join('\t'));
            if (frame.id < highest) {
                assert.equal(build, 'old', 'Candidate displayed an earlier submission');
                assert.equal(frame.id, source.id, 'Reversal does not match the veil source');
                reversed = true;
            }
            highest = Math.max(highest, frame.id);
        }
        if (reversed) reversals++;
    }
    assert.equal(reversals, build === 'old' ? 2 : 0);
}
console.log(rows.join('\n'));
