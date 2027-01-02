// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the button and the exact code it sends to the Premiere host.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const source = fs.readFileSync("control/panel/preview.js", "utf8");
function setup(host = "PPRO", language = "en") {
    const nodes = {preview:{hidden:true},render:{}, "render-state":{}, "preview-help":{}};
    const ctx = {
        nodes, renders:0, consent:true, start:13, end:32.5,
        sequence:{sequenceID:"sequence 1",getInPoint:()=>ctx.start,getOutPoint:()=>ctx.end},
        q:{player:{isPlaying:false},renderAll(){ctx.renders++;return true;}},
        confirm(){return ctx.consent;}
    };
    const cep = {
        getHostEnvironment:()=>JSON.stringify({appName:host}),
        evalScript(script,cb){
            const value = vm.runInNewContext(script,{
                app:{project:{activeSequence:ctx.sequence}, enableQE(){}},
                qe:{project:{getActiveSequence:()=>ctx.q}}
            });
            cb(value);
        }
    };
    vm.runInNewContext(source,{
        window:{__adobe_cep__:cep,confirm:msg=>ctx.confirm(msg)},
        document:{getElementById:id=>nodes[id]},navigator:{language}
    });
    ctx.click = () => {nodes.render.onclick();assert.equal(nodes.render.disabled,false);return nodes["render-state"].textContent;};
    return ctx;
}
assert.equal(setup("AEFT").nodes.preview.hidden,true);
const c=setup();
assert.equal(c.nodes.preview.hidden,false);
c.consent=false;
assert.equal(c.click(),"");
c.consent=true;
c.q.player.isPlaying=true;
assert.match(c.click(),/Stop playback/);
c.q.player.isPlaying=false;
c.confirm=msg=>{assert.match(msg,/19\.5/);c.end++;return true;};
assert.match(c.click(),/changed/);
c.sequence=null;
assert.match(c.click(),/Open a sequence/);
assert.equal(c.renders,0);
const tr=setup("PPRO","tr");
assert.match(tr.click(),/Önizleme hazır/);
assert.equal(tr.renders,1);
tr.q.renderAll=()=>false;
assert.match(tr.click(),/durdu/);
tr.q.renderAll=()=>{throw new Error("host error");};
assert.match(tr.click(),/hazırlanamadı/);
console.log("Premiere preview action passed");
