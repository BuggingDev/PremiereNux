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
    function seconds(time) {
        if (!time) throw Error("Missing timeline timing.");
        return time.seconds !== undefined ? Number(time.seconds) : Number(time.ticks) / 254016000000;
    }
    function format(seq) {
        var width = Number(seq.frameSizeHorizontal), height = Number(seq.frameSizeVertical);
        var fps = 254016000000 / Number(seq.timebase);
        if ((!width || !height || !isFinite(fps) || !fps) && seq.getSettings) {
            var settings = seq.getSettings();
            width = width || Number(settings.videoFrameWidth);
            height = height || Number(settings.videoFrameHeight);
            if (!isFinite(fps) || !fps) fps = 1 / seconds(settings.videoFrameRate);
        }
        if (!(width >= 4 && width <= 30000 && height >= 4 && height <= 30000 && fps >= 1 && fps <= 99))
            throw Error("Unsupported or missing sequence dimensions or frame rate.");
        return {width:width, height:height, fps:fps};
    }
    // Track clips are chronological. For sparse selections, find the first
    // possible clip at each selected time without asking every cut for its state.
    function candidates(track, size, chosen) {
        if (size < 64 || !chosen.length || chosen.length * 16 >= size) return null;
        var times = [], hits = [], i, start, lo = 0, hi, mid, at;
        try {
            for (i = 0; i < chosen.length; i++) {
                start = seconds(chosen[i].start);
                if (!isFinite(start)) return null;
                times.push(start);
            }
            times.sort(function (a, b) { return a - b; });
            for (i = 0; i < times.length && lo < size; i++) {
                if (i && times[i] === times[i - 1]) continue;
                hi = size;
                while (lo < hi) {
                    mid = Math.floor((lo + hi) / 2);
                    at = seconds(track[mid].start);
                    if (!isFinite(at)) return null;
                    if (at < times[i]) lo = mid + 1;
                    else hi = mid;
                }
                while (lo < size && seconds(track[lo].start) === times[i]) hits.push(track[lo++]);
            }
        } catch (e) {
            // Older hosts can expose timing only on some track items.
            return null;
        }
        return hits;
    }
    function selection(seq) {
        var picked = seq.getSelection ? seq.getSelection() : null;
        var chosen = [], byId = {}, ordered = [], i, c;
        if (picked) {
            for (i = 0; i < picked.length; i++) {
                c = picked[i];
                if (!c.mediaType) {
                    // Track membership identifies video in older host objects.
                    picked = null;
                    break;
                }
                if (c.mediaType === "Video" && !c.disabled) chosen.push(c);
            }
            // A single video selection needs no scan across thousands of unrelated cuts.
            if (picked && chosen.length <= 1) return chosen;
            if (picked && !chosen[0].isSelected) {
                for (i = 0; i < chosen.length; i++) {
                    var node = chosen[i].nodeId;
                    if (node !== undefined) byId["#" + node] = true;
                }
            }
        }
        // Earlier hosts expose selection only on individual track items.
        // Iterate bottom to top so AE can prepend each successive layer.
        var tracks = seq.videoTracks, count = tracks.numTracks, playhead = null;
        for (var t = 0; t < count; t++) {
            var track = tracks[t].clips, size = track.numItems;
            var hits = picked && candidates(track, size, chosen);
            if (hits) {
                track = hits;
                size = hits.length;
            }
            for (i = 0; i < size; i++) {
                c = track[i];
                if (c.isSelected) {
                    if (!c.isSelected()) continue;
                } else if (picked) {
                    if (c.nodeId === undefined || !byId["#" + c.nodeId]) continue;
                } else {
                    // Never silently send the entire sequence on a host without selection APIs.
                    if (playhead === null) {
                        if (!seq.getPlayerPosition || typeof confirm === "undefined" ||
                            !confirm("This Premiere cannot read selections. Send all enabled video clips under the playhead instead?"))
                            throw Error("Selection unavailable. No clips sent.");
                        playhead = seconds(seq.getPlayerPosition());
                    }
                    if (!(seconds(c.start) <= playhead && playhead < seconds(c.end))) continue;
                }
                if (c.disabled) continue;
                ordered.push(c);
                if (picked && ordered.length === chosen.length) return ordered;
            }
        }
        if (picked) throw Error("Selection changed. Select the clips again.");
        return ordered;
    }
    function send() {
        var owner = project(), seq = app.project.activeSequence;
        if (!seq) throw Error("Open a sequence first.");
        var selected = selection(seq);
        if (!selected.length) throw Error("Select video clips in the timeline.");
        var spec = format(seq), map = drives(), clips = [], start = Infinity, end = 0;
        for (var i = 0; i < selected.length; i++) {
            var c = selected[i], item = c.projectItem;
            var a = seconds(c.start), b = seconds(c.end), trim = seconds(c.inPoint);
            if (!(a >= 0 && b > a && isFinite(b) && trim >= 0 && isFinite(trim)))
                throw Error("Invalid timing for " + c.name);
            var speed = c.getSpeed ? Number(c.getSpeed()) : null;
            var normal = speed === null ?
                c.outPoint && Math.abs(seconds(c.outPoint) - trim - (b - a)) < 0.5 / spec.fps :
                Math.abs(speed - 1) <= 0.00001;
            if (!item || !item.getMediaPath || (item.isSequence && item.isSequence()) ||
                (item.isOffline && item.isOffline()) || (c.isAdjustmentLayer && c.isAdjustmentLayer()) ||
                (c.isSpeedReversed && c.isSpeedReversed()) || !normal)
                throw Error("Select online, normal-speed video files only. Check " + c.name);
            var path = source(item.getMediaPath(), map);
            clips.push([encodeURIComponent(path), a, b, trim, encodeURIComponent(c.name)]);
            start = Math.min(start, a);
            end = Math.max(end, b);
        }
        var id = "NL" + new Date().getTime() + "-" + Math.floor(Math.random() * 1000000);
        var lines = [["NUX1", owner, encodeURIComponent(seq.name), spec.width,
                      spec.height, spec.fps, start, end].join("\t")];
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
        var binType = typeof ProjectItemType === "undefined" ? 2 : ProjectItemType.BIN;
        for (i = 0; i < size; i++) {
            if (items[i].type === binType && items[i].name === "NuxLink") {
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
            if (item.type === binType) continue;
            var path = String(item.getMediaPath()).replace(/\\/g, "/");
            var match = /^C:\/NuxLink\/(NL\d{13}-\d+)\/v\d{13}\.(avi|mp4)$/i.exec(path);
            if (match) {
                var id = match[1].toUpperCase(), previous = state.links[id];
                // A legacy host may have imported each version as a separate item.
                if (!previous || previous.path < path.toLowerCase())
                    state.links[id] = {item:item, path:path.toLowerCase()};
            }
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
        if (linked && linked.path === file.fsName.replace(/\\/g, "/").toLowerCase()) return "";
        if (linked && linked.item.changeMediaPath) {
            if (linked.item.canChangeMediaPath && !linked.item.canChangeMediaPath())
                throw Error("Cannot refresh " + title);
            // Premiere 27 can relink successfully without returning numeric zero.
            linked.item.changeMediaPath(file.fsName, false);
            if (String(linked.item.getMediaPath()).replace(/\\/g, "/").toLowerCase() !==
                file.fsName.replace(/\\/g, "/").toLowerCase()) throw Error("Cannot refresh " + title);
            return "Updated " + title;
        }
        var before = bin.children.numItems;
        var ok = app.project.importFiles([file.fsName], true, bin, false);
        var imported = bin.children.numItems === before + 1 ? bin.children[before] : null;
        if (imported && imported.getMediaPath() === file.fsName) imported.name = title;
        else if (!ok) throw Error("Import failed for " + title);
        if (linked) return "Imported a new version of " + title + ". Replace the previous timeline clip manually.";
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
