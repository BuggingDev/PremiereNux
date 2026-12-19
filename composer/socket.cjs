// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PremiereNux contributors
const WebSocket = require('ws');
/* Only the loopback API port published by Animation Composer for Premiere. */
const fs = require('node:fs');
const path = require('node:path');
const [dir, config] = process.argv.slice(2);
let current;
function allowed(port) {
    return fs.existsSync(config) && Number.isInteger(port) && port > 1023 && port < 65536 &&
        fs.readdirSync(config).some(file => {
            if (!/^api_[a-f0-9]+$/i.test(file)) return false;
            try {
                const name = path.join(config, file);
                if (!fs.lstatSync(name).isFile() || fs.statSync(name).size > 1024) return false;
                const info = JSON.parse(fs.readFileSync(name, 'utf8'));
                return info.host === 'premierepro' && info.port === port;
            } catch {
                return false;
            }
        });
}
function open(id, url, protocols) {
    let seq = 0;
    const post = msg => {
        const file = path.join(dir, id + '-' + String(++seq).padStart(10, '0'));
        fs.writeFileSync(file + '.new', JSON.stringify(msg), {flag: 'wx', mode: 0o600});
        fs.renameSync(file + '.new', file + '.in');
    };
    const match = typeof url === 'string' && /^ws:\/\/localhost:(\d+)\/api\?class=unknown$/.exec(url);
    const valid = typeof protocols === 'string' ||
        (Array.isArray(protocols) && protocols.every(p => typeof p === 'string'));
    if (!match || !valid || !allowed(Number(match[1]))) {
        post({type: 'close', code: 1006, wasClean: false, reason: ''});
        return;
    }
    if (current) current.close();
    const ws = new WebSocket(url, protocols, {
        family: 4,
        handshakeTimeout: 7500,
        maxPayload: 16777216,
        lookup: (_host, opts, cb) =>
            opts.all ? cb(null, [{address: '127.0.0.1', family: 4}]) : cb(null, '127.0.0.1', 4)
    });
    current = ws;
    ws.id = id;
    ws.onopen = () => {
        console.log('Composer UXP connected');
        post({type: 'open', protocol: ws.protocol});
    };
    ws.onmessage = e => {
        if (typeof e.data === 'string')
            post({type: 'message', data: e.data});
        else
            ws.close();
    };
    ws.onerror = () => {
        console.log('Waiting for the Premiere host');
        post({type: 'error'});
    };
    ws.onclose = e => {
        console.log('close', e.code);
        if (ws === current) current = null;
        post({type: 'close', code: e.code, wasClean: e.wasClean, reason: ''});
    };
}
function consume() {
    for (const file of fs.readdirSync(dir).sort()) {
        const match = /^([a-f0-9]{10,20})-\d{10}\.out$/.exec(file);
        if (!match) continue;
        const full = path.join(dir, file);
        const st = fs.lstatSync(full);
        if (!st.isFile() || st.size > 16 * 1024 * 1024) {
            fs.unlinkSync(full);
            continue;
        }
        const raw = fs.readFileSync(full, 'utf8');
        fs.unlinkSync(full);
        try {
            const msg = JSON.parse(raw);
            if (msg.type === 'connect')
                open(match[1], msg.url, msg.protocols);
            else if (current && current.id === match[1]) {
                if (msg.type === 'send' && typeof msg.data === 'string')
                    current.send(msg.data);
                else if (msg.type === 'close')
                    current.close();
            }
        } catch {
            console.error('Invalid Composer request');
        }
    }
}
fs.watch(dir, (type, file) => {
    if (file && file.endsWith('.out')) consume();
});
consume();
