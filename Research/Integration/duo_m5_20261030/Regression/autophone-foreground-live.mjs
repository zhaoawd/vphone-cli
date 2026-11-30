// Run on the disposable Duo with food_ordering_v2 installed and its screen locked.
import assert from 'node:assert/strict';
import {execFile} from 'node:child_process';
import {randomUUID} from 'node:crypto';
import {createServer} from 'node:http';
import {networkInterfaces} from 'node:os';
import {fileURLToPath} from 'node:url';
import {promisify} from 'node:util';
import {setTimeout as sleep} from 'node:timers/promises';

const [socket, udid, bridge] = process.argv.slice(2);
assert(socket && udid && bridge, 'Usage: node autophone-foreground-live.mjs <socket> <expected-UDID> <VM-bridge-IPv4>');
assert(Object.entries(networkInterfaces()).some(([name, rows]) => name.startsWith('bridge') &&
    rows.some(row => row.family === 'IPv4' && row.address === bridge)), 'Expected a VM bridge address');
const helper = fileURLToPath(new URL('./host-request.zsh', import.meta.url));
const run = promisify(execFile);
async function rpc(method, params = {}) {
    const payload = JSON.stringify({t: 'rpc', method, params, screen: false});
    const {stdout} = await run('zsh', ['-c', 'source "$1"; vphone_host_request "$2" "$3"', 'probe', helper, socket, payload],
        {maxBuffer: 8 * 1024 * 1024, timeout: 45000});
    return JSON.parse(stdout).result;
}
const info = await rpc('device.info');
assert.equal(info.udid, udid);
assert.equal(info.lock.passcode_enabled, false);
assert.equal(info.lock.locked, true);
assert.equal(info.lock.screen_off, true);
const app = 'com.autophone.foodorderingdemo.v2';
const marker = 'Duo acceptance ' + randomUUID();
const target = '/duo/' + randomUUID() + '?phase=web&label=Duo%20IPA';
let fetched = false;
const server = createServer((req, res) => {
    if (req.method !== 'GET' || req.url !== target) { res.writeHead(404).end(); return; }
    fetched = true;
    res.writeHead(200, {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'});
    res.end('<title>' + marker + '</title><p>' + marker + '</p>');
});
async function shell(cmd) {
    const r = await rpc('shell.exec', {cmd, timeout_ms: 15000});
    assert.equal(r.timed_out, false);
    return r;
}
async function foreground(bundle) {
    for (let i = 0; i < 20; i++) {
        const row = await rpc('apps.foreground');
        if (row.verified === true && row.bundle_id === bundle && row.pid > 0) return row.pid;
        await sleep(250);
    }
    assert.fail('Foreground unconfirmed: ' + bundle);
}
async function openApp() {
    const r = await shell('uiopen --bundleid ' + app);
    assert.equal(r.exit_code, 0, r.stderr);
    return foreground(app);
}
await new Promise((resolve, reject) => server.once('error', reject).listen(0, bridge, resolve));
try {
    await rpc('screen.unlock', {timeout_ms: 8000});
    const initialPid = await openApp();
    const url = 'http://' + bridge + ':' + server.address().port + target;
    const web = await shell("uiopen --url '" + url + "'");
    assert.equal(web.exit_code, 0, web.stderr);
    await foreground('com.apple.mobilesafari');
    let visible = false;
    for (let i = 0; i < 12 && !visible; i++) {
        const tree = await rpc('accessibility.tree', {max_elements: 160, timeout_ms: 4000});
        visible = JSON.stringify(tree.elements ?? []).includes(marker);
        if (!visible) await sleep(250);
    }
    assert(fetched && visible, 'Expected the exact HTTP request and its unique page marker');
    const restoredPid = await openApp();
    assert.equal(restoredPid, initialPid, 'App relaunched during foreground recovery');
    for (const scheme of ['baidumap://map/direction', 'iosamap://webview/amaponline', 'amapuri://webview/amaponline']) {
        const handlers = await rpc('apps.handlers', {url: scheme});
        if (handlers.count === 0) {
            const rejected = await shell('uiopen --url ' + scheme);
            assert.notEqual(rejected.exit_code, 0);
            assert.equal(await foreground(app), restoredPid);
        }
        console.log(JSON.stringify({scheme, handlers: handlers.count}));
    }
    console.log(JSON.stringify({app, pid: restoredPid, fetched, visible}));
} finally {
    server.close();
    await rpc('input.button', {name: 'home'});
    await sleep(700);
    if (!(await rpc('device.info')).lock.locked) await rpc('input.button', {name: 'power'});
    for (let i = 0; i < 20; i++) {
        const {lock} = await rpc('device.info');
        if (lock.locked && lock.screen_off) break;
        await sleep(300);
    }
    assert.deepEqual((await rpc('device.info')).lock, info.lock);
}
