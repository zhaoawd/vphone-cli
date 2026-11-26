// Locate native inner-panel reads fully between an open request and release request.
import fs from 'node:fs';
import path from 'node:path';
import {isDeepStrictEqual} from 'node:util';
import {renderWindow} from './f5-source-report.mjs';

const [round] = process.argv.slice(2);
if (!round) throw Error('Expected a recorded round directory');
const read = file => JSON.parse(fs.readFileSync(path.join(round, file)));
const {movieZeroAfterSamplerOriginMs: origin} = read('movie-alignment.json');
const {samples: frames} = read('movie-timing.json');
const matches = [];
for (const trial of read('hold-report.json').trials.filter(t => t.name.endsWith('-open'))) {
    const folder = 'motion/samples/' + trial.name;
    const {action} = read(folder + '/action.json');
    const releases = trial.events.filter(e => e.event === 'hold_off_request' &&
        e.generation === trial.holdSource.generation && e.pid === trial.holdSource.pid &&
        e.boot_session_uuid === trial.holdSource.boot_session_uuid);
    if (releases.length !== 1 || !trial.clockOffset || !action.response?.ok) throw Error('Unverified opening: ' + trial.name);
    for (const sample of read(folder + '/guest-samples.json')) {
        const meta = sample.metadata;
        if (!sample.file || meta?.source?.name !== 'VPhone Duo Inner' ||
            !isDeepStrictEqual(meta.source, meta.source_after)) continue;
        const window = renderWindow(sample, trial.clockOffset);
        if (window.timing !== 'guest_render' || window.lower < action.sent || window.upper >= releases[0].host.lower) continue;
        const lower = (window.lower - origin) / 1000, upper = (window.upper - origin) / 1000;
        const movieFrames = frames.flatMap(({pts}, index) => pts >= lower && pts <= upper ? [{pts, index}] : []);
        matches.push({trial: trial.name, file: path.join(round, folder, sample.file), lower, upper, movieFrames});
    }
}
console.log(JSON.stringify(matches, null, 2));
