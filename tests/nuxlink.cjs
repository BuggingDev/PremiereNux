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
