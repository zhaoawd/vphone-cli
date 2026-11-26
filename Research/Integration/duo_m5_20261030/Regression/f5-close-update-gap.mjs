// Compare LCD hold-update timestamps around the cover ownership swap in a recorded trial.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export function closeUpdateGap(trial) {
    const source = trial.holdSource;
    if (!source?.boot_session_uuid || source.generation == null || source.pid == null) return null;
    const events = trial.events.filter(row => row.boot_session_uuid === source.boot_session_uuid &&
        row.pid === source.pid && Number.isFinite(row.guest_uptime_before));
    const swaps = events.filter(row => row.event === 'swap' && row.owner === 1);
    if (swaps.length !== 1) return null;
    const swap = swaps[0].guest_uptime_before;
    const updates = events.filter(row => row.event === 'hold_frame_update' &&
        row.generation === source.generation && row.display === 'LCD').map(row => row.guest_uptime_before);
    const before = Math.max(...updates.filter(time => time < swap));
    const after = Math.min(...updates.filter(time => time > swap));
    return Number.isFinite(after - before) ? (after - before) * 1000 : null;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
    const paths = process.argv.slice(2);
    if (!paths.length) throw Error('Usage: f5-close-update-gap.mjs <hold-report.json> [...]');
    for (const report of paths) {
        const { trials } = JSON.parse(fs.readFileSync(report, 'utf8'));
        for (const trial of trials.filter(row => row.name.endsWith('-closed'))) {
            console.log(JSON.stringify({ report, trial: trial.name, updateGapMs: closeUpdateGap(trial) }));
        }
    }
}
