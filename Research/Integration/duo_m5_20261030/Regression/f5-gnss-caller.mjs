// Replay one joint spindump. Follow the recorded kernel waits across both PIDs.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';

function processSection(report, name, pid) {
    const sections = report.split(/(?=^Process:\s+)/m);
    const matches = sections.filter(s => s.split('\n')[0].replace(/\s+/g,' ') === 'Process: ' + name + ' [' + pid + ']');
    assert.equal(matches.length, 1, 'Missing or ambiguous process ' + name);
    return matches[0];
}

function queue(section, name) {
    const blocks = section.split(/(?=^  Thread )/m);
    const matches = blocks.filter(s => s.split('\n')[0].includes('DispatchQueue "' + name + '"'));
    assert.equal(matches.length, 1, 'Missing or ambiguous queue ' + name);
    const block = matches[0];
    const id = /^  Thread (0x[\da-f]+)/.exec(block)[1];
    return {id, block};
}

export function followWaits(report, clientPid, serverPid) {
    const client = processSection(report, 'WirelessRadioManagerd', clientPid);
    const server = processSection(report, 'locationd', serverPid);
    const caller = queue(client, 'com.apple.WirelessRadioManager.CoreLocation');
    const internal = queue(server, 'CLInternalServiceSilo');
    const ari = queue(server, 'AriHost');
    function waitsFor(from, to) {
        const targets = [...from.block.matchAll(/blocked by turnstile waiting for locationd \[(\d+)\] thread (0x[\da-f]+)/g)];
        assert.ok(targets.some(m => Number(m[1]) === serverPid && m[2] === to.id),
            'Missing wait from ' + from.id + ' to ' + to.id);
    }
    waitsFor(caller, internal);
    waitsFor(internal, ari);
    return {client, caller, internal, ari};
}

function symbolize(section, thread, image, symbols) {
    const row = section.split('\n').map(l => l.trim().split(/\s+/)).find(cols => cols[1] === '-' && cols[3] === image);
    assert.ok(row, 'Image missing from report: ' + image);
    const binary = path.join(symbols, row[5]);
    const uuid = execFileSync('dwarfdump',['--uuid',binary],{encoding:'utf8'}).split(/\s+/)[1];
    assert.equal('<' + uuid.toUpperCase() + '>',row[4].toUpperCase());
    const addresses = thread.split('\n').filter(l => l.includes('(' + image + ' +')).map(l => /\[(0x[\da-f]+)\]/.exec(l)[1]);
    assert.ok(addresses.length > 0);
    return execFileSync('atos',['-arch','arm64e','-o',binary,'-l',row[0],...addresses],{encoding:'utf8'});
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
    const [run, symbols] = process.argv.slice(2);
    const read = file => fs.readFileSync(path.join(run,'target',file),'utf8').trim();
    assert.equal(read('normal-key'),'true');
    const {pid,executable} = JSON.parse(read('client-id.json'));
    assert.equal(executable,'/usr/sbin/WirelessRadioManagerd');
    const serverPid = Number(read('initial-server.pid'));
    const {client,caller,internal,ari} = followWaits(read('wait-stacks.txt'),pid,serverPid);
    const core = symbolize(client,caller.block,'CoreLocation',symbols);
    assert.match(core,/^CLCopyGnssBandsInUse \(/m);
    const ipc = symbolize(client,caller.block,'libxpc.dylib',symbols);
    assert.match(ipc,/^xpc_connection_send_message_with_reply_sync \(/m);
    console.log(JSON.stringify({pid,serverPid,callerThread:caller.id,internalThread:internal.id,ariThread:ari.id,
        boot:JSON.parse(fs.readFileSync(path.join(run,'device.json'),'utf8')).result.boot_session_uuid}));
}
