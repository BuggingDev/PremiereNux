// SPDX-License-Identifier: GPL-3.0-or-later
// CEP timer and visibility contract, with a simulated event loop.
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const nodes={send:{},sync:{},auto:{checked:false},status:{}};
let command,timer=null,changed,reads=0,calls=0,token="old",done;
const document={getElementById:id=>nodes[id],addEventListener:(type,fn)=>changed=fn,hidden:false};
const window={__adobe_cep__:{evalScript:(s,cb)=>{calls++;command=s;done=cb;}},
    cep:{fs:{readFile:()=>{reads++;return {err:0,data:token};}}}};
vm.runInNewContext(fs.readFileSync('nuxlink/panel/panel.js','utf8'),{
    window,document,navigator:{language:'en'},setTimeout(fn){assert.equal(timer,null);timer=fn;return 1;},clearTimeout(){timer=null;}
});
assert.equal(timer,null);
nodes.auto.checked=true;
nodes.auto.onchange();
assert.equal(calls,1);
assert.equal(timer,null);
done("idle");
for(let i=0;i<1000;i++)timer();
assert.equal(calls,1);
assert.equal(reads,1001);
document.hidden=true;changed();
assert.equal(timer,null);
token="new";
document.hidden=false;changed();
assert.equal(calls,2);
assert.equal(timer,null);
nodes.auto.checked=false;nodes.auto.onchange();
done("Updated");
assert.equal(timer,null);
assert.equal(nodes.status.textContent,"Updated");
console.log('1000 idle checks: zero extra host calls. No timer when hidden or off.');
nodes.auto.checked=true;
nodes.auto.onchange();
nodes.send.onclick();
assert.equal(calls,3);
assert.equal(nodes.send.disabled,true);
done("idle");
assert.equal(calls,4);
assert.equal(command,"NuxLink.send()");
done("Sent");
assert.equal(nodes.send.disabled,false);
assert.equal(nodes.status.textContent,"Sent");
