// Run from the formal worktree, with a booted disposable Duo in <lab>/machine.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';

const [labArg, bridge] = process.argv.slice(2);
const lab = fs.realpathSync(labArg);
assert(lab.startsWith(fs.realpathSync('.build') + '/') && net.isIPv4(bridge) && bridge.startsWith('192.168.'));
process.umask(0o077);
const out = fs.mkdtempSync(path.join(lab, 'live-renderer-'));
process.chdir(path.join(lab, 'machine'));
const save = (name, value) => fs.writeFileSync(path.join(out, name + '.json'), JSON.stringify(value, null, 2));

function request(message) {
  return new Promise((resolve, reject) => {
    const socket = net.createConnection('./vphone.sock', () => socket.write(JSON.stringify({...message, screen: false}) + '\n'));
    let data = '';
    socket.setTimeout(60000, () => socket.destroy(new Error('socket timeout')));
    socket.setEncoding('utf8').on('error', reject).on('data', chunk => { data += chunk; });
    socket.on('end', () => {
      try {
        const reply = JSON.parse(data);
        if (!reply.ok) throw new Error(reply.error);
        resolve(reply.result);
      } catch (error) { reject(error); }
    });
  });
}
const rpc = (method, params = {}) => request({t: 'rpc', method, params});
async function renderers() {
  const rows = [];
  let cursor;
  do {
    const page = await rpc('processes.list', {limit: 100, ...(cursor ? {cursor} : {})});
    for (const p of page.processes) {
      if (/webcontent/i.test(path.basename(p.executable || ''))) {
        rows.push({pid: p.pid, name: p.name, start: p.start_time, cpu: p.cpu_seconds});
      }
    }
    cursor = page.next_cursor;
  } while (cursor);
  return rows;
}

const route = '/' + randomUUID();
let phase = 'idle', ready = false, tick = 0;
const server = http.createServer((req, res) => {
  res.setHeader('Cache-Control', 'no-store');
  if (req.url === route) {
    res.setHeader('Content-Type', 'text/html');
    res.end(`<!doctype html><meta name="viewport" content="width=device-width"><title>Duo CPU test</title>
<output>Waiting</output><script>
(async () => {
  const stop = performance.now() + 45000;
  let n = 1;
  while (performance.now() < stop) {
    const phase = await (await fetch(location.pathname + '/phase')).text();
    if (phase === 'stop') break;
    if (phase === 'active') {
      const end = performance.now() + 220;
      while (performance.now() < end) for (let i = 0; i < 8192; i++) n = (Math.imul(n, 1664525) + 1013904223) | 0;
      document.querySelector('output').value = String(n);
      await fetch(location.pathname + '/tick', {method:'POST'});
    } else await new Promise(resolve => setTimeout(resolve, 120));
  }
})().catch(() => {});
</script>`);
  } else if (req.url === route + '/phase') { ready = true; res.end(phase); }
  else if (req.url === route + '/tick' && req.method === 'POST') { tick++; res.end(); }
  else res.writeHead(404).end();
});

try {
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, bridge, resolve); });
  assert.equal((await rpc('device.info')).lock.passcode_enabled, false);
  await rpc('screen.unlock');
  const original = await renderers();
  save('before', original);
  await rpc('apps.launch', {bundle_id:'com.apple.mobilesafari'});
  await rpc('apps.open_url', {url:'http://' + bridge + ':' + server.address().port + route, bundle_id:'com.apple.mobilesafari'});
  for (let i = 0; !ready && i < 60; i++) await sleep(250);
  assert(ready, 'test page did not start');
  const idle = await renderers();
  await sleep(1400);
  const start = await renderers();
  phase = 'active';
  await sleep(2600);
  const active = await renderers();
  save('timing', {idle, start, active, tick});
  const same = (a, b) => a.pid === b.pid && a.start === b.start;
  const candidates = active.filter(row => {
    const a = idle.find(p => same(p, row)), b = start.find(p => same(p, row));
    return !original.some(p => same(p, row)) && a && b && b.cpu - a.cpu < 0.4 && row.cpu - b.cpu > 1.4;
  });
  assert(tick >= 5 && candidates.length === 1, 'expected a single new renderer responding to the test workload');
  const {pid, name} = candidates[0];
  const result = await request({t:'process.dump', pid, name, path:path.join(out, 'core')});
  save('dump', result);
  assert.equal(result.pid, pid);
  assert.equal(result.name, name);
  assert(!result.resume_error && result.live_threads > 0, 'no live thread in dump');
  console.log(path.basename(out), JSON.stringify({pid, threads:result.threads, live_threads:result.live_threads}));
} finally {
  phase = 'stop';
  await sleep(400);
  server.closeAllConnections();
  await new Promise(resolve => server.close(resolve));
}
