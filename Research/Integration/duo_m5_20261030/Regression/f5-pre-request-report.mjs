// Compare the last second of Safari sampling before each hinge request.
import fs from 'node:fs';
import path from 'node:path';
import {isDeepStrictEqual} from 'node:util';
import {clockOffset} from './f5-hold-report.mjs';
import {renderWindow} from './f5-source-report.mjs';

const [root] = process.argv.slice(2);
if (!root) throw Error('Expected a recorded Safari round directory');
const read = file => JSON.parse(fs.readFileSync(path.join(root, file)));
const alignment = read('movie-alignment.json');
const timing = read('movie-timing.json');
const clock = read('motion/samples/clock.json');
if (clock.app !== 'com.apple.mobilesafari') throw Error('Expected the Safari motion fixture');
const offset = alignment.movieZeroAfterSamplerOriginMs;
const margin = 2; // ms, as in f5-source-report.
const trials = alignment.trials.map(({name, requestMoviePTS}) => {
    const folder = 'motion/samples/' + name;
    const {action, before, hinge} = read(folder + '/action.json');
    const panel = read(folder + '/panel-before.json');
    const app = read(folder + '/app-before.json');
    const samples = read(folder + '/samples.json');
    const start = action.sent - 1000;
    const end = action.sent;
    const initialAngle = hinge === 'open' ? 0 : 180;
    const expectedPanel = hinge === 'open' ? 'cover' : 'inner display';
    const stationary = row => row?.fold_angle === initialAngle && row?.screen_off === false;
    const beforeRequest = samples.filter(row => row.received >= start && row.received <= end);
    if (!['open', 'closed'].includes(hinge) || !action.response?.ok || app.bundle_id !== clock.app ||
        !app.verified || !stationary(before) ||
        panel.panel !== expectedPanel || !Number.isFinite(offset) ||
        Math.abs(offset + requestMoviePTS * 1000 - end) > 0.01 ||
        samples[0]?.sent > start || beforeRequest.length < 2 || end - beforeRequest.at(-1).received > 150 ||
        !beforeRequest.every(row => stationary(row.state))) throw Error('Unverified stationary panel: ' + name);
    const native = clock.guest_capture === 'native' ? read(folder + '/guest-samples.json') : [];
    const calibration = clock.guest_clock ? clockOffset([
        ...read(folder + '/clock-before.json'), ...read(folder + '/clock-after.json'),
    ]) : null;
    const repeatedMovieLuma = timing.repeats.filter(row => !row.dark && row.spanMs >= 150 &&
        offset + row.start * 1000 >= start + margin && offset + row.end * 1000 <= end - margin).map(row => {
        const containedOutgoingRequests = native.filter(sample => {
            if (!sample.file || !sample.metadata?.source || !isDeepStrictEqual(sample.metadata.source, panel.metadata.source) ||
                !isDeepStrictEqual(sample.metadata.source, sample.metadata.source_after)) return false;
            const window = renderWindow(sample, calibration);
            return window.lower >= offset + row.start * 1000 + margin && window.upper <= offset + row.end * 1000 - margin;
        }).map(({file}) => ({file}));
        return {...row, containedOutgoingRequests, containedGuestRequests: []};
    });
    return {name, panel: expectedPanel, samplesBeforeRequest: beforeRequest.length, repeatedMovieLuma};
});
console.log(JSON.stringify({scope: 'Stationary pre-request comparison only', windowMs: 1000, trials}, null, 2));
