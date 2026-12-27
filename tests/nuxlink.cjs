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
