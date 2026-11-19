import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const file = process.argv[2] ?? new URL('../autophone-scan-sigkill-20261119.json', import.meta.url);
const { cases } = JSON.parse(readFileSync(file, 'utf8'));
assert.deepEqual(cases.map(c => c.case).sort(), ['cold-1', 'cold-2', 'warm-1', 'warm-2']);
for (const c of cases) {
  assert.equal(c.signal_exit_code, -9);
  assert.notEqual(c.old_process, c.new_process);
  assert.equal(c.old_callback.string_value, c.old_value);
  assert.equal(c.old_callback.session_id, c.old_scan.session_id);
  for (const status of [c.camera_after_sigkill, c.first_status]) {
    assert.equal(status.presentation_id, c.old_presentation.presentation_id);
    assert.equal(status.role, 'qr');
    assert.equal(status.streaming, true);
  }

  const neutral = c.neutral_before_open;
  const receipt = neutral.transport_receipt;
  assert.equal(neutral.ok, true);
  assert.equal(neutral.role, 'neutral');
  assert.equal(neutral.protocol_version, 3);
  assert.equal(receipt.semantics, 'presentation_frame_copied');
  assert.equal(receipt.presentation_id, neutral.presentation_id);
  assert.equal(receipt.generation, neutral.generation);
  assert.notEqual(receipt.presentation_id, c.old_presentation.presentation_id);
  assert.ok(receipt.vphoned_published_frame_index >= receipt.libvcam_observed_frame_index);
  assert.ok(receipt.libvcam_observed_frame_index > 0);
  assert.ok(receipt.vphoned_published_at_ns > 0 && receipt.libvcam_observed_at_ns > 0);
  assert.ok(c.receipt_return_host_ns < c.open_request_host_ns);

  assert.equal(c.old_scan.pid === c.new_scan.pid, c.case.startsWith('warm'));
  assert.notEqual(c.old_scan.session_id, c.new_scan.session_id);
  assert.equal(c.new_scan.session_id, c.observation_end.session_id);
  assert.equal(c.new_scan.pid, c.observation_end.pid);
  assert.ok(c.new_scan.running && c.observation_end.running);
  assert.ok(c.observation_end.monotonic_ns - c.new_scan.monotonic_ns >= 5e9);
  assert.deepEqual(c.callbacks_before_new_code, []);
  assert.notEqual(c.old_value, c.new_value);
  assert.deepEqual(c.new_callbacks.map(e => [e.session_id, e.type, e.string_value]),
    [[c.new_scan.session_id, 'org.iso.QRCode', c.new_value]]);
  assert.ok(c.new_callbacks[0].monotonic_ns > c.observation_end.monotonic_ns);
}
console.log('Verified four SIGKILL recoveries, neutral receipts before scanner entry, and fresh QR callbacks.');
