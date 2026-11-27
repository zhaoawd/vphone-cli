// Replay read-only launchd observations with queries from the same VM session.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';

function active(description, name) {
    const header = '"' + name + '" = {';
    const blocks = description.split(header);
    assert.equal(blocks.length, 2, 'Missing or ambiguous endpoint ' + name);
    const closingBrace = blocks[1].indexOf('}');
    assert.ok(closingBrace >= 0);
    const state = /^\s*active = ([01])\s*$/m.exec(blocks[1].slice(0, closingBrace));
    assert.ok(state, 'Unknown state for ' + name);
    return Number(state[1]);
}

export function summarize(boot, samples, queries) {
    assert.ok(typeof boot === 'string' && boot.length > 0 && samples.length > 0);
    const owners = new Set();
    const generations = [];
    let previousEnd = -1;
    for (const sample of samples) {
        assert.equal(sample.boot, boot);
        assert.ok(sample.before >= previousEnd && sample.after >= sample.before);
        previousEnd = sample.after;
        assert.ok(Number.isSafeInteger(sample.pid) && sample.pid > 0);
        const owner = /^\s*pid = (\d+)$/m.exec(sample.endpoint);
        assert.ok(owner && /^(?:user\/\d+|system)\/com\.apple\.CommCenter = \{/m.test(sample.endpoint));
        owners.add(Number(owner[1]));
        if (sample.pid !== generations.at(-1)?.locationd) {
            generations.push({locationd:sample.pid, samples:0, ariActive:0, telephonyActive:0});
        }
        const group = generations.at(-1);
        group.samples++;
        group.ariActive += active(sample.endpoint, 'com.apple.commcenter.ari.rt.xpc');
        group.telephonyActive += active(sample.endpoint, 'com.apple.commcenter.xpc');
    }
    assert.equal(owners.size, 1, 'CommCenter changed PID across samples');
    const known = new Set(generations.map(g => g.locationd));
    const observations = queries.map(q => {
        assert.ok(q.sent >= samples[0].before && q.done >= q.sent && q.done <= previousEnd);
        assert.ok(known.has(q.pid) && known.has(q.afterPid));
        assert.ok(typeof q.result.enabled === 'boolean' || typeof q.result.error === 'string');
        return {from:q.pid, to:q.afterPid, durationMs:q.done-q.sent, result:q.result};
    });
    return {boot, commCenter:[...owners][0], spanMs:previousEnd-samples[0].before, generations, observations};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
    const run = process.argv[2];
    const load = file => fs.readFileSync(path.join(run,file),'utf8').trim();
    const rows = file => load('target/'+file+'.jsonl').split('\n').map(line => JSON.parse(line));
    const device = JSON.parse(load('device.json')).result;
    assert.equal(device.device_name.name, 'duo-panel-geometry-20261119');
    console.log(JSON.stringify(summarize(device.boot_session_uuid,rows('samples'),rows('queries')),null,2));
}
