import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const root = process.argv[2];
if (!root) throw new Error('Pass the directory containing the four guest fault runs');
const read = (...parts) => JSON.parse(readFileSync(join(root, ...parts), 'utf8'));
function inspect(name) {
  const kill = read(name, 'kill.json');
  const fault = read(name, 'guest-fault.json');
  const victim = read(name, 'victim', 'trace.json');
  const denied = read(name, 'fault', 'trace.json');
  const retry = read(name, 'recover', 'trace.json');
  const initial = victim.events.at(-1);
  assert.equal(initial.kind, 'decoded');
  assert.ok(initial.callbacks.some(e => e.string_value === kill.old && e.session_id === initial.guest.session_id));
  assert.equal(kill.exit_code, -9);
  assert.equal(kill.pid, victim.host_pid);
  assert.equal(new Set([kill.pid, denied.host_pid, retry.host_pid]).size, 3);
  assert.ok(kill.after_kill.streaming && kill.after_kill.role === 'qr');
  assert.equal(fault.before.id, kill.after_kill.presentation_id);
  assert.equal(fault.before.generation, kill.after_kill.generation);
  assert.deepEqual(fault.process, fault.process_after);
  assert.equal(fault.process.executable, '/usr/libexec/cameracaptured');
  assert.deepEqual(fault.signals.map(s => [s.pid, s.signal]), [[fault.process.pid, 'STOP'], [fault.process.pid, 'CONT']]);

  const present = denied.events.find(e => e.op === 'camera_present').reply;
  const headers = denied.events.find(e => e.kind === 'guest_headers');
  assert.equal(present.ok, false);
  assert.equal(present.role, 'neutral');
  assert.equal(present.protocol_version, 3);
  assert.equal(present.error, 'two-level camera copy receipt unavailable');
  assert.equal(headers.published.id, present.presentation_id);
  assert.equal(headers.published.generation, present.generation);
  assert.notEqual(present.presentation_id, fault.before.id);
  assert.ok(headers.published.index > fault.before.index);
  assert.deepEqual(headers.visible, fault.before);
  assert.deepEqual(fault.after, fault.before);
  if (name.endsWith('paused')) {
    assert.deepEqual(headers.live, fault.before);
    assert.deepEqual(fault.live, fault.before);
  } else {
    assert.equal(headers.live.id, headers.published.id);
    assert.equal(headers.live.generation, headers.published.generation);
    assert.ok(headers.live.count > fault.before.count);
    assert.equal(fault.live.id, fault.published.id);
  }
  assert.equal(denied.events.at(-1).blocker, 'virtual_camera_unavailable');
  assert.ok(!denied.events.some(e => e.kind === 'open_requested' || e.role === 'qr' || e.policy === 'keep_last'));
  assert.equal(fault.restored.id, fault.status.presentation_id);
  assert.ok(fault.restored.count > fault.before.count);

  const neutral = retry.events.find(e => e.role === 'neutral');
  const r = neutral.reply;
  const t = r.transport_receipt;
  assert.ok(r.ok && r.streaming && r.role === 'neutral' && r.protocol_version === 3);
  assert.equal(t.semantics, 'presentation_frame_copied');
  assert.equal(t.presentation_id, r.presentation_id);
  assert.equal(t.generation, r.generation);
  assert.ok(![fault.before.id, present.presentation_id, fault.restored.id].includes(t.presentation_id));
  assert.ok(t.libvcam_observed_frame_index > fault.restored.index && t.vphoned_published_frame_index >= t.libvcam_observed_frame_index);
  const open = retry.events.find(e => e.kind === 'open_requested');
  assert.ok(neutral.host_ns < open.host_ns);
  const start = retry.events.find(e => e.kind === 'opened').guest;
  const end = retry.events.find(e => e.kind === 'before_new_qr');
  assert.equal(start.pid === initial.guest.pid, name.startsWith('warm'));
  assert.notEqual(start.session_id, initial.guest.session_id);
  assert.equal(end.guest.session_id, start.session_id);
  const observationMs = (end.guest.monotonic_ns - start.monotonic_ns) / 1e6;
  assert.ok(start.running && end.guest.running && observationMs >= 5000);
  assert.deepEqual(end.callbacks, []);
  const decoded = retry.events.find(e => e.kind === 'decoded');
  assert.notEqual(retry.expected, kill.old);
  assert.deepEqual(decoded.callbacks.map(e => [e.type, e.session_id, e.string_value]), [['org.iso.QRCode', start.session_id, retry.expected]]);
  assert.equal(retry.events.at(-1).kind, 'finished');
  const stop = retry.events.find(e => e.policy === 'keep_last').reply;
  assert.ok(stop.ok && !stop.streaming && stop.role === 'neutral' && stop.source === 'off');
  return {name, exit_code: kill.exit_code, camera_pid: fault.process.pid, old_id: fault.before.id,
    neutral_id: present.presentation_id, published_index: headers.published.index,
    visible_receipt: headers.visible, actual_copy: headers.live, restored_copy: fault.restored,
    host_error: present.error, blocker: denied.events.at(-1).blocker, opened_during_fault: false,
    retry_receipt: t, receipt_host_ns: neutral.host_ns, open_requested_host_ns: open.host_ns,
    victim_app_pid: initial.guest.pid, retry_app_pid: start.pid, observation_ms: observationMs,
    callbacks_before_new_qr: end.callbacks, callbacks_after_new_qr: decoded.callbacks};
}
console.log(JSON.stringify(['warm-paused','cold-paused','warm-stale','cold-stale'].map(inspect), null, 2));
