// SPDX-License-Identifier: GPL-3.0-or-later
(function () {
    const get = id => document.getElementById(id);
    const cep = window.__adobe_cep__;
    const tr = /^tr/i.test(navigator.language);
    if (tr) {
        get("guide").textContent = "Zaman çizelgesinden video kliplerini seç. Orijinal ses Premiere’de kalır.";
        get("send").textContent = "After Effects’e gönder";
        get("sync").textContent = "Hazır çıktıları içe aktar";
        get("watch").textContent = "Yeni sürümleri otomatik eşle";
    }
    const auto = get("auto");
    let busy = false, timer, last, queued;
    function enabled() { return auto.checked && !document.hidden; }

    // Read a single short hint in CEP. No ExtendScript call for unchanged renders.
    function hint() {
        try {
            const fs = window.cep.fs;
            const file = fs.readFile("C:\\NuxLink\\latest.txt");
            if (file.err === 0) return file.data;
            if (file.err === fs.ERR_NOT_FOUND) return "";
        } catch (e) { /* Older CEP engines can still use manual sync. */ }
        return null;
    }
    function schedule() {
        clearTimeout(timer);
        if (enabled() && !busy) timer = setTimeout(check, last === null ? 30000 : 4000);
    }
    function check() {
        if (busy || !enabled()) return;
        const value = hint();
        if (value === null || value !== last) run("NuxLink.sync()", true, value);
        else schedule();
    }
    function run(command, silent, token) {
        // A click during a background import must reach Premiere exactly once.
        if (busy) {
            if (!silent && !queued) {
                queued = {command, token};
                get("send").disabled = get("sync").disabled = true;
            }
            return;
        }
        clearTimeout(timer);
        busy = true;
        if (!silent) get("send").disabled = get("sync").disabled = true;
        cep.evalScript(command, result => {
            busy = false;
            if (!silent) get("send").disabled = get("sync").disabled = false;
            if (result !== "idle" || !silent) {
                get("status").textContent = result === "idle" ?
                    (tr ? "Yeni çıktı yok." : "No new renders for this project.") : result;
            }
            if (/^(Error|EvalScript error)/i.test(result)) auto.checked = false;
            else if (token !== undefined) last = token;
            if (queued) {
                const next = queued;
                queued = null;
                run(next.command, false, next.token);
            } else schedule();
        });
    }
    function resume() {
        clearTimeout(timer);
        if (enabled()) check();
    }
    get("send").onclick = () => run("NuxLink.send()", false);
    get("sync").onclick = () => run("NuxLink.sync()", false, hint());
    auto.onchange = () => { last = undefined; resume(); };
    document.addEventListener("visibilitychange", resume);
}());
