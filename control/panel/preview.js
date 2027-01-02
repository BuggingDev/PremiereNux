// SPDX-License-Identifier: GPL-3.0-or-later
// This fixed panel action does not read agent jobs or open a control session.
(function () {
    "use strict";
    var cep = window.__adobe_cep__;
    if (JSON.parse(cep.getHostEnvironment()).appName !== "PPRO") return;
    var tr = /^tr/i.test(navigator.language);
    var button = document.getElementById("render");
    var output = document.getElementById("render-state");
    document.getElementById("preview").hidden = false;
    if (tr) {
        document.getElementById("preview-help").textContent =
            "Akıcı oynatma için giriş ve çıkış arasını diske işler. İşaret yoksa tüm sekansı işler.";
        button.textContent = "Önizlemeleri hazırla";
    }

    // Runs inside Premiere. Never interpolate project names or other host data into script source.
    function preview(expected) {
        try {
            var s = app.project && app.project.activeSequence;
            if (!s) return "empty";
            app.enableQE();
            var q = qe.project.getActiveSequence();
            if (!q || !q.renderAll) return "unsupported";
            if (q.player.isPlaying) return "playing";
            var start = Number(s.getInPoint()), end = Number(s.getOutPoint());
            if (!(end > start) || !isFinite(end - start)) return "range";
            var key = String(s.sequenceID) + ":" + start + ":" + end;
            if (!expected) return "range|" + (end - start).toFixed(1) + "|" + key;
            if (expected !== key) return "changed";
            var t = new Date().getTime();
            if (!q.renderAll()) return "stopped";
            return "done|" + ((new Date().getTime() - t) / 1000).toFixed(1);
        } catch (e) {
            return "failed";
        }
    }

    var messages = {
        empty: ["Open a sequence first.", "Önce bir sekans aç."],
        playing: ["Stop playback first.", "Önce oynatmayı durdur."],
        range: ["Check the In and Out points.", "Giriş ve çıkış noktalarını kontrol et."],
        changed: ["The sequence or range changed. Try again.", "Sekans veya aralık değişti. Tekrar dene."],
        unsupported: ["Preview rendering is unavailable.", "Önizleme oluşturma desteklenmiyor."],
        stopped: ["Rendering stopped or no previews were needed.", "İşlem durdu veya yeni önizleme gerekmedi."],
        failed: ["Could not prepare previews.", "Önizlemeler hazırlanamadı."]
    };
    function finish(result) {
        button.disabled = false;
        var parts = String(result).split("|");
        if (parts[0] === "done") {
            output.textContent = tr ? "Önizleme hazır · " + parts[1] + " sn" : "Previews ready · " + parts[1] + " s";
        } else {
            output.textContent = (messages[result] || messages.failed)[tr ? 1 : 0];
        }
    }
    button.onclick = function () {
        if (button.disabled) return;
        button.disabled = true;
        output.textContent = "";
        var script = "(" + preview.toString() + ")";
        cep.evalScript(script + "()", function (result) {
            var parts = String(result).split("|");
            if (parts[0] !== "range" || parts.length !== 3) return finish(result);
            if (!window.confirm(tr ? parts[1] + " saniyelik önizleme diske yazılsın mı?" :
                    "Render " + parts[1] + " seconds of video previews to disk?")) {
                button.disabled = false;
                return;
            }
            output.textContent = tr ? "Premiere önizlemeleri hazırlıyor…" : "Rendering previews in Premiere…";
            cep.evalScript(script + "(" + JSON.stringify(parts[2]) + ")", finish);
        });
    };
}());
