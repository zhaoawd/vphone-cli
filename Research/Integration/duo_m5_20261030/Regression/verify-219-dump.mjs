// Validate a Duo acceptance dump against its info.json; print aggregate counts only.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { closeSync, fstatSync, openSync, readFileSync, readSync } from 'node:fs';
import { join } from 'node:path';

const [folder, option] = process.argv.slice(2);
assert(!option || option === '--require-live');
const info = JSON.parse(readFileSync(join(folder, 'info.json'), 'utf8'));
const fd = openSync(join(folder, info.file), 'r');
const fileSize = fstatSync(fd).size;

function read(offset, length) {
  assert(offset >= 0 && length > 0 && length <= 64 * 1024 * 1024 && offset + length <= fileSize);
  const bytes = Buffer.alloc(length);
  assert.equal(readSync(fd, bytes, 0, length, offset), length);
  return bytes;
}

function physical() {
  const header = read(0, 64);
  assert(header.subarray(0, 7).equals(Buffer.from([0x7f, 69, 76, 70, 2, 1, 1])));
  assert.equal(header.readUInt16LE(16), 4); // ET_CORE
  assert.equal(header.readUInt16LE(18), 183); // EM_AARCH64
  assert.equal(header.readUInt16LE(54), 56);
  const start = Number(header.readBigUInt64LE(32));
  const segments = [];
  let layout;
  for (let i = 0; i < header.readUInt16LE(56); i++) {
    const ph = read(start + i * 56, 56);
    const type = ph.readUInt32LE();
    const offset = Number(ph.readBigUInt64LE(8));
    const size = Number(ph.readBigUInt64LE(32));
    assert(size > 0 && offset + size <= fileSize);
    if (type === 1) {
      assert.equal(size, Number(ph.readBigUInt64LE(40)));
      segments.push({ address: ph.readBigUInt64LE(24), size });
    } else if (type === 4) {
      const note = read(offset, size);
      const namesz = note.readUInt32LE();
      const descsz = note.readUInt32LE(4);
      const desc = 12 + Math.ceil(namesz / 4) * 4;
      assert.equal(note.readUInt32LE(8), 0x5650);
      assert.equal(note.toString('ascii', 12, 12 + namesz - 1), 'VPHONE');
      assert(desc + descsz <= size);
      layout = JSON.parse(note.toString('utf8', desc, desc + descsz));
    }
  }
  assert.equal(layout.format, info.format);
  assert.equal(layout.machine, info.machine);
  assert.equal(layout.dram_base.verified, true);
  assert.equal(info.dram_base_verified, true);
  const expected = [layout.carve_out, layout.dram];
  assert.equal(segments.length, expected.length);
  for (const region of expected) {
    assert(segments.some(s => s.address === BigInt(region.guest_address) && s.size === region.size));
  }
  assert.equal(segments.reduce((sum, s) => sum + s.size, 0), info.bytes);
  return { file: info.file, load_segments: segments.length, bytes: info.bytes, dram_bytes: layout.dram.size };
}

function verifyLiveThreads() {
  const live = info.threads.filter(t => t.live);
  assert(live.length > 0, 'expected a live thread');
  const lldb = (...commands) => execFileSync('xcrun', [
    'lldb', '--no-lldbinit', '--batch', '-c', join(folder, info.file),
    ...commands.flatMap(command => ['-o', command]),
  ], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']});
  const list = [...lldb('thread list').matchAll(/thread #(\d+): tid = (0x[0-9a-f]+|\d+)/gi)];
  assert.equal(list.length, info.threads.length);
  for (const t of live) {
    assert(['pc', 'lr', 'sp', 'far', 'esr'].every(key => typeof t.saved?.[key] === 'string'));
    assert(BigInt(t.far) === 0n && BigInt(t.esr) === 0n, 'live exception registers');
    const row = list.find(match => BigInt(match[2]) === BigInt(t.thread_id));
    assert(row, 'live TID absent in LLDB');
    const registers = lldb('thread select ' + row[1], 'register read pc sp lr');
    for (const name of ['pc', 'sp', 'lr']) {
      const value = registers.match(new RegExp('\\b' + name + ' = (0x[0-9a-f]+)', 'i'));
      assert(value && BigInt(value[1]) === BigInt(t[name]), 'LLDB ' + name + ' mismatch');
    }
  }
  assert(live.some(t => BigInt(t.pc) !== BigInt(t.saved.pc)), 'workload PC matches last saved PC');
}

function processCore() {
  const header = read(0, 32);
  assert.equal(header.readUInt32LE(), 0xfeedfacf);
  assert.equal(header.readUInt32LE(4), 0x0100000c); // CPU_TYPE_ARM64
  assert.equal(header.readUInt32LE(12), 4); // MH_CORE
  const commands = read(32, header.readUInt32LE(20));
  let pos = 0, segments = 0, bytes = 0, threads = 0, vectorStates = 0;
  let threadIDs;
  for (let i = 0; i < header.readUInt32LE(16); i++) {
    const type = commands.readUInt32LE(pos);
    const size = commands.readUInt32LE(pos + 4);
    assert(size >= 8 && pos + size <= commands.length);
    const cmd = commands.subarray(pos, pos + size);
    if (type === 0x19) { // LC_SEGMENT_64
      const offset = Number(cmd.readBigUInt64LE(40));
      const length = Number(cmd.readBigUInt64LE(48));
      assert(length > 0 && offset >= 32 + commands.length && offset + length <= fileSize);
      assert.equal(length, Number(cmd.readBigUInt64LE(32)));
      bytes += length;
      segments++;
    } else if (type === 4) { // LC_THREAD
      const meta = info.threads[threads++];
      const seen = new Set();
      let cursor = 8;
      while (cursor < size) {
        const flavor = cmd.readUInt32LE(cursor);
        const count = cmd.readUInt32LE(cursor + 4);
        cursor += 8;
        assert(!seen.has(flavor) && count > 0 && cursor + 4 * count <= size);
        seen.add(flavor);
        if (flavor === 6) { // ARM_THREAD_STATE64
          assert.equal(count, 68);
          for (const [reg, index] of [['lr', 30], ['sp', 31], ['pc', 32]]) {
            assert(cmd.readBigUInt64LE(cursor + index * 8) === BigInt(meta[reg]), reg);
          }
        } else if (flavor === 7) { // ARM_EXCEPTION_STATE64
          assert.equal(count, 4);
          assert(cmd.readBigUInt64LE(cursor) === BigInt(meta.far), 'far');
          assert(BigInt(cmd.readUInt32LE(cursor + 8)) === BigInt(meta.esr), 'esr');
        } else if (flavor === 17) { // ARM_NEON_STATE64
          assert.equal(count, 132);
          vectorStates++;
        }
        cursor += count * 4;
      }
      assert(seen.has(6) && seen.has(7));
    } else if (type === 0x31 && cmd.toString('ascii', 8, 24) === 'process metadata') {
      const note = read(Number(cmd.readBigUInt64LE(24)), Number(cmd.readBigUInt64LE(32)));
      threadIDs = JSON.parse(note.toString('utf8')).threads.map(t => t.thread_id);
    }
    pos += size;
  }
  assert.equal(pos, commands.length);
  assert(threads > 0 && segments > 0);
  assert.equal(threads, info.threads.length);
  assert.equal(vectorStates, threads, 'expected a vector register record for each thread in this fixture');
  assert.deepEqual(threadIDs, info.threads.map(t => t.thread_id));
  assert.equal(new Set(threadIDs).size, threads);
  assert.equal(segments, info.segments);
  assert.equal(bytes, info.bytes);
  assert.equal(info.unreadable_bytes, 0);
  assert(!info.threads_error && !info.live_registers_error && !info.skipped_threads);
  assert.equal(info.live_threads, info.threads.filter(t => t.live).length);
  if (option === '--require-live') verifyLiveThreads();
  return { file: info.file, segments, bytes, threads, vector_states: vectorStates, live_threads: info.live_threads };
}

try {
  assert(['vphone-physical-memory/1', 'vphone-process-memory/1'].includes(info.format));
  if (option === '--require-live') assert.equal(info.format, 'vphone-process-memory/1');
  console.log(JSON.stringify(info.format === 'vphone-physical-memory/1' ? physical() : processCore()));
} finally {
  closeSync(fd);
}
