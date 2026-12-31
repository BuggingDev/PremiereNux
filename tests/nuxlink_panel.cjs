// SPDX-License-Identifier: GPL-3.0-or-later
// CEP timer and visibility contract, with a simulated event loop.
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const nodes={link:{},send:{},sync:{},auto:{checked:false},status:{},camera:{checked:false},live:{hidden:true}};
let id=0,command,timer=null,changed,reads=0,calls=0,token="old",done;
const document={getElementById:id=>nodes[id],addEventListener:(type,fn)=>changed=fn,hidden:false};
const window={__adobe_cep__:{evalScript:(s,cb)=>{calls++;command=s;done=cb;}},
    cep:{fs:{readFile:p=>{if(/edited|timeline/.test(p))return {err:3,data:""};reads++;return {err:0,data:token};}}}};
vm.runInNewContext(fs.readFileSync('nuxlink/panel/panel.js','utf8'),{
    window,document,navigator:{language:'en'},setTimeout(fn,ms){if(ms===400)return -1;assert.equal(timer,null);timer=fn;return ++id;},clearTimeout(old){if(old===id)timer=null;}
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

// Older Chromium uses prefixed visibility events and can lack the CEP file API.
delete document.hidden;
document.webkitHidden=false;
delete window.cep;
nodes.auto.checked=false;
let delay;
document.addEventListener=(type,fn)=>{assert.equal(type,"webkitvisibilitychange");changed=fn;};
vm.runInNewContext(fs.readFileSync('nuxlink/panel/panel.js','utf8'),{
    window,document,navigator:{language:'en'},setTimeout(fn,ms){if(ms===400)return -1;timer=fn;delay=ms;return ++id;},clearTimeout(old){if(old===id)timer=null;}
});
nodes.auto.checked=true;nodes.auto.onchange();done("idle");
assert.equal(delay,30000);
document.webkitHidden=true;changed();
assert.equal(timer,null);
nodes.sync.onclick();
assert.equal(command,"NuxLink.sync()");
done("idle");
assert.equal(timer,null);

// The live camera loads each new picture once, waits for it, never calls Premiere and stops when hidden.
{
    const files={},live={hidden:true},camera={checked:false},timers=new Map();
    let next=0,srcs=[],wait,change,hosts=0;
    Object.defineProperty(live,'src',{set(v){srcs.push(v);}});
    const page={getElementById:n=>({live,camera}[n]||{}),addEventListener:(t,fn)=>change=fn,hidden:false};
    const tick=()=>{const [[n,fn]]=timers;timers.delete(n);fn();};
    vm.runInNewContext(fs.readFileSync('nuxlink/panel/panel.js','utf8'),{
        window:{__adobe_cep__:{evalScript(){hosts++;}},cep:{fs:{ERR_NOT_FOUND:3,readFile:p=>p in files?{err:0,data:files[p]}:{err:3}}}},
        document:page,navigator:{language:'tr'},setTimeout(fn,ms){if(ms===400)return -1;wait=ms;timers.set(++next,fn);return next;},clearTimeout(n){timers.delete(n);}
    });
    assert.equal(timers.size,0);
    camera.checked=true;camera.onchange();
    assert.deepEqual([srcs.length,timers.size,live.hidden],[0,1,true]);
    files['C:\\NuxLink\\live.txt']='5-1';tick();
    assert.deepEqual(srcs,['file:///C:/NuxLink/live.png?5-1']);
    assert.equal(timers.size,0);
    live.onload();
    assert.deepEqual([live.hidden,timers.size,wait],[false,1,50]);
    for(let i=0;i<150;i++)tick();
    assert.deepEqual([srcs.length,wait],[1,500]);
    files['C:\\NuxLink\\live.txt']='5-2';tick();live.onload();
    assert.deepEqual([srcs.length,wait],[2,50]);
    page.hidden=true;change();
    assert.equal(timers.size,0);
    page.hidden=false;change();
    delete files['C:\\NuxLink\\live.txt'];tick();
    assert.equal(live.hidden,true);
    camera.checked=false;camera.onchange();
    assert.deepEqual([timers.size,hosts],[0,0]);
    console.log('Live camera: one load per picture, no host calls, no timer when hidden or off.');
}

// A live composition is placed once it is built. Each change of its project asks for one refresh.
{
    const files={},parts={},calls=[];
    let next=null,done,change;
    const part=n=>parts[n]||(parts[n]={});
    const page={getElementById:part,addEventListener:(t,fn)=>change=fn,hidden:false};
    vm.runInNewContext(fs.readFileSync('nuxlink/panel/panel.js','utf8'),{
        window:{__adobe_cep__:{evalScript(s,cb){calls.push(s);done=cb;}},
            cep:{fs:{ERR_NOT_FOUND:3,readFile:p=>p in files?{err:0,data:files[p]}:{err:3}}}},
        document:page,navigator:{language:'en'},setTimeout(fn,ms){if(ms!==400)return 0;next=fn;return 1;},clearTimeout(n){if(n===1)next=null;}
    });
    const tick=()=>{const fn=next;next=null;fn();};
    const job='NL1700000000000-5',dir='C:\\NuxLink\\',path='Z%3A%5CEv%5Ci%C5%9F.aep';
    part('link').onclick();done('link:'+job);
    assert.match(part('status').textContent,/Waiting for After Effects/);
    assert.equal(part('link').disabled,false);
    for(let i=0;i<50;i++)tick();
    assert.deepEqual(calls,['NuxLink.link()']);
    files[dir+'edited.txt']=path+'\t6';tick();
    assert.equal(calls.pop(),'NuxLink.refresh("'+path+'")');
    done('EvalScript error.');
    assert.doesNotMatch(part('status').textContent,/error/i);
    tick();
    assert.equal(calls.pop(),'NuxLink.refresh("'+path+'")');
    done('idle');
    files[dir+job+'\\comp.tsv']=path+'\tEdit';
    files[dir+'edited.txt']=path+'\t7';
    tick();
    assert.equal(calls.pop(),'NuxLink.place("'+job+'")');
    // A change while Premiere is busy waits. Several of them become one refresh.
    files[dir+'edited.txt']=path+'\t8';tick();
    files[dir+'edited.txt']=path+'\t9';tick();
    assert.equal(calls.length,1);
    done('Linked');
    tick();
    assert.equal(calls.pop(),'NuxLink.refresh("'+path+'")');
    done('idle');
    assert.equal(part('status').textContent,'Linked');
    for(let i=0;i<50;i++)tick();
    assert.equal(calls.length,1);
    files[dir+'edited.txt']='x");evil("\t10';tick();
    assert.equal(calls.pop(),'NuxLink.refresh("x)evil(")');
    done('idle');
    // A film from Blender: once per film, again after an error, and a failed composition is named.
    files[dir+'timeline.txt']='NL1700000000000-5/v1700000000009.mp4';
    tick();
    assert.equal(calls.pop(),'NuxLink.film("'+job+'")');
    done('Error: Open the project first.');
    assert.equal(part('status').textContent,'Linked');
    tick();
    assert.equal(calls.pop(),'NuxLink.film("'+job+'")');
    done('Blender is live');
    assert.equal(part('status').textContent,'Blender is live');
    for(let i=0;i<9;i++)tick();
    assert.equal(calls.length,1);
    part('link').onclick();done('link:NL1700000000000-6');
    files[dir+'NL1700000000000-6\\error.txt']='Offline%3A%20%C5%9F.mp4';
    tick();
    assert.equal(part('status').textContent,'Error: Offline: ş.mp4');
    page.hidden=true;change();
    assert.equal(next,null);
    console.log('Live link: placed once, one refresh per change, no timer when hidden.');
}

// CSS-hidden features must not do background work even with restored checkboxes.
{
    const hidden = {nodeType:1, parentElement:null};
    const controls = {};
    for (const name of ['auto','camera','link','sync','send','live'])
        controls[name] = {nodeType:1,checked:true,parentElement:hidden};
    const page = {head:{appendChild(s){assert.match(s.textContent,/display:none/)}},
        createElement:()=>({}),getElementById:id=>controls[id],addEventListener(){}};
    const browser = {getComputedStyle:n=>({display:n===hidden?'none':'block'}),
        cep:{fs:{readFile(p){assert.equal(p,'C:/NuxControl/panel.css');return {err:0,data:'label{display:none}'}}}}};
    vm.runInNewContext(fs.readFileSync('nuxlink/panel/panel.js','utf8'),{
        window:browser,document:page,navigator:{language:'en'},setTimeout(){assert.fail('unexpected timer')},clearTimeout(){}
    });
    controls.auto.onchange();
    controls.camera.onchange();
    assert.equal(controls.live.hidden,true);
}
