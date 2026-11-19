import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const path = process.argv[2] ?? new URL('../autophone-camera-session-20261119.json', import.meta.url);
const { cases } = JSON.parse(readFileSync(path, 'utf8'));
const groups = new Map();
const payloads = new Set();

function checkCopy(response, role) {
  assert.equal(response.role, role);
  assert.equal(response.protocol_version, 3);
  const receipt = response.transport_receipt;
  assert.equal(receipt.semantics, 'presentation_frame_copied');
  assert.ok(response.generation && response.presentation_id);
  assert.equal(receipt.generation, response.generation);
  assert.equal(receipt.presentation_id, response.presentation_id);
  assert.ok(receipt.vphoned_published_frame_index >= receipt.libvcam_observed_frame_index);
  assert.ok(receipt.libvcam_observed_frame_index > 0 && receipt.libvcam_observed_at_ns > 0);
}
function checkQR(event, value, session) {
  assert.equal(event.type, 'org.iso.QRCode');
  assert.equal(event.string_value, value);
  assert.equal(event.session_id, session);
}

for (const test of cases) {
  const { policy, action, original, observer_start: start, observer_end: end } = test;
  assert.ok(['direct', 'neutral'].includes(policy) && ['rebuild', 'relaunch'].includes(action));
  const key = policy + '/' + action;
  groups.set(key, (groups.get(key) ?? 0) + 1);
  for (const value of [test.expected, test.control_value]) {
    assert.ok(value && !payloads.has(value));
    payloads.add(value);
  }

  checkCopy(test.qr_receipt, 'qr');
  checkQR(test.original_callback, test.expected, original.session_id);
  assert.ok(test.original_callback.monotonic_ns <= original.monotonic_ns);
  if (policy === 'neutral') {
    checkCopy(test.neutral_receipt, 'neutral');
    assert.notEqual(test.neutral_receipt.presentation_id, test.qr_receipt.presentation_id);
    assert.ok(test.neutral_receipt.transport_receipt.libvcam_observed_at_ns > original.monotonic_ns);
  }
  for (const state of [test.stop, test.status_after]) {
    assert.equal(state.source, 'off');
    assert.equal(state.streaming, false);
    assert.equal(state.role, policy === 'direct' ? 'qr' : 'neutral');
  }
  assert.equal(test.stop.guest_frame_cleared, false);
  assert.ok(original.running && start.running && end.running);
  assert.equal(original.pid === start.pid, action === 'rebuild');
  assert.notEqual(original.session_id, start.session_id);
  assert.equal(end.session_id, start.session_id);
  assert.equal(end.pid, start.pid);
  assert.ok(end.monotonic_ns - start.monotonic_ns >= 5e9);
  assert.equal(test.callbacks.length, policy === 'direct' ? 1 : 0);
  for (const callback of test.callbacks) {
    checkQR(callback, test.expected, start.session_id);
    assert.ok(callback.monotonic_ns > original.monotonic_ns && callback.monotonic_ns <= end.monotonic_ns);
  }

  checkCopy(test.control_receipt, 'qr');
  checkQR(test.control_callback, test.control_value, end.session_id);
  assert.ok(test.control_callback.monotonic_ns > end.monotonic_ns);
}
assert.equal(groups.size, 4);
for (const count of groups.values()) assert.equal(count, 2);
console.log('Verified 8 stopped-camera observations and 8 live QR controls');
