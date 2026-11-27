import test from 'node:test';
import assert from 'node:assert/strict';
import {summarize} from './f5-ari-endpoint.mjs';

const endpoint = [
    'system/com.apple.CommCenter = {', '  pid = 104',
    '  "com.apple.commcenter.xpc" = {', '    active = 1', '  }',
    '  "com.apple.commcenter.ari.rt.xpc" = {', '    active = 0', '  }', '}',
].join('\n');
const samples = [79,419].map((pid, i) => ({boot:'boot', before:i*10, after:i*10+2, pid, endpoint}));
const crossing = {sent:1, done:11, pid:79, afterPid:419, result:{enabled:false}};

test('distinguishes both endpoints and a query spanning a restart', () => {
    const report = summarize('boot',samples,[crossing]);
    assert.deepEqual(report.generations.map(g=>[g.ariActive,g.telephonyActive]), [[0,1],[0,1]]);
    assert.deepEqual(report.observations, [{from:79,to:419,durationMs:10,result:{enabled:false}}]);
});
test('rejects a missing target, mixed boot, or a different CommCenter PID', () => {
    for (const change of [{endpoint:endpoint.replace('ari.rt','other')},{boot:'elsewhere'},
        {endpoint:endpoint.replace('pid = 104','pid = 105')}]) {
        assert.throws(()=>summarize('boot',[samples[0],{...samples[1],...change}],[crossing]));
    }
});
