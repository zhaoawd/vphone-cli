import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {createInterface} from 'node:readline';
import {fileURLToPath} from 'node:url';

// Bound recorder uptime minus Node monotonic time with local pipe round trips.
// DispatchTime and hrtime need not have the same origin after host sleep.
export async function recorderClockOffset() {
    const script = fileURLToPath(new URL('./F5RecorderClock.swift', import.meta.url));
    const child = spawn('/usr/bin/xcrun', ['swift', script], {
        stdio: ['pipe', 'pipe', 'inherit'], timeout: 30000,
    });
    const input = createInterface({input: child.stdout});
    const lines = input[Symbol.asyncIterator]();
    let lower, upper;
    try {
        assert.equal((await lines.next()).value, 'ready', 'Recorder clock probe unavailable');
        for (let i = 0; i < 8; i++) {
            const before = process.hrtime.bigint();
            child.stdin.write('\n');
            const {value} = await lines.next();
            const after = process.hrtime.bigint();
            assert.match(value, /^\d+$/);
            const stamp = BigInt(value);
            if (lower === undefined || stamp - after > lower) lower = stamp - after;
            if (upper === undefined || stamp - before < upper) upper = stamp - before;
        }
    } finally {
        child.stdin.end();
        input.close();
    }
    // A sub-millisecond interval is narrower than the 60 Hz movie frame period.
    assert.ok(lower <= upper && upper - lower < 1000000n, 'Recorder clock offset unresolved');
    return {lower, upper, midpoint: (lower + upper) / 2n};
}
