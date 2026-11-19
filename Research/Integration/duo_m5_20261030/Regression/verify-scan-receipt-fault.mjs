import { readFileSync } from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';

const root = process.argv[2];
if (!root) throw Error('Pass the directory containing the original and verified Duo runs');
const read = (...parts) => JSON.parse(readFileSync(path.join(root, ...parts), 'utf8'));
function inspect(name, fixed) {
  const dir = fixed ? path.join('verified', name) : name;
  const [appMode, fault] = name.split('-');
  const kill = read(dir, 'kill.json');
  const victim = read(dir, 'victim/trace.json');
  const denied = read(dir, 'fault/trace.json');
  const retry = read(dir, 'recover/trace.json');
  const state = read(dir, 'post-fault.json');
  const old = kill.after_kill;
  assert.equal(kill.exit_code, -9);
  assert.equal(victim.host_pid, kill.pid);
  assert.equal(new Set([victim.host_pid, denied.host_pid, retry.host_pid]).size, 3);
  assert.equal(old.role, 'qr');
  assert.equal(old.streaming, true);
  const first = victim.events.at(-1);
  assert.equal(first.kind, 'decoded');
  assert.ok(first.callbacks.some(e => e.string_value === kill.old && e.session_id === first.guest.session_id));
  assert.equal(victim.events.find(e => e.role === 'qr').reply.presentation_id, old.presentation_id);

  const injected = JSON.parse(readFileSync(path.join(root, dir, 'fault/relay.jsonl'), 'utf8').split('\n')[0]);
  assert.equal(injected.operation, 'camera_present');
  const actual = injected.actual;
  assert.equal(actual.protocol_version, 3);
  assert.equal(actual.role, 'neutral');
  assert.equal(actual.transport_receipt.presentation_id, actual.presentation_id);
  assert.notEqual(actual.presentation_id, old.presentation_id);
  const delivered = injected.delivered;
  if (fault === 'timeout') {
    assert.equal(delivered, null);
    assert.ok(denied.events.some(e => e.op === 'camera_present' && e.error === 'TimeoutError'));
  } else {
    assert.equal(delivered.transport_receipt.presentation_id, old.presentation_id);
    if (fault === 'stale') {
      assert.deepEqual(delivered.transport_receipt, old.transport_receipt);
      assert.equal(delivered.presentation_id, actual.presentation_id);
    } else {
      assert.equal(fault, 'reused');
      assert.equal(delivered.presentation_id, old.presentation_id);
      assert.equal(delivered.transport_receipt.generation, actual.generation);
    }
  }
  const openedDespiteFault = denied.events.some(e => e.kind === 'open_requested');
  assert.equal(openedDespiteFault, !fixed && fault === 'reused');
  if (fixed) {
    assert.equal(denied.events.at(-1).kind, 'blocked');
    assert.ok(!denied.events.some(e => e.role === 'qr' || e.policy === 'keep_last'));
  }

  assert.equal(state.streaming, true);
  assert.equal(state.role, 'neutral');
  const neutral = retry.events.find(e => e.role === 'neutral');
  const t = neutral.reply.transport_receipt;
  const open = retry.events.find(e => e.kind === 'open_requested');
  assert.ok(neutral.reply.ok && neutral.reply.streaming && neutral.reply.role === 'neutral');
  assert.equal(neutral.reply.protocol_version, 3);
  assert.equal(t.semantics, 'presentation_frame_copied');
  assert.equal(t.presentation_id, neutral.reply.presentation_id);
  assert.equal(t.generation, neutral.reply.generation);
  assert.notEqual(t.presentation_id, old.presentation_id);
  assert.notEqual(t.presentation_id, state.presentation_id);
  assert.ok(t.vphoned_published_frame_index >= t.libvcam_observed_frame_index && t.libvcam_observed_frame_index > 0);
  assert.ok(t.vphoned_published_at_ns > 0 && t.libvcam_observed_at_ns > 0 && neutral.host_ns < open.host_ns);
  const start = retry.events.find(e => e.kind === 'opened').guest;
  const end = retry.events.find(e => e.kind === 'before_new_qr');
  const decoded = retry.events.find(e => e.kind === 'decoded');
  assert.equal(first.guest.pid === start.pid, appMode === 'warm');
  assert.notEqual(start.session_id, first.guest.session_id);
  assert.equal(start.session_id, end.guest.session_id);
  const durationNs = end.guest.monotonic_ns - start.monotonic_ns;
  assert.ok(start.running && end.guest.running && durationNs >= 5e9);
  assert.deepEqual(end.callbacks, []);
  assert.notEqual(retry.expected, kill.old);
  assert.deepEqual(decoded.callbacks.map(e => [e.type, e.session_id, e.string_value]),
    [['org.iso.QRCode', start.session_id, retry.expected]]);
  assert.equal(retry.events.at(-1).kind, 'finished');
  return {name, sigkill_exit_code: kill.exit_code, old_id: old.presentation_id,
    actual_neutral_id: actual.presentation_id, delivered_id: delivered?.presentation_id ?? null,
    delivered_copy_id: delivered?.transport_receipt.presentation_id ?? null, opened_despite_fault: openedDespiteFault,
    blocker: denied.events.at(-1).detail, retry_receipt: t, receipt_host_ns: neutral.host_ns,
    open_requested_host_ns: open.host_ns, observation_ns: durationNs, old_value: kill.old,
    before_new_qr: end.callbacks, new_value: retry.expected, new_callbacks: decoded.callbacks};
}
const original = ['warm-timeout','cold-stale','warm-reused'].map(name => inspect(name, false));
const verified = ['warm-timeout','cold-timeout','warm-stale','cold-stale','warm-reused','cold-reused']
  .map(name => inspect(name, true));
console.log(JSON.stringify({original, verified}, null, 2));
