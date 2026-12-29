// SPDX-License-Identifier: GPL-3.0-or-later
// Run the host scripts with a memory filesystem and small Premiere / AE object models.
const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict");
const root = "C:/NuxLink/", files = new Map([[root+"drives.tsv","E\t/media/SERT%20DISK\n"]]);
const dirs = [root], source = "Z:/media/SERT DISK/✳ İlk çekim.mp4";
files.set(source, "original");
class File {
    constructor(path) { this.fsName = path; }
    get name() { return this.fsName.split("/").pop(); }
    get length() { return files.get(this.fsName)?.length; }
    get exists() { return files.has(this.fsName); }
    open(mode) { if(mode==="w") this.write(""); return this.exists; }
    close() { return true; }
    read() { return files.get(this.fsName); }
    readln() { return this.read().split("\n")[0]; }
    write(s) { files.set(this.fsName,s); return true; }
    remove() { return files.delete(this.fsName); }
    rename(name) {
        const data = this.read();
        this.remove();
        this.fsName = this.fsName.replace(/[^/]+$/,name);
        return this.write(data);
    }
}
class Folder {
    constructor(path) { this.path=path.replace(/\/?$/, "/"); this.name=this.path.split("/").at(-2); }
    get exists() { return dirs.includes(this.path); }
    create() { dirs.push(this.path); return true; }
    getFiles(filter) {
        if (filter==="NL*") return dirs.slice(1).map(d=>new Folder(d));
        return [...files.keys()].filter(p=>p.startsWith(this.path)&&p.endsWith(".done")).map(p=>new File(p));
    }
}
function collection(items) {
    return Object.defineProperty(items, "numItems", {get:()=>items.length});
}
const clip = (a,b,trim,name) => ({
    name, mediaType:"Video", start:{seconds:a},end:{seconds:b},inPoint:{seconds:trim},
    isSelected:()=>true,isSpeedReversed:()=>false,getSpeed:()=>1,isAdjustmentLayer:()=>false,
    projectItem:{isSequence:()=>false,isOffline:()=>false,getMediaPath:()=>"E:\\✳ İlk çekim.mp4"}
});
const first=clip(10,15,3,"base"), upper=clip(12,17,4,"overlay");
const tracks=[{clips:collection([first])},{clips:collection([upper])}];
tracks.numTracks=2;
// No Premiere API calls beyond the final selected cut, even with many later tracks.
tracks[1].clips.push({isSelected(){throw Error("scanned unrelated cuts");}});
tracks.push({get clips(){throw Error("scanned unrelated tracks");}});
tracks.numTracks=3;
const bin={name:"NuxLink",type:2,children:collection([])};
const p={path:"C:\\İş.prproj",rootItem:{children:collection([bin])},
    activeSequence:{getSelection:()=>[first,upper],videoTracks:tracks,timebase:"8475667200",frameSizeHorizontal:1920,frameSizeVertical:1080,name:"Edit"},
    importFiles(paths, quiet, target) {
        assert.equal(target,bin);
        bin.children.push({getMediaPath:()=>paths[0],canChangeMediaPath:()=>true,
            changeMediaPath(path,override) {assert.equal(override,false); paths[0]=path; return true;}});
        return true;
    }};
const pr={File,Folder,app:{project:p},ProjectItemType:{BIN:2}};
// ExtendScript on Wine can read JSX literals in the Windows ANSI code page.
vm.runInNewContext(fs.readFileSync("nuxlink/panel/premiere.jsx","latin1"),pr);
first.getSpeed=()=>2;
assert.match(pr.NuxLink.send(),/normal-speed/);
first.getSpeed=()=>1;
assert.match(pr.NuxLink.send(),/^2 clip/);
const folder=dirs[1], name="v1700000000000.avi";
assert.equal(pr.NuxLink.sync(),"idle");
const aePath=process.env.NUXLINK_AE_SCRIPT || "../NuxFX/nuxlink/NuxLink.jsx";
if(fs.existsSync(aePath)){
    const controls=[], layers=[], comps=[];
    class Panel {}
    class Window {
        constructor(){ this.layout={layout(){}}; }
        show(){}
        add(type,undef,text){
            const c={type,text,items:[],add(t,label){const item={label};this.items.push(item);return item;},
                removeAll(){this.items=[];},set selection(i){this.selected=this.items[i]||{index:i};},
                get selection(){return this.selected;}};
            controls.push(c);
            return c;
        }
    }
    class CompItem {
        constructor(title,w,h,aspect,duration,fps){
            Object.assign(this,{name:title,width:w,height:h,duration,frameRate:fps});
            this.layers={add(){const layer={hasAudio:true};layers.unshift(layer);return layer;}};
        }
        openInViewer(){aeProject.activeItem=this;}
    }
    const output={templates:["Lossless"],applyTemplate(){}};
    const rqItem={outputModule:()=>output,status:0};
    const aeProject={numItems:0,item:n=>comps[n-1],items:{addFolder(){},addComp(...args){
        comps.push(new CompItem(...args));aeProject.numItems++;return comps.at(-1);}},
        importFile(opts){assert.equal(opts.file.fsName,source);return {};},
        renderQueue:{numItems:0,items:{add:()=>rqItem},render(){output.file.write("render");rqItem.status=1;}}};
    const ae={File,Folder,Window,Panel,CompItem,ImportOptions:class{constructor(f){this.file=f;}canImportAs(){return false;}},
        ImportAsType:{FOOTAGE:1},app:{project:aeProject,beginUndoGroup(){},endUndoGroup(){}},
        $:{global:{}},RQItemStatus:{DONE:1,QUEUED:2,RENDERING:3,WILL_CONTINUE:4}};
    vm.runInNewContext(fs.readFileSync(aePath,"utf8"),ae);
    controls[2].onClick();
    assert.equal(layers.length,2,controls.at(-1).text);
    assert.deepEqual(layers.map(l=>[l.name,l.startTime,l.inPoint,l.outPoint,l.audioEnabled]),
        [["overlay",-2,2,7,false],["base",-3,0,5,false]]);
    assert.equal(comps[0].duration,7);
    assert.ok(Math.abs(comps[0].frameRate-29.97)<0.001);
    controls[2].onClick();
    assert.equal(comps.length,1);
    controls[4].onClick();
    assert.match(controls.at(-1).text,/Ready in Premiere/);
    console.log("NuxFX companion: layer order, trims, timing, reuse and render passed");
    // Live link: the queue is taken once, an untitled project lands next to the Premiere project, names stay unique.
    {
        let tick;
        Object.assign(ae.app,{scheduleTask(code,ms,again){assert.ok(again);tick=()=>ae.$.global.nuxLinkTick();return 1;}});
        aeProject.revision=1;
        aeProject.save=function(file){if(file){this.file=file;files.set(file.fsName,"aep");}};
        controls.length=0;
        vm.runInNewContext(fs.readFileSync(aePath,"utf8"),ae);
        const live=n=>{const job=root+"NL180000000000"+n+"-1/";dirs.push(job);
            files.set(job+"request.tsv",files.get(folder+"request.tsv"));
            files.set(job+"live.tsv",encodeURIComponent("Z:/ev/İş %1.prproj"));return job;};
        const one=live(1),two=live(2),count=comps.length;
        files.set("Z:/ev/İş %251 NuxLink.aep","another project");
        files.set(root+"link.txt","NL1800000000001-1\nNL9-9\nNL1800000000002-1");
        tick();
        assert.equal(controls.at(-1).text,"Live in Premiere \u00b7 Edit 3");
        assert.equal(files.has(root+"link.txt"),false);
        assert.equal(aeProject.file.fsName,"Z:/ev/İş %251 NuxLink 2.aep");
        assert.equal(files.get("Z:/ev/İş %251 NuxLink.aep"),"another project");
        assert.deepEqual([one,two].map(j=>files.get(j+"comp.tsv").split("\t")[1]),["Edit%202","Edit%203"]);
        tick();
        assert.equal(comps.length,count+2);
        assert.equal(files.has(root+"edited.txt"),false);
        aeProject.revision++;tick();
        assert.match(files.get(root+"edited.txt"),/^Z%3A.*\.aep\t2$/);
        // With the panel closed its text cannot be set. The task still has to finish without an error.
        Object.defineProperty(controls.at(-1),"text",{set(){throw Error("Object is invalid");}});
        const three=live(3);
        files.set(root+"link.txt","NL1700000000000-404\nNL1800000000003-1");
        tick();
        assert.equal(files.get(three+"comp.tsv").split("\t")[1],"Edit%204");
        // A scene: one composition for each sequence, with speed, direction, keys, effects, crops and transitions.
        delete ae.app.project.file;
        const node=name=>{
            const kids=new Map(),list=[];
            const it={name,keys:[],get numKeys(){return this.keys.length;},keyTime(i){return this.keys[i-1][0];},removeKey(i){this.keys.splice(i-1,1);},
                property(k){if(typeof k==="number"&&list.length)return list[k-1];if(!kids.has(k))kids.set(k,node(String(k)));return kids.get(k);},
                addProperty(m){const n=node(m);n.match=m;n.property(1);list.push(n);return n;},
                get numProperties(){return list.length||kids.size;},canAddProperty:m=>m!=="ADBE Only Premiere",
                setValue(v){this.value=v;},setValuesAtTimes(t,v){this.keys=t.map((x,i)=>[x,v[i]]);},
                setInterpolationTypeAtKey(i,a,b){this.keys[i-1][2]=b;},setSpatialTangentsAtKey(){},list};
            return it;
        };
        Object.assign(ae,{PropertyValueType:{OneD:1,COLOR:2,TwoD_SPATIAL:3,ThreeD_SPATIAL:4},KeyframeInterpolationType:{LINEAR:"L",HOLD:"H"},
            BlendingMode:{MULTIPLY:"multiply"}});
        const built=[],usual={...aeProject.items},importUsual=aeProject.importFile;let trash=0;
        aeProject.items.addFolder=()=>({remove(){trash++;}});
        aeProject.items.addComp=(...args)=>{
            const c=new CompItem(...args);c.layers={add(item){const l=Object.assign(node("layer"),{source:item,width:item.width,height:item.height,hasAudio:true});
                c.list.push(l);return l;},addSolid(){return this.add({width:1280,height:720});}};
            c.list=[];c.frameDuration=1/c.frameRate;built.push(c);comps.push(c);aeProject.numItems++;return c;};
        aeProject.importFile=()=>({width:1920,height:1080,duration:10,frameDuration:.04,mainSource:{isStill:false}});
        const scene=[["NUX2"],["S",1,"Nest",640,360,25,2],["L",encodeURIComponent(source),0,2,0,2,0,0,"in"],["S",0,"Ma%20in",1280,720,25,8],
            ["L",encodeURIComponent(source),0,4,1,9,1,1,"back"],["T","out","pair",3.5,4.5,"ADBE Cross Dissolve","Cross%20Dissolve"],
            ["F","AE.ADBE%20Only%20Premiere","Ultra%20Key"],["F","AE.ADBE%20Horizontal%20Flip","Flip"],
            ["F","AE.ADBE%20Motion","Motion"],["V",0,"Position","p",.25,.5],["V",1,"Scale","n",50],["V",2,"W","n",70],["V",3,"U","b",0],
            ["V",4,"Rotation","n",10],["V",5,"Anchor","p",.5,1],["V",7,"Crop%20Left","n",20],
            ["F","AE.ADBE%20Opacity","Opacity"],["V",0,"Opacity","n",100],["K",3,"H","n",100],["K",5,"L","n",40],["V",1,"Blend","n",17],
            ["L","%401",4,8,0,4,0,0,"nest"],["T","in","pair",3.5,4.5,"ADBE Cross Dissolve","Cross%20Dissolve"],
            ["F","AE.ADBE%20Motion","Motion"],["V",0,"P","p",.5,.5],["V",1,"S","n",100],["V",2,"W","n",100],["V",3,"U","b",1],["V",4,"R","n",0],["V",5,"A","p",.5,.5]
        ].map(r=>r.join("\t")).join("\n");
        const four=live(4);
        files.set(four+"scene.tsv",scene);
        files.set(root+"link.txt","NL1800000000004-1");
        tick();
        const [,made,left]=files.get(four+"comp.tsv").split("\t").map(decodeURIComponent);
        assert.deepEqual([made,left,built.length],["Ma in","Ultra Key",2]);
        const plain=x=>JSON.parse(JSON.stringify(x)),near=(a,b)=>plain(a).flat(9).forEach((x,i)=>typeof x==="number"?assert.ok(Math.abs(x-b.flat(9)[i])<1e-6,JSON.stringify(a)):assert.equal(x,b.flat(9)[i]));
        const [back,nest]=built[1].list,move=back.property("ADBE Transform Group");
        assert.equal(nest.source,built[0]);
        // Reversed at double speed: from the end of the file backwards, half a second longer for the dissolve.
        near(back.property("ADBE Time Remapping").keys,[[0,8.96,"L"],[4.46,.04,"L"]]);
        assert.deepEqual([back.inPoint,back.outPoint,nest.inPoint,back.audioEnabled],[0,4.5,3.5,false]);
        near([move.property("ADBE Position").value,move.property("ADBE Anchor Point").value,move.property("ADBE Scale").value],[[320,360],[960,1080],[70*2/3,50*2/3]]);
        // The key at 5 s of the source comes first when it runs backwards, then the held 100 at once.
        near(move.property("ADBE Opacity").keys,[[1.98,40,"H"],[1.985,100,"H"],[2.98,100,"L"]]);
        assert.equal(back.blendingMode,"multiply");
        const parade=back.property("ADBE Effect Parade").list;
        assert.deepEqual(parade.map(e=>e.match),["ADBE Geometry2","ADBE Linear Wipe"]);
        assert.deepEqual([parade[1].property(1).value,parade[1].property(2).value],[20,90]);
        near(nest.property("ADBE Transform Group").property("ADBE Opacity").keys,[[3.5,0,"L"],[4.5,100,"L"]]);
        // A scene that fails leaves nothing behind and tells Premiere why.
        const five=live(5);
        files.set(five+"scene.tsv",scene.replace("%401","%407"));
        files.set(root+"link.txt","NL1800000000005-1");
        tick();
        assert.deepEqual([files.get(five+"error.txt"),files.has(five+"comp.tsv"),trash],["Incomplete%20scene.",false,1]);
        Object.assign(aeProject.items,usual);
        aeProject.importFile=importUsual;
        // From the Startup folder there is no window, and a hidden After Effects without the launcher's mark takes no job.
        for(const mark of ["1",null]){
            let tasks=0,mode=mark;
            const quiet={...ae,Window:class{constructor(){throw Error("window at startup");}},app:{...ae.app,scheduleTask(){tasks++;return 1;}},
                $:{global:{},fileName:"/c/After Effects/Scripts/Startup/NuxLink.jsx",getenv:()=>mode,setenv(n,v){mode=v;}}};
            vm.runInNewContext(fs.readFileSync(aePath,"utf8"),quiet);
            assert.deepEqual([tasks,mode],mark?[1,""]:[0,null]);
        }
        console.log("Live link in After Effects: scenes, failures and the silent start passed");
        console.log("Live link in After Effects: queue, project file, names and change signal passed");
        delete ae.app.scheduleTask;
    }
    // An older ScriptUI palette lacks optional viewer and import methods.
    {
        delete ae.Panel;
        delete ae.ImportAsType;
        delete CompItem.prototype.openInViewer;
        delete ae.ImportOptions.prototype.canImportAs;
        controls.length=layers.length=comps.length=aeProject.numItems=0;
        vm.runInNewContext(fs.readFileSync(aePath,"latin1"),ae);
        controls[2].onClick();
        assert.equal(layers.length,2,controls.at(-1).text);
        controls[2].onClick();
        assert.equal(comps.length,1);
        assert.match(controls.at(-1).text,/Project panel/);
    }
} else {
    files.set(folder+name,"render");
    files.set(folder+name+".done","6");
}
p.path="C:\\Other.prproj";
assert.equal(pr.NuxLink.sync(),"idle");
p.path="C:\\İş.prproj";
assert.match(pr.NuxLink.sync(),/^Imported Edit · NL/);
assert.equal(pr.NuxLink.sync(),"idle");
const next=folder+"v9999999999999.avi";
files.set(next,"half");
files.set(next+".done","8");
assert.equal(pr.NuxLink.sync(),"idle");
files.set(next,"complete");
assert.match(pr.NuxLink.sync(),/^Updated Edit · NL/);
assert.equal(bin.children.length,1);
assert.equal(bin.children[0].getMediaPath(),next);
assert.equal(files.get(source),"original");
console.log("NuxLink: project isolation, partial render and relink passed");

// One selected video plus linked audio must not cross into other tracks.
p.activeSequence.getSelection=()=>[first,{mediaType:"Audio"}];
p.activeSequence.videoTracks=new Proxy({numTracks:1000},{
    get(){throw Error("scanned a track for one selected video");}
});
assert.match(pr.NuxLink.send(),/^1 clip/);

// Distant cuts, reversed selection order, equal starts on different tracks.
let reads = 0;
const tail = clip(9999,10000,0,"tail"), early = clip(2,3,0,"early"), top = clip(2,3,0,"top");
function largeTrack(chosen) {
    return {clips:new Proxy({numItems:10000}, {get(t,k) {
        if (k === "numItems") return t[k];
        reads++;
        return chosen[k] || {start:{seconds:Number(k)},isSelected:()=>false};
    }})};
}
const large = [largeTrack({2:early,9999:tail}), largeTrack({2:top})];
large.numTracks=2;
p.activeSequence.videoTracks=large;
p.activeSequence.getSelection=()=>[top,tail,early];
assert.match(pr.NuxLink.send(),/^3 clip/);
const sent=files.get(dirs[dirs.length-1]+"request.tsv").trim().split("\n").slice(1);
assert.deepEqual(sent.map(s=>s.split("\t")[4]),["early","tail","top"]);
assert.ok(reads < 80, reads);
console.log("NuxLink: 20,000 cuts, "+reads+" track item reads");

// Hundreds of completed jobs should cost one bin traversal, not one per job.
let mediaReads=0;
const jobCount=500;
for(let n=0;n<jobCount;n++){
    const job=root+"NL1700000000000-"+n+"/";
    const render=job+"v1700000000000.avi";
    dirs.push(job);
    files.set(job+"request.tsv",files.get(folder+"request.tsv"));
    files.set(render,"ok");
    files.set(render+".done","2");
    bin.children.push({getMediaPath(){mediaReads++;return render;}});
}
assert.equal(pr.NuxLink.sync(),"idle");
assert.equal(mediaReads,jobCount);
console.log("NuxLink: 500 linked renders, 500 media path reads");

// Legacy host: per-item selection, tick-only times, no speed or relink APIs.
const ticks = seconds => ({ticks:String(254016000000 * seconds)});
const legacy = (start,end,name) => ({
    name, start:ticks(start), end:ticks(end), inPoint:ticks(3), outPoint:ticks(3+end-start),
    isSelected:()=>true, projectItem:{getMediaPath:()=>"E:\\✳ İlk çekim.mp4"}
});
const low=legacy(10,15,"low"), high=legacy(12,17,"high"), muted=legacy(11,12,"muted");
muted.disabled=true;
const oldTracks=[{clips:collection([low,muted])},{clips:collection([high])}];
oldTracks.numTracks=2;
const old=p.activeSequence={name:"CC",videoTracks:oldTracks,
    getSettings:()=>({videoFrameWidth:1280,videoFrameHeight:720,videoFrameRate:ticks(1/25)})};
assert.match(pr.NuxLink.send(),/^2 clip/);
const oldRows=files.get(dirs.at(-1)+"request.tsv").split("\n").map(line=>line.split("\t"));
assert.deepEqual(oldRows[0].slice(3),["1280","720","25","10","17"]);
assert.deepEqual(oldRows.slice(1).map(row=>row.slice(1)),[["10","15","3","low"],["12","17","3","high"]]);
low.outPoint=ticks(10);
assert.match(pr.NuxLink.send(),/normal-speed/);
low.outPoint=ticks(8);
delete low.isSelected;
delete high.isSelected;
old.getPlayerPosition=()=>ticks(15);
const before=dirs.length;
pr.confirm=()=>false;
assert.match(pr.NuxLink.send(),/No clips sent/);
assert.equal(dirs.length,before);
pr.confirm=()=>true;
assert.match(pr.NuxLink.send(),/^1 clip/);
assert.match(files.get(dirs.at(-1)+"request.tsv"),/\thigh$/);
low.nodeId="low"; high.nodeId="high";
low.mediaType=high.mediaType="Video";
old.getSelection=()=>[high,low];
assert.match(pr.NuxLink.send(),/^2 clip/);
assert.match(files.get(dirs.at(-1)+"request.tsv"),/\tlow\n.*\thigh$/);
old.getSelection=()=>[];
assert.match(pr.NuxLink.send(),/Select video/);

const oldPath=dirs.at(-1)+"v1700000000000.avi";
bin.children.push({getMediaPath:()=>oldPath});
const replacement=dirs.at(-1)+"v1700000000001.avi";
files.set(replacement,"video");
files.set(replacement+".done","5");
const savedImport=p.importFiles;
p.importFiles=(...args)=>{ savedImport(...args); }; // successful legacy void return
assert.match(pr.NuxLink.sync(),/manually/);
const afterImport=bin.children.length;
assert.equal(pr.NuxLink.sync(),"idle");
assert.equal(bin.children.length,afterImport);
console.log("Legacy selection, playhead consent, timing, layer order and manual replacement passed");

// Live link in Premiere: the composition goes right above the clips, under titles, and the clips are turned off.
{
    const spot=(id,start,end)=>({nodeId:id,name:id,mediaType:"Video",start:{seconds:start},end:{seconds:end},inPoint:{seconds:0},
        getSpeed:()=>1,components:collection([]),projectItem:{getMediaPath:()=>"E:\\a.mp4"}});
    const track=items=>({clips:collection(items),overwriteClip(item,at){this.clips.push({nodeId:"new",item,at});}});
    const row=()=>collection([]);
    const setup=above=>{
        const base=spot("base",1,5),tracks=[track([base]),...above];
        Object.defineProperty(tracks,"numTracks",{get:()=>tracks.length});
        p.activeSequence={name:"Live",sequenceID:"s1",frameSizeHorizontal:1920,frameSizeVertical:1080,timebase:"8475667200",
            videoTracks:tracks,getSelection:()=>[base]};
        pr.app.enableQE=()=>false;
        pr.qe={project:{getActiveSequence:()=>({addTracks(n,at,...rest){assert.deepEqual([n,...rest],[1,0,0,0]);tracks.splice(at,0,track([]));}})}};
        return {base,tracks};
    };
    const aep="Z:\\ev\\İş NuxLink.aep",box={name:"NuxLink",type:2,children:row()};
    let refreshed=0,known=true;
    p.path="E:\\İş.prproj";
    p.rootItem.children=collection([box]);
    p.importAEComps=(path,names,target)=>{
        assert.deepEqual([path,names[0],target],[aep,"Live",box]);
        if(known)box.children.push({nodeId:"i"+box.children.length,type:1,getMediaPath:()=>aep,refreshMedia(){refreshed++;}});
        return true;
    };
    const go=()=>{
        const id=pr.NuxLink.link().slice(5);
        assert.ok(files.get(root+"link.txt").endsWith(id));
        assert.equal(decodeURIComponent(files.get(root+id+"/live.tsv")),"Z:/media/SERT DISK/İş.prproj");
        files.set(root+id+"/comp.tsv",encodeURIComponent(aep)+"\tLive");
        return pr.NuxLink.place(id);
    };
    let t=setup([track([spot("later",5,9)])]);
    assert.match(go(),/^Linked Live\. Changes/);
    assert.deepEqual([t.tracks.length,t.tracks[1].clips.at(-1).at,t.base.disabled],[2,1,true]);
    t=setup([track([spot("title",0,9)])]);
    assert.match(go(),/^Linked Live\. Changes/);
    assert.deepEqual([t.tracks.length,t.tracks[1].clips[0].nodeId,t.tracks[2].clips[0].nodeId],[3,"new","title"]);
    // Another sequence was opened in the meantime: nothing on either timeline changes.
    t=setup([]);
    const id=pr.NuxLink.link().slice(5);
    files.set(root+id+"/comp.tsv",encodeURIComponent(aep)+"\tLive");
    p.activeSequence={...p.activeSequence,sequenceID:"s2"};
    assert.match(pr.NuxLink.place(id),/from the NuxLink bin/);
    assert.deepEqual([t.tracks.length,t.base.disabled],[1,undefined]);
    assert.equal(pr.NuxLink.refresh(encodeURIComponent(aep)),"idle");
    assert.equal(refreshed,3);
    assert.equal(pr.NuxLink.refresh(encodeURIComponent("Z:\\other.aep")),"idle");
    assert.equal(refreshed,3);
    box.children[1].refreshMedia=()=>{throw Error("deleted");};
    assert.equal(pr.NuxLink.refresh(encodeURIComponent(aep)),"idle");
    assert.equal(refreshed,5);
    t=setup([]);known=false;
    assert.match(go(),/^Error: Premiere could not link/);
    assert.equal(t.base.disabled,undefined);
    // The look of the clips travels as data: speed, direction, keys with holds, transitions, nested sequences, effects.
    pr.Time=class{};
    const prop=(displayName,value,keys)=>({displayName,isTimeVarying:()=>!!keys,getValue:()=>value,
        getColorValue(){throw Error("no color");},getKeys:()=>keys.map(k=>({seconds:k[0]})),
        getValueAtKey:t=>keys.find(k=>k[0]===t.seconds)[1],
        getValueAtTime(t){const i=keys.findLastIndex(k=>k[0]<=t.seconds),a=keys[i],b=keys[i+1];if(!b||a[2]==="hold")return a[1];
            const f=(t.seconds-a[0])/(b[0]-a[0]);return a[1]+(b[1]-a[1])*(a[2]==="ease"?f*f:f);}});
    const inner={name:"In ner",sequenceID:"s9",frameSizeHorizontal:640,frameSizeVertical:360,timebase:"10160640000",end:"508032000000",
        projectItem:{nodeId:"n9"},videoTracks:[track([spot("deep",0,2)]),{...track([spot("off",0,2)]),isMuted:()=>true}]};
    inner.videoTracks.numTracks=2;
    p.sequences=[inner];p.sequences.numSequences=1;
    t=setup([]);known=true;
    Object.assign(t.base,{inPoint:{seconds:2},outPoint:{seconds:6},getSpeed:()=>2,isSpeedReversed:()=>1,components:collection([
        {matchName:"AE.ADBE Opacity",displayName:"Opacity",properties:collection([
            prop("Opacity",100,[[4,100,"hold"],[5,40,"line"],[6,80,"ease"],[6.125,90]]),prop("Data","\ufffe")])},
        {matchName:"AE.Last",displayName:"Last",properties:collection([])},{matchName:"AE.First",displayName:"Fir st",
            properties:collection([prop("Centre",[0.5,0.25]),prop("On",true),{...prop("Tint",7),getColorValue:()=>[255,255,0,51]}])}])});
    const nest={...spot("nest",5,7),outPoint:{seconds:2},projectItem:{isSequence:()=>true,nodeId:"n9",name:"In ner"}};
    t.tracks[0].clips.push(nest);
    t.tracks[0].transitions=collection([{start:{seconds:4.5},end:{seconds:5.5},matchName:"ADBE Cross Dissolve",name:"Cross Dissolve"}]);
    p.activeSequence.getSelection=()=>[t.base,nest];
    const sceneOf=()=>files.get(root+pr.NuxLink.link().slice(5)+"/scene.tsv").split("\n");
    const rows=sceneOf(),media=encodeURIComponent("Z:/media/SERT DISK/a.mp4");
    assert.deepEqual([rows[0],rows[1]],["NUX2","S\t1\tIn%20ner\t640\t360\t25\t2"]);
    assert.equal(rows[2],"L\t"+media+"\t0\t2\t0\t2\t0\t0\tdeep");
    assert.equal(rows[3].split("\t")[2],"Live","a muted track was sent");
    assert.equal(rows[4],"L\t"+media+"\t0\t4\t4\t12\t1\t0\tbase");
    assert.equal(rows[5],"T\tout\tpair\t3.5\t4.5\tADBE%20Cross%20Dissolve\tCross%20Dissolve");
    assert.deepEqual(rows.slice(6,11),["F\tAE.First\tFir%20st","V\t0\tCentre\tp\t0.5\t0.25","V\t1\tOn\tb\t1","V\t2\tTint\tc\t1\t0\t0.2",
        "F\tAE.Last\tLast"]);
    const keys=rows.filter(r=>r[0]==="K");
    assert.deepEqual(keys.slice(0,3),["K\t4\tH\tn\t100","K\t5\tL\tn\t40","K\t6\tL\tn\t80"]);
    assert.equal(keys.length,5,"eased keys are sampled once per source frame: "+keys);
    assert.match(rows.find(r=>r.startsWith("L\t%401")),/^L\t%401\t4\t6\t0\t2\t0\t0\tnest$/);
    assert.match(files.get(dirs.at(-1)+"request.tsv"),/^[^\n]*$/,"only plain clips belong into the old list");
    t.base.outPoint.seconds=9;
    assert.match(pr.NuxLink.link(),/Time remapping/);
    // A film from Blender is placed once and later ones only replace its file.
    t=setup([]);
    const sentId=/NL\d+-\d+/.exec(pr.NuxLink.send())[0],film=root+sentId+"/v1800000000000.mp4";
    assert.equal(pr.NuxLink.film(sentId),"idle");
    pr.NuxLink.film("x");
    t=setup([]);
    const nextId=/NL\d+-\d+/.exec(pr.NuxLink.send())[0],movie=n=>{const f=root+nextId+"/v180000000000"+n+".mp4";files.set(f,"film");files.set(f+".done","4");return f;};
    movie(1);
    p.importFiles=(names,a,target)=>{let path=names[0];target.children.push({nodeId:"film",type:1,getMediaPath:()=>path,
        changeMediaPath(n){path=n;}});return true;};
    assert.match(pr.NuxLink.film(nextId),/^Blender is live/);
    assert.deepEqual([t.tracks.length,t.tracks[1].clips.length,t.base.disabled],[2,1,true]);
    movie(2);
    assert.match(pr.NuxLink.film(nextId),/^Updated/);
    assert.deepEqual([t.tracks.length,t.tracks[1].clips.length],[2,1]);
    assert.match(box.children.at(-1).getMediaPath(),/v1800000000002\.mp4$/);
    assert.equal(pr.NuxLink.film(nextId),"idle");
    assert.ok(film);
    console.log("Live link in Premiere: looks, speed, nested sequences, transitions and Blender films passed");
    console.log("Live link in Premiere: placement under titles, new track, bin fallback and refresh passed");
}
