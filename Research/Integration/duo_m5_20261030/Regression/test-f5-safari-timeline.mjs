import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import test from 'node:test';

test('fixture marks, host receipts, nested events and invalid inspector clocks', t => {
    const round = fs.mkdtempSync(path.join(os.tmpdir(), 'f5-timeline-'));
    t.after(() => fs.rmSync(round, {recursive:true, force:true}));
    const motion = path.join(round, 'motion');
    fs.mkdirSync(path.join(motion, 'samples'), {recursive:true});
    const write = (name, value) => fs.writeFileSync(path.join(motion, name), value);
    const url = 'http://192.168.1.1:12345/test-timeline';
    write('page.txt', url);
    write('samples/clock.json', JSON.stringify({epoch_ms_at_monotonic_zero:1000, observe_ms:90}));
    write('ticks.tsv', '1003\t0\n1040\t1\n1100\t2\n');
    for (let i = 1; i <= 3; i++) for (const action of ['closed', 'open']) {
        const sample = 'samples/0-' + i + '-' + action;
        fs.mkdirSync(path.join(motion, sample));
        write(sample + '/action.json', JSON.stringify({action:{sent:0, received:1}}));
    }
    const marks = [0,1,2].map(i => ({type:'TimeStamp', data:{message:'f5-tick-' + i},
        startTime:i * .04, stackTrace:{callFrames:[{url}]}}));
    const paint = {type:'Paint', startTime:.01, endTime:.011};
    const events = [...marks, paint, {type:'Composite', startTime:.009, endTime:.012, children:[paint]}];
    const run = () => {
        write('timeline.jsonl', events.map(e => JSON.stringify(e)).join('\n'));
        return spawnSync(process.execPath, [fileURLToPath(new URL('./f5-safari-timeline.mjs', import.meta.url)), round], {encoding:'utf8'});
    };
    const valid = run();
    assert.equal(valid.status, 0, valid.stderr);
    const report = JSON.parse(valid.stdout);
    assert.equal(report.paints, 1);
    assert.equal(report.trials.length, 6);
    assert.deepEqual(report.trials[0], {trial:'0-1-closed', firstTick:0, lastTick:1, matchedTicks:2,
        maxTickGapMs:40, paint:{events:1, maxGapMs:30}, composite:{events:1, maxGapMs:31}});
    marks[1].startTime = 0;
    assert.match(run().stderr, /Missing or non-advancing WebKit timestamps/);
    marks[0].stackTrace.callFrames[0].url += '-other';
    assert.match(run().stderr, /Unmatched fixture/);
});
