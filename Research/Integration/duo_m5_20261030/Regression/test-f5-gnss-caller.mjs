import test from 'node:test';
import assert from 'node:assert/strict';
import {followWaits} from './f5-gnss-caller.mjs';

const report = [
    'Process:          WirelessRadioManagerd [54]',
    '  Thread 0x123    DispatchQueue "com.apple.WirelessRadioManager.CoreLocation"(34)',
    '   (blocked by turnstile waiting for locationd [79] thread 0x456 after 2 hops)',
    'Process:          locationd [79]',
    '  Thread 0x456    DispatchQueue "CLInternalServiceSilo"(865)',
    '   (blocked by turnstile waiting for locationd [79] thread 0xabc)',
    '  Thread 0xabc    DispatchQueue "AriHost"(52)',
].join('\n');

test('requires the recorded server PID and both destination thread IDs', () => {
    assert.equal(followWaits(report,54,79).ari.id,'0xabc');
    for (const change of [
        report.replace('thread 0x456 after','thread 0x123 after'),
        report.replace('thread 0xabc)','thread 0x456)'),
        report.replace('for locationd [79]','for locationd [80]'),
    ]) {
        assert.throws(()=>followWaits(change,54,79));
    }
});
