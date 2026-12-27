// SPDX-License-Identifier: GPL-3.0-or-later
// Exchange only data. Neither host evaluates code from the other project.
var NuxLink = (function () {
    var root = "C:/NuxLink/", cache = {};

    function read(path, headerOnly) {
        var file = new File(path);
        file.encoding = "UTF-8";
        if (!file.exists || file.length > 4194304 || !file.open("r")) throw Error("Cannot read " + path);
        try { return (headerOnly ? file.readln() : file.read()).replace(/^\uFEFF/, "").replace(/\r/g, ""); }
        finally { file.close(); }
    }
    function project() {
        if (!app.project || !app.project.path) throw Error("Save your Premiere project first.");
        return encodeURIComponent(app.project.path);
    }
    function drives() {
        var map = {}, lines = read(root + "drives.tsv").split("\n");
        for (var i = 0; i < lines.length; i++) {
            var parts = lines[i].split("\t");
            if (parts.length === 2) map[parts[0]] = decodeURIComponent(parts[1]).replace(/\/$/, "");
        }
        return map;
    }
    function source(path, map) {
        var match = /^([A-Za-z]):\/(.+)$/.exec(path.replace(/\\/g, "/"));
        if (!match || typeof map[match[1].toUpperCase()] !== "string")
            throw Error("Unmapped drive or unsupported source. Run pairing again. " + path);
        return "Z:" + map[match[1].toUpperCase()] + "/" + match[2];
    }
    function send() {
        var owner = project(), seq = app.project.activeSequence;
        if (!seq) throw Error("Open a sequence first.");
        var map = drives(), clips = [], start = Infinity, end = 0;
        // Iterate bottom to top so AE can prepend each successive layer.
        var selected = seq.getSelection(), single = null, count = 0;
        for (var n = 0; n < selected.length; n++) {
            if (selected[n].mediaType === "Video" && !selected[n].disabled) {
                single = selected[n];
                count++;
            }
        }
        if (!count) throw Error("Select video clips in the timeline.");
        // A single video selection needs no scan across thousands of unrelated cuts.
        var tracks = seq.videoTracks, trackCount = count === 1 ? 1 : tracks.numTracks;
        for (var t = 0; t < trackCount && clips.length < count; t++) {
            var track = count === 1 ? null : tracks[t].clips;
            var size = track ? track.numItems : 1;
            for (var i = 0; i < size && clips.length < count; i++) {
                var c = track ? track[i] : single;
                if (track && (!c.isSelected() || c.disabled)) continue;
                if (!c.projectItem || c.projectItem.isSequence() || c.projectItem.isOffline() ||
                    c.isAdjustmentLayer() || c.isSpeedReversed() || Math.abs(c.getSpeed() - 1) > 0.00001)
                    throw Error("Select online, normal-speed video files only. Check " + c.name);
                var path = source(c.projectItem.getMediaPath(), map);
                var a = c.start.seconds, b = c.end.seconds;
                if (!(b > a)) throw Error("Invalid clip duration.");
                clips.push([encodeURIComponent(path), a, b, c.inPoint.seconds, encodeURIComponent(c.name)]);
                start = Math.min(start, a);
                end = Math.max(end, b);
            }
        }
        if (clips.length !== count) throw Error("Selection changed. Select the clips again.");
        var id = "NL" + new Date().getTime() + "-" + Math.floor(Math.random() * 1000000);
        var lines = [["NUX1", owner, encodeURIComponent(seq.name), seq.frameSizeHorizontal,
                      seq.frameSizeVertical, 254016000000 / Number(seq.timebase), start, end].join("\t")];
        for (var j = 0; j < clips.length; j++) lines.push(clips[j].join("\t"));
        var folder = new Folder(root + id);
        if (folder.exists || !folder.create()) throw Error("Cannot create NuxLink job.");
        var file = new File(root + id + "/request.tmp");
        file.encoding = "UTF-8";
        if (!file.open("w")) throw Error("Cannot write request.");
        var ok = file.write(lines.join("\n"));
        if (!file.close() || !ok || !file.rename("request.tsv")) throw Error("Could not publish request.");
        return clips.length + " clip(s) sent. Open NuxLink in After Effects.\n" + seq.name + " \u00b7 " + id;
    }
    // ProjectItem access crosses into Premiere. Read the bin once per sync.
    function indexBin(state) {
        var items = app.project.rootItem.children, i, size = items.numItems;
        for (i = 0; i < size; i++) {
            if (items[i].type === ProjectItemType.BIN && items[i].name === "NuxLink") {
                state.bin = items[i];
                break;
            }
        }
        if (!state.bin) state.bin = app.project.rootItem.createBin("NuxLink");
        if (!state.bin) throw Error("Cannot create NuxLink bin.");
        items = state.bin.children;
        size = items.numItems;
        for (i = 0; i < size; i++) {
            var item = items[i];
            if (item.type === ProjectItemType.BIN) continue;
            var path = String(item.getMediaPath()).replace(/\\/g, "/");
            var match = /^C:\/NuxLink\/(NL\d{13}-\d+)\/v\d{13}\.(avi|mp4)$/i.exec(path);
            if (match) state.links[match[1].toUpperCase()] = {item:item, path:path.toLowerCase()};
        }
    }
    function syncJob(id, owner, state) {
        var base = root + id + "/", dir = new Folder(base), request = base + "request.tsv";
        if (!cache[id]) {
            if (!new File(request).exists) return "";
            cache[id] = read(request, true).split("\t");
        }
        var header = cache[id];
        if (header[0] !== "NUX1" || header[1] !== owner) return "";
        var markers = dir.getFiles("*.done"), latest = "";
        for (var i = 0; i < markers.length; i++) {
            var name = markers[i].name;
            if (/^v\d{13}\.(avi|mp4)\.done$/.test(name) && name > latest) latest = name;
        }
        if (!latest) return "";
        var file = new File(base + latest.slice(0, -5));
        if (!file.exists || !file.length || Number(read(base + latest)) !== file.length) return "";
        if (!state.bin) indexBin(state);
        var title = decodeURIComponent(header[2]) + " \u00b7 " + id;
        var linked = state.links[id], bin = state.bin;
        if (linked) {
            if (linked.path === file.fsName.replace(/\\/g, "/").toLowerCase()) return "";
            if (!linked.item.canChangeMediaPath()) throw Error("Cannot refresh " + title);
            // Premiere 27 can relink successfully without returning numeric zero.
            linked.item.changeMediaPath(file.fsName, false);
            if (String(linked.item.getMediaPath()).replace(/\\/g, "/").toLowerCase() !==
                file.fsName.replace(/\\/g, "/").toLowerCase()) throw Error("Cannot refresh " + title);
            return "Updated " + title;
        }
        var before = bin.children.numItems;
        if (!app.project.importFiles([file.fsName], true, bin, false)) throw Error("Import failed for " + title);
        if (bin.children.numItems === before + 1) {
            var imported = bin.children[before];
            if (imported.getMediaPath() === file.fsName) imported.name = title;
        }
        return "Imported " + title + " at " + Number(header[6]).toFixed(3) + " s into the NuxLink bin.";
    }
    function sync() {
        var state = {bin:null, links:{}};
        var owner = project(), folders = new Folder(root).getFiles("NL*"), messages = [];
        for (var i = 0; i < folders.length; i++) {
            if (!/^NL\d{13}-\d+$/.test(folders[i].name)) continue;
            try {
                var message = syncJob(folders[i].name, owner, state);
                if (message) messages.push(message);
            } catch (e) { messages.unshift("Error: " + folders[i].name + " " + e.message); }
        }
        return messages.length ? messages.join("\n") : "idle";
    }
    function guarded(fn) {
        return function () { try { return fn(); } catch (e) { return "Error: " + e.message; } };
    }
    return {send: guarded(send), sync: guarded(sync)};
}());
