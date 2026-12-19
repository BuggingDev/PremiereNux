// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PremiereNux contributors
// Exercise both ends with a synthetic local server and a UXP-style asynchronous file API.
const assert = require('node:assert/strict');
const {spawn} = require('node:child_process');
const {once} = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {WebSocketServer} = require('ws');
const dir = path.join(process.argv[2], 'io');
const config = path.join(process.argv[2], 'config');
fs.mkdirSync(dir);
fs.mkdirSync(config);

function local(file) {
    assert.match(file, /^file:\/C:\/pn-composer-io\//);
    return path.join(dir, file.split('/').pop());
}
const uxp = {
    readdir: p => fs.promises.readdir(local(p)),
    readFile: (p, options) => fs.promises.readFile(local(p), options),
    writeFile: (p, value, options) => fs.promises.writeFile(local(p), value, options),
    rename: (p, next) => fs.promises.rename(local(p), local(next)),
    unlink: p => fs.promises.unlink(local(p))
};
const context = {require: name => {assert.equal(name, 'fs'); return uxp;}, console, setTimeout};
vm.runInNewContext(fs.readFileSync('composer/socket.js', 'utf8'), context);

async function main() {
    const server = new WebSocketServer({host: '127.0.0.1', port: 0});
    await once(server, 'listening');
    const port = server.address().port;
    const target = 'ws://localhost:' + port + '/api?class=unknown';
    let count = 0;
    server.on('connection', client => {
        count++;
        client.on('message', message => client.send(message.toString()));
    });
    const helper = spawn(process.execPath, ['composer/socket.cjs', dir, config], {stdio: 'inherit'});
    const timer = setTimeout(() => {helper.kill(); process.exit(1);}, 8000);
    try {
        const refused = new context.WebSocket(target);
        await new Promise(resolve => refused.onclose = resolve);
        assert.equal(count, 0);
        fs.writeFileSync(path.join(config, 'api_002a'), JSON.stringify({host: 'premierepro', port}));
        const socket = new context.WebSocket(target, 'composer-test');
        const messages = [];
        await new Promise((resolve, reject) => {
            socket.onopen = () => {socket.send('one'); socket.send('iki');};
            socket.onmessage = e => {
                messages.push(e.data);
                if (messages.length === 2) socket.close();
            };
            socket.onclose = resolve;
            socket.onerror = () => reject(Error('socket failed'));
        });
        assert.equal(socket.protocol, 'composer-test');
        assert.equal(count, 1);
        assert.deepEqual(messages, ['one', 'iki']);
        console.log('Composer socket round trip passed');
    } finally {
        clearTimeout(timer);
        helper.kill();
        server.close();
    }
}
main().catch(e => {console.error(e); process.exit(1);});
