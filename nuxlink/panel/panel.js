// SPDX-License-Identifier: GPL-3.0-or-later
(function () {
    // CEP 4 embeds an ES5 browser. Keep this entry point free of ES2015 syntax.
    function get(id) { return document.getElementById(id); }
    var cep = window.__adobe_cep__;
    var tr = /^tr/i.test(navigator.language);
    if (tr) {
        get("guide").textContent = "Zaman çizelgesinden video kliplerini seç. Orijinal ses Premiere’de kalır.";
        get("link").textContent = "Canlı After Effects kompozisyonuyla değiştir";
        get("send").textContent = "After Effects veya Blender’a gönder";
        get("sync").textContent = "Hazır çıktıları içe aktar";
        get("watch").textContent = "Yeni sürümleri otomatik eşle";
        get("cameratext").textContent = "Blender kamerasını canlı göster";
    }
    // Apply browser CSS before starting any background work.
    if (document.head && window.cep && window.cep.fs) {
        var css = window.cep.fs.readFile("C:/NuxControl/panel.css");
        if (!css.err && css.data) {
            var style = document.createElement("style");
            style.textContent = css.data;
            document.head.appendChild(style);
        }
    }
    function removed(node) {
        if (!style || !window.getComputedStyle) return false;
        while (node && node.nodeType === 1) {
            if (window.getComputedStyle(node).display === "none") return true;
            node = node.parentElement;
        }
        return false;
    }
    var auto = get("auto");
    var busy = false, timer, last, queued;
    function enabled() { return auto.checked && !removed(auto) && !document.hidden && !document.webkitHidden; }

    // Read a single short hint in CEP. No ExtendScript call for unchanged renders.
    function hint(name) {
        try {
            var fs = window.cep.fs;
            var file = fs.readFile("C:\\NuxLink\\" + (name || "latest.txt"));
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
        var value = hint();
        if (value === null || value !== last) run("NuxLink.sync()", true, value);
        else schedule();
    }
    function lock(on) { get("link").disabled = get("send").disabled = get("sync").disabled = on; }
    function run(command, silent, token) {
        // A click during a background import must reach Premiere exactly once.
        if (busy) {
            if (!silent && !queued) {
                queued = {command:command, token:token};
                lock(true);
            }
            return;
        }
        clearTimeout(timer);
        busy = true;
        if (!silent) lock(true);
        cep.evalScript(command, function (result) {
            busy = false;
            if (!silent) lock(false);
            var sent = /^link:(NL\d{13}-\d+)$/.exec(result);
            if (sent) {
                pending.push(sent[1]);
                result = tr ? "After Effects bekleniyor. Kapalıysa aç." :
                    "Waiting for After Effects. Open it if it is closed.";
            }
            if (result !== "idle" || !silent) {
                get("status").textContent = result === "idle" ?
                    (tr ? "Yeni çıktı yok." : "No new renders for this project.") : result;
            }
            if (/^(Error|EvalScript error)/i.test(result)) auto.checked = false;
            else if (token !== undefined) last = token;
            proceed();
        });
    }
    function proceed() {
        if (queued) {
            var next = queued;
            queued = null;
            run(next.command, false, next.token);
        } else schedule();
    }
    function resume() {
        clearTimeout(timer);
        if (enabled()) check();
    }
    // Live compositions. Two small files tell when After Effects has built one or changed its project.
    // A third one names the newest film of a Blender scene that Premiere follows.
    var pending = [], seen = {}, failed = 0, watchTimer;
    // The page can be ready before its Premiere script. A change counts as seen only after the refresh worked.
    function follow(name, value, call) {
        busy = true;
        cep.evalScript("NuxLink." + call + '("' + value.split(/[\t\/]/)[0].replace(/[^\w.%~!*()-]/g, "") + '")', function (result) {
            busy = false;
            failed = /^(Error|EvalScript error)/i.test(result) || !result ? failed + 1 : 0;
            if (!failed || failed > 20) {
                seen[name] = value;
                failed = 0;
                if (result && result !== "idle") get("status").textContent = result;
            }
            proceed();
        });
    }
    function watch() {
        clearTimeout(watchTimer);
        if (document.hidden || document.webkitHidden || (!pending.length && removed(get("link")))) return;
        if (!busy) {
            for (var i = 0; i < pending.length; i++) {
                if (hint(pending[i] + "\\comp.tsv")) {
                    run('NuxLink.place("' + pending.splice(i, 1)[0] + '")', false);
                    break;
                }
                var problem = hint(pending[i] + "\\error.txt");
                if (problem) {
                    get("status").textContent = "Error: " + decodeURIComponent(problem);
                    pending.splice(i--, 1);
                }
            }
        }
        if (!busy) {
            // The first value counts too: it can be a change made while the panel was closed.
            var value = hint("edited.txt"), blender = hint("timeline.txt");
            if (value && value !== seen.edited) follow("edited", value, "refresh");
            else if (blender && blender !== seen.film) follow("film", blender, "film");
        }
        watchTimer = setTimeout(watch, 400);
    }
    // Blender replaces a small picture while its camera moves. This never calls into Premiere.
    var camera = get("camera"), live = get("live"), liveTimer, shown = "", quiet = 0;
    function look() {
        clearTimeout(liveTimer);
        if (!camera.checked || removed(camera) || document.hidden || document.webkitHidden) return;
        var value = hint("live.txt");
        if (value && value !== shown) {
            shown = value;
            quiet = 0;
            // The next look waits for the picture, so a slow machine skips pictures and does not queue them.
            live.onload = function () { live.hidden = false; next(); };
            live.onerror = function () { shown = ""; next(); };
            live.src = "file:///C:/NuxLink/live.png?" + value;
            return;
        }
        if (!value) { live.hidden = true; shown = ""; }
        quiet++;
        next();
    }
    function next() {
        clearTimeout(liveTimer);
        liveTimer = setTimeout(look, quiet < 100 ? 50 : 500);
    }
    camera.onchange = function () {
        quiet = 0;
        shown = "";
        if (!camera.checked || removed(camera)) {
            live.hidden = true;
            live.onload = live.onerror = null;
            if (live.removeAttribute) live.removeAttribute("src");
        }
        look();
    };
    get("link").onclick = function () { run("NuxLink.link()", false); };
    get("send").onclick = function () { run("NuxLink.send()", false); };
    get("sync").onclick = function () { run("NuxLink.sync()", false, hint()); };
    auto.onchange = function () { last = undefined; resume(); };
    document.addEventListener("hidden" in document ? "visibilitychange" : "webkitvisibilitychange", function () {
        resume();
        look();
        watch();
    });
    if (style && window.addEventListener) window.addEventListener("resize", function () {
        resume();
        if (removed(camera)) camera.onchange();
        else look();
        watch();
    });
    watch();
}());
