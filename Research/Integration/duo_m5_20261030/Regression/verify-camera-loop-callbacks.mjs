import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const path = process.argv[2] ?? new URL('../autophone-camera-loop-20261119.json', import.meta.url);
const { runs } = JSON.parse(readFileSync(path, 'utf8'));
assert.ok(runs.length > 0);
for (const run of runs) {
  const { responses: r, journals: j, events, inputs, clip } = run;
  assert.equal(j.initial.count, 0);
  assert.equal(new Set(Object.values(inputs)).size, 5);
  assert.equal(clip.nb_frames, '60');
  assert.equal(Number(clip.duration), 2);
  assert.equal(run.foreground_after.verified, true);
  assert.equal(run.foreground_after.bundle_id, 'com.vphone.tests.duo-camera-qr');
  assert.equal(run.foreground_after.pid, run.pid);

  for (const key of ['video', 'video_first', 'video_later', 'C', 'D', 'neutral', 'neutral_status', 'E']) {
    const response = r[key];
    const receipt = response.transport_receipt;
    assert.equal(response.protocol_version, 3, key);
    assert.equal(response.streaming, true, key);
    assert.equal(receipt.semantics, 'presentation_frame_copied', key);
    assert.equal(receipt.generation, response.generation, key);
    assert.equal(receipt.presentation_id, response.presentation_id, key);
    assert.ok(receipt.presentation_id && receipt.generation, key);
    assert.ok(receipt.vphoned_published_at_ns > 0 && receipt.libvcam_observed_at_ns > 0, key);
    assert.ok(receipt.vphoned_published_frame_index >= receipt.libvcam_observed_frame_index &&
              receipt.libvcam_observed_frame_index > 0, key);
  }
  for (const key of ['video_first', 'video_later']) {
    assert.equal(r[key].source, 'videoFile');
    assert.equal(r[key].presentation_id, r.video.presentation_id);
    assert.equal(r[key].generation, r.video.generation);
  }
  assert.ok(r.video_later.transport_receipt.libvcam_observed_frame_index >
            r.video_first.transport_receipt.libvcam_observed_frame_index);
  const presentations = ['video', 'C', 'D', 'neutral', 'E'].map(key => r[key].presentation_id);
  assert.equal(new Set(presentations).size, presentations.length);
  for (const key of ['neutral', 'neutral_status']) {
    assert.equal(r[key].role, 'neutral');
    assert.equal(r[key].presentation_id, r.neutral.presentation_id);
    assert.equal(r[key].generation, r.neutral.generation);
  }

  const values = events.map(event => event.string_value);
  assert.deepEqual(values.slice(0, 5), [...'ABABA'].map(key => inputs[key]));
  assert.ok(j.loop_repeated.count >= 5);
  assert.ok(j.loop_repeated.time_ns < r.C.transport_receipt.libvcam_observed_at_ns);
  assert.ok(events.every((e, i) => e.type === 'org.iso.QRCode' &&
    (!i || e.monotonic_ns >= events[i - 1].monotonic_ns)));
  for (const sample of Object.values(j)) {
    assert.equal(sample.count, events.filter(e => e.monotonic_ns <= sample.time_ns).length);
  }
  for (const [key, nextKey] of [['C', 'D'], ['D', 'neutral']]) {
    const start = r[key].transport_receipt.libvcam_observed_at_ns;
    // A new QR may reach this app before the camera copy receipt for that QR.
    // Only earlier QR values remaining after the switch count as stale.
    const stale = key === 'C' ? [inputs.A, inputs.B] : [inputs.A, inputs.B, inputs.C];
    assert.ok(!events.some(e => e.monotonic_ns >= start && stale.includes(e.string_value)), key);
    const end = r[nextKey].transport_receipt.libvcam_observed_at_ns;
    assert.ok(values.slice(0, j[key + '_seen'].count).includes(inputs[key]));
    assert.ok(j[key + '_seen'].time_ns < end);
  }

  const neutralAt = r.neutral.transport_receipt.libvcam_observed_at_ns;
  const afterStop = j.after_neutral_stop_end;
  assert.ok(!events.some(e => e.monotonic_ns >= neutralAt && e.monotonic_ns <= afterStop.time_ns));
  for (const [key, minimumSeconds] of [['switched', 4], ['D_active', 4],
      ['neutral_active', 5], ['after_neutral_stop', 5], ['after_direct_stop', 5]]) {
    const start = j[key + '_start'], end = j[key + '_end'];
    assert.ok(end.time_ns - start.time_ns >= minimumSeconds * 1e9, key);
    assert.equal(end.count, start.count, key);
  }
  assert.equal(values[j.E_seen.count - 1], inputs.E);
  assert.ok(events[j.E_seen.count - 1].monotonic_ns > afterStop.time_ns);
  assert.equal(j.before_direct_stop.count, j.after_direct_stop_end.count);
  assert.equal(j.after_direct_stop_end.count, events.length);
  for (const key of ['neutral_stopped', 'direct_stop', 'final']) {
    assert.equal(r[key].source, 'off', key);
    assert.equal(r[key].streaming, false, key);
  }
  assert.equal(r.direct_stop.guest_frame_cleared, false);
  assert.equal(r.direct_stop.role, 'qr');
  assert.equal(r.final.role, 'neutral');
}
console.log(`Verified ${runs.length} camera loop and QR callback runs`);
