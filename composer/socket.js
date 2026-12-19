// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PremiereNux contributors
/* Local text WebSocket for Animation Composer in Wine. The plugin's installed files stay untouched. */
(function() {
    const fs = require('fs');
    const dir = 'file:/C:/pn-composer-io/';
    const utf8 = {
        encoding: 'utf-8'
    };
    const Native = globalThis.WebSocket;
    let serial = 0;
    class LocalSocket {
        constructor(url, ...args) {
            if (!/^ws:\/\/localhost:\d+\/api\?class=unknown$/.test(String(url))) return new Native(url, ...args);
            this.url = String(url);
            this.id = Date.now().toString(16) + (++serial).toString(16);
            this.readyState = 0;
            this.bufferedAmount = 0;
            this.listeners = {};
            this.queue = Promise.resolve();
            this.count = 0;
            this.write({type: 'connect', url: this.url, protocols: args[0] || []});
            this.poll();
        }
        addEventListener(type, fn) {
            (this.listeners[type] || (this.listeners[type] = new Set())).add(fn);
        }
        removeEventListener(type, fn) {
            if (this.listeners[type]) this.listeners[type].delete(fn);
        }
        emit(e) {
            e.target = e.currentTarget = this;
            const fn = this['on' + e.type];
            if (typeof fn === 'function') fn.call(this, e);
            for (const f of this.listeners[e.type] || []) f.call(this, e);
        }
        failed() {
            if (this.readyState !== 3) {
                this.readyState = 3;
                this.emit({type: 'error'});
                this.emit({type: 'close', code: 1006, wasClean: false, reason: ''});
            }
        }
        write(msg) {
            const path = dir + this.id + '-' + String(++this.count).padStart(10, '0');
            this.queue = this.queue
                             .then(async () => {
                                 await fs.writeFile(path + '.tmp', JSON.stringify(msg), utf8);
                                 await fs.rename(path + '.tmp', path + '.out');
                             })
                             .catch(() => this.failed());
        }
        async poll() {
            if (this.readyState === 3) return;
            let delay = 100;
            try {
                const names =
                    (await fs.readdir(dir)).filter(n => n.startsWith(this.id + '-') && n.endsWith('.in')).sort();
                for (const name of names) {
                    const msg = JSON.parse(await fs.readFile(dir + name, utf8));
                    await fs.unlink(dir + name);
                    if (msg.type === 'open') {
                        this.readyState = 1;
                        this.protocol = msg.protocol;
                    }
                    if (msg.type === 'close') this.readyState = 3;
                    try {
                        this.emit(msg);
                    } catch (e) {
                        console.error('Composer socket listener', e.message);
                    }
                    this.busyUntil = Date.now() + 1800;
                }
                if (Date.now() < this.busyUntil || this.readyState === 0) delay = 22;
            } catch (err) {
                this.failed();
                return;
            }
            if (this.readyState !== 3) setTimeout(() => this.poll(), delay);
        }
        send(data) {
            if (this.readyState !== 1) throw Error('Animation Composer socket is closed');
            if (typeof data !== 'string') throw TypeError('Animation Composer requires text messages');
            this.busyUntil = Date.now() + 1800;
            this.write({type: 'send', data});
        }
        close() {
            if (this.readyState < 2) {
                this.readyState = 2;
                this.write({type: 'close'});
            }
        }
    }
    for (const o of [LocalSocket, LocalSocket.prototype])
        Object.assign(o, {CONNECTING: 0, OPEN: 1, CLOSING: 2, CLOSED: 3});
    Object.defineProperty(globalThis, 'WebSocket', {value: LocalSocket, configurable: true, writable: true});
})();
