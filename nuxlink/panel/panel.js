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
    let busy = false;
    function run(command, silent) {
        if (busy) return;
        busy = true;
        get("send").disabled = get("sync").disabled = true;
        cep.evalScript(command, result => {
            busy = false;
            get("send").disabled = get("sync").disabled = false;
            if (result !== "idle" || !silent) {
                get("status").textContent = result === "idle" ?
                    (tr ? "Yeni çıktı yok." : "No new renders for this project.") : result;
            }
            if (/^(Error|EvalScript error)/i.test(result)) get("auto").checked = false;
        });
    }
    get("send").onclick = () => run("NuxLink.send()");
    get("sync").onclick = () => run("NuxLink.sync()");
    setInterval(() => {
        if (get("auto").checked && !document.hidden) run("NuxLink.sync()", true);
    }, 4000);
}());
