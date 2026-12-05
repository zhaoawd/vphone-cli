// Run under the isolated device lock, with the test app open on its home page.
import assert from 'node:assert/strict';
import net from 'node:net';
import {setTimeout as sleep} from 'node:timers/promises';

const [socket, udid] = process.argv.slice(2);
assert(socket && udid, 'Expected socket path and isolated device UDID');
const bundle = 'com.autophone.foodorderingdemo.v2';

function request(method, params = {}) {
    return new Promise((resolve, reject) => {
        const chunks = [];
        const connection = net.createConnection(socket, () => {
            connection.write(JSON.stringify({t: 'rpc', method, params, screen: false}) + '\n');
        });
        connection.setTimeout(15000, () => connection.destroy(Error('RPC timeout: ' + method)));
        connection.on('data', chunk => chunks.push(chunk));
        connection.on('error', reject);
        connection.on('end', () => {
            try { resolve(JSON.parse(Buffer.concat(chunks))); } catch (error) { reject(error); }
        });
    });
}
async function rpc(method, params) {
    const reply = await request(method, params);
    assert.equal(reply.ok, true, JSON.stringify(reply));
    return reply.result;
}
assert.equal((await rpc('device.info')).udid, udid);
const initial = await rpc('apps.foreground');
assert(initial.verified && initial.bundle_id === bundle && initial.pid > 1);
const geometry = await rpc('display.metrics');
assert(geometry.available && geometry.point_scale > 0);

async function checkContext() {
    const foreground = await rpc('apps.foreground');
    assert(foreground.verified && foreground.bundle_id === bundle && foreground.pid === initial.pid);
    const screen = await rpc('device.screen');
    assert.equal(screen.locked, false);
    assert.equal(screen.screen_off, false);
    assert.deepEqual(await rpc('display.metrics'), geometry);
}
async function hit(identifier) {
    await checkContext();
    let node;
    for (let i = 0; i < 12; i++) {
        const tree = await rpc('accessibility.tree', {nested: false, visible_only: true, max_elements: 2000});
        assert.equal(tree.pid, initial.pid);
        assert.equal(tree.truncated, false);
        const matches = tree.elements.filter(el => el.identifier === identifier);
        assert(matches.length <= 1, identifier);
        if (matches.length) { node = matches[0]; break; }
        await sleep(150);
    }
    assert(node, identifier);
    const f = node.frame, scale = geometry.point_scale;
    const x = Math.round((f.x + f.width / 2) * scale) / scale;
    const y = Math.round((f.y + f.height / 2) * scale) / scale;
    const reply = await request('ui.element_at', {x, y});
    const r = reply.result;
    const verified = reply.ok === true && r?.source === 'ax' && r.pid === initial.pid &&
        r.element?.identifier === identifier && r.element.label === node.label && r.element.role === node.role &&
        ['x','y','width','height'].every(key => r.element.frame?.[key] === f[key]);
    await checkContext();
    return {identifier, frame: f, x, y, reply, verified};
}
async function tap(identifier) {
    const point = await hit(identifier);
    assert(point.verified, JSON.stringify(point));
    await rpc('input.tap', {x: point.x, y: point.y});
}
if (process.argv[4] === '--home-title') {
    const title = await hit('home.brand.wordmark');
    assert(title.verified && title.reply.result.element.label === 'Food AI');
    const recorded = await rpc('ui.element_at', {x: 70, y: 120});
    assert.equal(recorded.pid, initial.pid);
    await tap('home.brand.wordmark');
    assert((await hit('home.brand.wordmark')).verified);
    assert((await hit('home.recommendation.primary_action')).verified);
    console.log(JSON.stringify({pid: initial.pid, title, recorded: recorded.element?.identifier}));
} else {
    const cart = await hit('home.header.cart');
    await tap('home.header.location');
    let brand;
    try {
        brand = await hit('address.brand');
    } finally {
        await tap('address.back');
        assert((await hit('home.header.location')).verified);
    }
    console.log(JSON.stringify({pid: initial.pid, geometry, cart, brand}));
    assert(cart.verified && brand.verified, 'Both header centres must resolve to their application elements');
}
