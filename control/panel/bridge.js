// SPDX-License-Identifier: GPL-3.0-or-later
// Keep authorization separate from the customizable panels and the NuxLink job files.
(function () {
    "use strict";
    var cep = window.__adobe_cep__, fs = window.cep.fs;
    var host = JSON.parse(cep.getHostEnvironment()).appName;
    var name = {PPRO:"pp", AEFT:"ae"}[host];
    var base = "C:/NuxControl/" + name + ".", session, timer;
    var button = document.getElementById("allow"), state = document.getElementById("state");
    var tr = /^tr/i.test(navigator.language);
    document.getElementById("host").textContent = host;
    if (!name) return;
    if (tr) {
        document.getElementById("warning").textContent = "Güvendiğin yerel ajanlar kod çalıştırabilir, projeleri değiştirebilir ve dosyalara erişebilir. Erişimi burada durdurabilirsin. Başlamış komutlar tamamlanabilir.";
    }
    function stop() {
        clearTimeout(timer);
        if (session && fs.readFile(base + "session").data === session) fs.deleteFile(base + "session");
        session = null;
        button.setAttribute("aria-pressed", "false");
        button.textContent = tr ? "Bu oturumda izin ver" : "Allow for this session";
        state.textContent = tr ? "Kapalı" : "Off";
    }
    function poll() {
        var path = base + session, file = fs.readFile(path);
        if (file.err !== 0) {
            timer = setTimeout(poll, 300);
            return;
        }
        // Claim before execution. A timeout can remove a request before it is claimed.
        if (fs.deleteFile(path).err !== 0) return stop();
        var job;
        try { job = JSON.parse(file.data); } catch (e) { return stop(); }
        if (!job || !/^[a-f0-9]{32}$/.test(job.id) || typeof job.body !== "string" ||
            !(job.until >= Date.now())) return stop();
        if (fs.readFile(base + "session").data !== session) return stop();
        var current = session;
        state.textContent = (tr ? "Çalışıyor " : "Running ") + job.id.slice(0, 8);
        // ExtendScript has no guaranteed JSON object. Return text with an explicit error marker.
        var script = '(function(){try{return "OK:"+String((function(){\n' + job.body +
            '\n})());}catch(e){return "ERR:"+String(e)+" (line "+e.line+")";}}())';
        cep.evalScript(script, function (value) {
            value = String(value);
            var ok = value.slice(0, 3) === "OK:";
            var result = JSON.stringify({ok:ok, text:value.replace(/^(OK|ERR):/, "")});
            var saved = fs.writeFile(base + job.id + ".json", result).err === 0;
            if (current !== session) return;
            if (!saved) return stop();
            state.textContent = (ok ? "OK " : "Error ") + job.id.slice(0, 8);
            timer = setTimeout(poll, 100);
        });
    }
    var css = fs.readFile("C:/NuxControl/panel.css");
    if (!css.err && css.data) {
        var style = document.createElement("style");
        style.textContent = css.data;
        document.head.appendChild(style);
    }
    stop();
    button.disabled = false;
    button.onclick = function () {
        if (session) return stop();
        // A stylesheet can change button labels visually. Confirm outside the styled document.
        if (!window.confirm(document.getElementById("warning").textContent)) return;
        var nonce = new Uint32Array(4);
        window.crypto.getRandomValues(nonce);
        session = Array.prototype.map.call(nonce, function (x) {
            return ("00000000" + x.toString(16)).slice(-8);
        }).join("");
        if (fs.writeFile(base + "session", session).err !== 0) {
            stop();
            state.textContent = "Cannot write C:/NuxControl";
            return;
        }
        button.setAttribute("aria-pressed", "true");
        button.textContent = tr ? "Erişimi durdur" : "Stop access";
        state.textContent = tr ? "Bağlantıya hazır" : "Listening";
        poll();
    };
    window.addEventListener("unload", stop);
}());
