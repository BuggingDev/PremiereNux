// SPDX-License-Identifier: GPL-3.0-or-later
// Exchange only data. Neither host evaluates code from the other project.
var NuxLink = (function () {
    var root = "C:/NuxLink/", cache = {}, waiting = {}, linked = {};

    function read(path, headerOnly) {
        var file = new File(path);
        file.encoding = "UTF-8";
        if (!file.exists || file.length > 4194304 || !file.open("r")) throw Error("Cannot read " + path);
        try { return (headerOnly ? file.readln() : file.read()).replace(/^\uFEFF/, "").replace(/\r/g, ""); }
        finally { file.close(); }
    }
    function write(path, text) {
        var file = new File(path + ".tmp"), old = new File(path);
        file.encoding = "UTF-8";
        if (!file.open("w")) throw Error("Cannot write " + path);
        var ok = file.write(text);
        ok = file.close() && ok;
        if (ok && old.exists) old.remove();
        if (!ok || !file.rename(old.name)) throw Error("Cannot write " + path);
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
    function each(list, fn) { for (var i = 0, n = list ? list.numItems : 0; i < n; i++) fn(list[i], i); }
    function number(v) { return String(Math.round(Number(v) * 1e6) / 1e6); }
    // A parameter value as "kind value...". Points are fractions of the picture. Custom data has no script value.
    function valueOf(property, value) {
        if (typeof value === "boolean") return "b\t" + (value ? 1 : 0);
        if (value && typeof value === "object" && value.length === 2) return "p\t" + number(value[0]) + "\t" + number(value[1]);
        if (typeof value !== "number" || !isFinite(value)) return "";
        return "n\t" + number(value);
    }
    function colorOf(property) {
        try {
            var c = property.getColorValue();
            if (c && c.length === 4) return "c\t" + [number(c[1] / 255), number(c[2] / 255), number(c[3] / 255)].join("\t");
        } catch (e) { /* Every other kind of parameter has no color. */ }
        return "";
    }
    function near(a, b) {
        var x = a.split("\t"), y = b.split("\t");
        for (var i = 1; i < x.length; i++)
            if (Math.abs(x[i] - y[i]) > 0.0005 + 0.0005 * Math.max(Math.abs(x[i]), Math.abs(y[i]))) return false;
        return x[0] === y[0];
    }
    function between(a, b, f) {
        var x = a.split("\t"), y = b.split("\t");
        for (var i = 1; i < x.length; i++) x[i] = number(Number(x[i]) + (y[i] - x[i]) * f);
        return x.join("\t");
    }
    // Scripts can read keys but not their easing. Segments that are neither straight nor held are sampled per frame.
    function keysOf(property, frame) {
        var times = property.getKeys(), rows = [], i, k, value = function (sec) {
            var t = new Time();
            t.seconds = sec;
            return valueOf(property, property.getValueAtTime(t));
        };
        for (i = 0; i < times.length; i++) {
            var from = seconds(times[i]), here = valueOf(property, property.getValueAtKey(times[i])), flag = "L";
            if (!here) return [];
            if (i + 1 < times.length) {
                var to = seconds(times[i + 1]), next = valueOf(property, property.getValueAtKey(times[i + 1]));
                var samples = [], straight = true, held = true;
                for (k = 1; k < 4; k++) {
                    var got = value(from + (to - from) * k / 4);
                    straight = straight && near(got, between(here, next, k / 4));
                    held = held && near(got, here);
                }
                if (held && !straight) flag = "H";
                rows.push(["K", number(from), flag, here].join("\t"));
                if (!held && !straight)
                    for (k = from + frame; k < to - frame / 2 && samples.length < 5000; k += frame)
                        samples.push(["K", number(k), "L", value(k)].join("\t"));
                rows = rows.concat(samples);
            } else rows.push(["K", number(from), flag, here].join("\t"));
        }
        return rows;
    }
    // Position, scale, opacity and effects of a clip. Key times are times of the source, whatever the speed.
    // Premiere lists the last effect first.
    function looksOf(c, frame) {
        var rows = [];
        for (var n = c.components.numItems - 1; n >= 0; n--) look(c.components[n]);
        return rows;
        function look(component) {
            rows.push(["F", encodeURIComponent(component.matchName), encodeURIComponent(component.displayName)].join("\t"));
            each(component.properties, function (property, index) {
                try {
                    var keys = property.isTimeVarying() ? keysOf(property, frame) : [];
                    var value = colorOf(property) || valueOf(property, property.getValue());
                    if (!value && !keys.length) return;
                    rows.push(["V", index, encodeURIComponent(property.displayName), value || keys[0].split("\t").slice(3).join("\t")].join("\t"));
                    rows = rows.concat(keys);
                } catch (e) { /* One unreadable parameter leaves the others. */ }
            });
        }
    }
    function sequenceOf(item) {
        var list = app.project.sequences;
        for (var i = 0; i < list.numSequences; i++)
            if (list[i].projectItem && list[i].projectItem.nodeId === item.nodeId) return list[i];
        throw Error("Cannot open the nested sequence " + item.name);
    }
    // "Scale to Frame Size" is only visible to the QE object of the sequence.
    function fitted(seq, track, c) {
        try {
            app.enableQE();
            var list = qe.project, s = null, i;
            for (i = 0; i < list.numSequences && !s; i++) if (list.getSequenceAt(i).guid === seq.sequenceID) s = list.getSequenceAt(i);
            if (!s && seq.sequenceID === app.project.activeSequence.sequenceID) s = list.getActiveSequence();
            for (i = 0, track = s.getVideoTrackAt(track); i < track.numItems; i++) {
                var q = track.getItemAt(i);
                if (q.name === c.name && Math.abs(Number(q.start.secs) - seconds(c.start)) < 0.0005) return q.scaleToFrameSize ? 1 : 0;
            }
        } catch (e) { /* Without QE the clip keeps its own size, as most do. */ }
        return 0;
    }
    // The whole picture as data: compositions, their layers from bottom to top, and the look of each layer.
    function scene(seq, chosen, start, end, map) {
        var rows = ["NUX2"], ids = {}, count = 0;
        function add(seq, chosen, start, end, depth) {
            var id = count++, spec = format(seq), frame = 1 / spec.fps, layers = [];
            if (depth > 8) throw Error("The sequences are nested too deeply.");
            for (var t = 0; t < seq.videoTracks.numTracks; t++) {
                var track = seq.videoTracks[t], picked = [];
                if (!chosen && track.isMuted && track.isMuted()) continue;
                each(track.clips, function (c) {
                    if (c.disabled) return;
                    if (chosen) {
                        for (var i = 0; i < chosen.length && chosen[i].nodeId !== c.nodeId; i++);
                        if (i === chosen.length) return;
                    }
                    picked.push(c);
                });
                for (var n = 0; n < picked.length; n++) layers.push(layer(picked[n], t, track, picked));
            }
            rows.push(["S", id, encodeURIComponent(seq.name), spec.width, spec.height, spec.fps, number(end - start)].join("\t"));
            for (n = 0; n < layers.length; n++) rows = rows.concat(layers[n]);
            return id;

            function layer(c, t, track, picked) {
                var a = seconds(c.start) - start, b = seconds(c.end) - start, item = c.projectItem;
                var from = seconds(c.inPoint), speed = c.getSpeed ? Math.abs(Number(c.getSpeed())) || 1 : 1;
                var back = !!(c.isSpeedReversed && Number(c.isSpeedReversed())), kind;
                if (c.isAdjustmentLayer && c.isAdjustmentLayer()) kind = "!adjustment";
                else if (item && item.isSequence && item.isSequence()) {
                    var inner = sequenceOf(item), key = "#" + item.nodeId;
                    if (ids[key] === undefined) ids[key] = add(inner, null, 0, seconds({ticks:inner.end}), depth + 1);
                    kind = "@" + ids[key];
                } else {
                    if (!item || !item.getMediaPath || !item.getMediaPath() || (item.isOffline && item.isOffline()))
                        throw Error("Titles, graphics and offline clips stay in Premiere. Deselect " + c.name);
                    kind = source(item.getMediaPath(), map);
                }
                // Premiere counts a clip's own time after its speed. A remapped clip has no single speed.
                if (c.outPoint && Math.abs(seconds(c.outPoint) - from - (b - a)) > 1.5 * frame)
                    throw Error("Time remapping cannot be linked. Check " + c.name);
                var out = [["L", encodeURIComponent(kind), number(a), number(b), number(from * speed),
                            number((from + b - a) * speed), back ? 1 : 0, fitted(seq, t, c), encodeURIComponent(c.name)].join("\t")];
                each(track.transitions, function (tr) {
                    var x = seconds(tr.start) - start, y = seconds(tr.end) - start, side = "", partner = "", i;
                    if (x <= a + frame / 2 && y > a + frame / 2) side = "in";
                    else if (y >= b - frame / 2 && x < b - frame / 2) side = "out";
                    if (!side) return;
                    for (i = 0; i < picked.length; i++)
                        if (picked[i] !== c && Math.abs((side === "in" ? seconds(picked[i].end) - start - a : seconds(picked[i].start) - start - b)) < frame / 2)
                            partner = "pair";
                    if (partner && (side === "in" ? y : x) === (side === "in" ? a : b)) return;
                    out.push(["T", side, partner || "alone", number(x), number(y), encodeURIComponent(tr.matchName || tr.name),
                              encodeURIComponent(tr.name)].join("\t"));
                });
                return out.concat(looksOf(c, frame * speed));
            }
        }
        add(seq, chosen, start, end, 0);
        return rows.join("\n");
    }
    function publish(live) {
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
            start = Math.min(start, a);
            end = Math.max(end, b);
            var speed = c.getSpeed ? Number(c.getSpeed()) : null;
            var normal = speed === null ?
                c.outPoint && Math.abs(seconds(c.outPoint) - trim - (b - a)) < 0.5 / spec.fps :
                Math.abs(speed - 1) <= 0.00001;
            if (!item || !item.getMediaPath || (item.isSequence && item.isSequence()) ||
                (item.isOffline && item.isOffline()) || (c.isAdjustmentLayer && c.isAdjustmentLayer()) ||
                (c.isSpeedReversed && c.isSpeedReversed()) || !normal) {
                if (live) continue;
                throw Error("Select online, normal-speed video files only. Check " + c.name);
            }
            var path = source(item.getMediaPath(), map);
            clips.push([encodeURIComponent(path), a, b, trim, encodeURIComponent(c.name)]);
        }
        var look = live && seq.sequenceID !== undefined ? scene(seq, selected, start, end, map) : "";
        var id = "NL" + new Date().getTime() + "-" + Math.floor(Math.random() * 1000000);
        var lines = [["NUX1", owner, encodeURIComponent(seq.name), spec.width,
                      spec.height, spec.fps, start, end].join("\t")];
        for (var j = 0; j < clips.length; j++) lines.push(clips[j].join("\t"));
        var folder = new Folder(root + id);
        if (folder.exists || !folder.create()) throw Error("Cannot create NuxLink job.");
        // An untitled After Effects project is saved next to the Premiere project.
        if (live) {
            write(root + id + "/live.tsv", encodeURIComponent(source(app.project.path, map)));
            write(root + id + "/scene.tsv", look);
        }
        write(root + id + "/request.tsv", lines.join("\n"));
        return {id:id, seq:seq, clips:selected, start:start, end:end};
    }
    function send() {
        var job = publish(false);
        waiting[job.id] = job;
        return job.clips.length + " clip(s) sent. Open NuxLink in After Effects or Blender.\n" +
            job.seq.name + " \u00b7 " + job.id;
    }

    // Live link. After Effects builds the composition. Premiere then plays it through Adobe's own importer, unrendered.
    function link() {
        if (!app.project.importAEComps) throw Error("This Premiere cannot import compositions. Send the clips instead.");
        var job = publish(true), queue = new File(root + "link.txt");
        waiting[job.id] = job;
        write(root + "link.txt", (queue.exists ? read(root + "link.txt") + "\n" : "") + job.id);
        return "link:" + job.id;
    }
    function paths(item) { return String(item.getMediaPath ? item.getMediaPath() : "").replace(/\\/g, "/").toLowerCase(); }
    // The track right above the clips, so that titles further up stay on top. A new one is put there when it is taken.
    function trackAbove(job) {
        var tracks = job.seq.videoTracks, top = 0, t, i, j, clips, count = tracks.numTracks;
        for (t = 0; t < count; t++) {
            clips = tracks[t].clips;
            for (i = 0; i < clips.numItems; i++)
                for (j = 0; j < job.clips.length; j++)
                    if (clips[i].nodeId === job.clips[j].nodeId) top = t + 1;
        }
        if (!top) return null;
        var free = top < count && !(tracks[top].isLocked && tracks[top].isLocked());
        clips = free ? tracks[top].clips : [];
        for (i = 0; free && i < clips.numItems; i++)
            free = seconds(clips[i].start) >= job.end - 0.001 || seconds(clips[i].end) <= job.start + 0.001;
        if (!free) {
            // Only the QE object can add a track. enableQE can return false although it worked.
            if (app.enableQE) app.enableQE();
            if (typeof qe === "undefined") return null;
            qe.project.getActiveSequence().addTracks(1, top, 0, 0, 0);
            tracks = job.seq.videoTracks;
            if (tracks.numTracks !== count + 1 || tracks[top].clips.numItems) return null;
        }
        return tracks[top];
    }
    function place(id) {
        if (!/^NL\d{13}-\d+$/.test(id)) throw Error("Invalid job ID.");
        if (read(root + id + "/request.tsv", true).split("\t")[1] !== project()) throw Error("Open the project of " + id);
        var job = waiting[id], state = {bin:null, links:{}}, old = {}, item = null, i;
        delete waiting[id];
        var made = read(root + id + "/comp.tsv").split("\t");
        var path = decodeURIComponent(made[0]), name = decodeURIComponent(made[1]);
        var left = made[2] ? "\nNot transferred: " + decodeURIComponent(made[2]) : "";
        indexBin(state);
        var items = state.bin.children;
        for (i = 0; i < items.numItems; i++) old["#" + items[i].nodeId] = true;
        app.project.importAEComps(path.replace(/\//g, "\\"), [name], state.bin);
        for (i = 0; i < items.numItems; i++) if (!old["#" + items[i].nodeId]) item = items[i];
        if (!item) throw Error("Premiere could not link " + name + ". Both editors must share one installation.");
        linked = {};
        var active = app.project.activeSequence, track = null;
        if (job && active && active.sequenceID === job.seq.sequenceID) track = trackAbove(job);
        if (!track) return "Linked " + name + ". Place it from the NuxLink bin." + left;
        track.overwriteClip(item, job.start);
        for (i = 0; i < job.clips.length; i++) job.clips[i].disabled = true;
        return "Linked " + name + ". Changes in After Effects appear here. The original clips are below it, turned off." + left;
    }
    // Premiere itself looks for changes only when its window becomes active.
    function refresh(path) {
        if (!app.project || !app.project.rootItem) return "idle";
        var wanted = path.replace(/\\/g, "/").toLowerCase(), now = new Date().getTime(), entry = linked[wanted];
        if (!entry || now - entry.time > 30000) {
            entry = linked[wanted] = {time:now, items:[]};
            (function scan(bin) {
                for (var i = 0; i < bin.children.numItems; i++) {
                    var item = bin.children[i];
                    if (item.type === 2 || item.type === 3) scan(item);
                    else if (paths(item) === wanted) entry.items.push(item);
                }
            }(app.project.rootItem));
        }
        for (var i = 0; i < entry.items.length; i++) {
            // A clip can be deleted after the list was made.
            try { entry.items[i].refreshMedia(); } catch (e) { delete linked[wanted]; }
        }
        return "idle";
    }
    // ProjectItem access crosses into Premiere. Read the bin once per sync.
    // A film from Blender that follows its scene. The first one goes above the clips, the next ones replace it.
    function film(id) {
        if (!/^NL\d{13}-\d+$/.test(id)) throw Error("Invalid job ID.");
        var state = {bin:null, links:{}}, message = syncJob(id, project(), state), job = waiting[id];
        if (!job) return message || "idle";
        delete waiting[id];
        state = {bin:null, links:{}};
        indexBin(state);
        // Someone may have placed an earlier render by hand.
        for (var t = 0; state.links[id] && t < job.seq.videoTracks.numTracks; t++) {
            var clips = job.seq.videoTracks[t].clips;
            for (var n = 0; n < clips.numItems; n++)
                if (clips[n].projectItem && clips[n].projectItem.nodeId === state.links[id].item.nodeId) return message || "idle";
        }
        var active = app.project.activeSequence, track = null;
        if (state.links[id] && active && active.sequenceID === job.seq.sequenceID) track = trackAbove(job);
        if (!track) return message || "idle";
        track.overwriteClip(state.links[id].item, job.start);
        for (var i = 0; i < job.clips.length; i++) job.clips[i].disabled = true;
        return "Blender is live in the timeline. The original clips are below it, turned off.";
    }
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
    function guardedWith(fn) {
        return function (value) { try { return fn(decodeURIComponent(value)); } catch (e) { return "Error: " + e.message; } };
    }
    return {send: guarded(send), sync: guarded(sync), link: guarded(link),
            place: guardedWith(place), refresh: guardedWith(refresh), film: guardedWith(film)};
}());
