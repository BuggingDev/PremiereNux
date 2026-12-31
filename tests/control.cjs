// SPDX-License-Identifier: GPL-3.0-or-later
// Run the real CLI and CEP bridge against the same directory with mock host objects.
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), crypto = require('node:crypto');
const {execFile, execFileSync} = require('node:child_process');
const call = require('node:util').promisify(execFile);
const [bin, dir] = process.argv.slice(2);
const path = p => dir + '/' + p.replace(/^C:\/NuxControl\//, '');
const cepfs = {
    readFile(p) { try {return {err:0,data:fs.readFileSync(path(p),'utf8')}} catch {return {err:3}} },
    writeFile(p,v) {fs.writeFileSync(path(p),v);return {err:0}},
    deleteFile(p) {fs.unlinkSync(path(p));return {err:0}}
};
async function test(host, name, project) {
    const nodes = {state:{},host:{},warning:{},allow:{setAttribute(){}}};
    const document = {getElementById:id=>nodes[id]};
    let unload, calls=0, consent=false;
    const window = {crypto:crypto.webcrypto,cep:{fs:cepfs},confirm:()=>consent,
        addEventListener:(e,f)=>unload=f,__adobe_cep__:{
            getHostEnvironment:()=>JSON.stringify({appName:host}),
            evalScript(script,cb){
                calls++;
                cb(vm.runInNewContext(script,{app:{project,version:'27'}}));
            }
        }};
    vm.runInNewContext(fs.readFileSync('control/panel/bridge.js','utf8'),{
        window,document,navigator:{language:'en'},setTimeout,clearTimeout
    });
    nodes.allow.onclick();
    assert(!fs.existsSync(dir+'/'+name+'.session'));
    consent=true;
    nodes.allow.onclick();
    try {
        let r=await call(bin,[dir,name,'inspect']);
        assert.match(JSON.parse(r.stdout).text,/İş/);
        r=await call(bin,[dir,name,'script','return "çekim " + app.version;']);
        assert.deepEqual(JSON.parse(r.stdout),{ok:true,text:'çekim 27'});
        await assert.rejects(call(bin,[dir,name,'script','throw Error("stop");']),e=>/stop/.test(e.stdout));
        assert.equal(calls,3);
    } finally {unload();}
    await assert.rejects(call(bin,[dir,name,'inspect']),e=>/allow access/.test(e.stdout));
}
(async ()=>{
    await test('PPRO','pp',{path:'İş.prproj',sequences:{numSequences:0},activeSequence:null});
    await test('AEFT','ae',{file:{fsName:'İş.aep'},numItems:0});
    const input = ['initialize','tools/list','tools/call'].map((method,i)=>JSON.stringify({
        id:i,jsonrpc:'2.0',method,params:{name:'nux_inspect',arguments:{host:'ae'}}
    })).join('\n');
    const results=execFileSync(bin,[dir,'mcp'],{input,encoding:'utf8'}).trim().split('\n').map(JSON.parse);
    assert.equal(results[1].result.tools.length,2);
    assert(results[2].result.isError);
    console.log('Both hosts, session consent, CLI, UTF-8, errors and MCP passed');
})().catch(e=>{console.error(e);process.exitCode=1});
