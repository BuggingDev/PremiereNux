# NuxLink for PremiereNux and NuxFX

Replace selected video clips with a [live After Effects composition](#live-link), or send them to After Effects or
[Blender](#blender) and get a render back. The editors read the same source files. This is a local workflow with no
network service or background daemon.

For clips using the .influx suffix, [install Influx in both editors](../INFLUX.md).

## Compatibility

The panel targets **Premiere Pro CC 7.0 and later** with CEP 4 or newer. The
[CEP manifest](panel/CSXS/manifest.xml) specifies a minimum version with
[no upper limit](https://github.com/Adobe-CEP/CEP-Resources/blob/master/CEP_7.x/ExtensionManifest_v_7_0.xsd).
Future hosts still need CEP and ExtendScript. See Adobe’s
[host and CEP versions](https://github.com/Adobe-CEP/CEP-Resources/blob/master/CEP_8.x/Documentation/CEP%208.0%20HTML%20Extension%20Cookbook.md).

Premiere 7.x through 23.x are experimental targets. The panel can only run
once the editor itself starts. PremiereNux and NuxFX have separate Wine requirements.
The editors can use different release years.

- If Premiere lacks sequence selection, the panel checks individual clips. If neither
  API exists, it asks before sending enabled video clips under the playhead.
- On older hosts, use normal-speed, forward clips. Without speed metadata the panel
  compares source and timeline durations. That check cannot detect every reversed clip.
- If Premiere lacks media relinking, a new render appears as a separate bin item.
  Replace the timeline clip manually. Repeated syncs skip the same version.

## Pair the editors

Keep current checkouts of [NuxFX](https://github.com/BuggingDev/NuxFX) and PremiereNux
side by side. Close both editors. If you installed NuxFX with `--shared`, run
`../NuxFX/scripts/nuxlink.py` from PremiereNux. Both hosts already see the same effects.

For existing standalone prefixes, run from the PremiereNux checkout.

```sh
../NuxFX/scripts/nuxlink.py --plugins both --dry-run
../NuxFX/scripts/nuxlink.py --plugins both
```

Use `--premiere-repo "/path/to/PremiereNux"` for a different layout. To install the
panels alone, omit `--plugins both`. See [plug-in sharing and removal](https://github.com/BuggingDev/NuxFX/tree/main/nuxlink).
For Premiere CC 7.x, pairing also checks the legacy CEPServiceManager4 folder.
Add `--cep4` to the pairing command for a custom 7.x installation.
Keep both checkouts in place. The panels link directly to these files and pick up updates
on restart. Pair only trusted checkouts. The Premiere panel uses PremiereNux's existing
unsigned CEP extension support.

## Live link

One click replaces the clips, as **Replace With After Effects Composition** does, and nothing has to be rendered. Both
editors must share one Wine prefix ([installed with `--shared`](https://github.com/BuggingDev/NuxFX/blob/main/GUIDE.md#share-premierenux)).

1. Save the Premiere project and select video clips. In **Window > Extensions > NuxLink**, click
   **Replace with a live After Effects composition**.
2. The composition appears in After Effects by itself, also behind other windows or when you open After Effects later. No
   panel has to be open there. An untitled After Effects project is saved next to the Premiere project as
   `<name> NuxLink.aep`. An open project gets the composition and **is saved**.
3. Premiere puts the composition right above the clips and turns the clips off. Titles further up stay on top. To go
   back, delete the composition and enable the clips.

Each change in After Effects then shows in Premiere, also before you save, while the NuxLink panel is visible. With the
panel hidden, Premiere looks for changes when you switch to its window. Save in After Effects before you close it.

### What comes along

- Position, scale, rotation, anchor point, opacity, crop and blend mode, with their keyframes. Straight and held keys stay
  keys. Premiere does not tell scripts how other keys ease, so those become one key per frame.
- Speed and reversed clips. Clips with time remapping are refused.
- Nested sequences, as compositions of their own. Adjustment layers, which we have not tested.
- Cross dissolves and dips to black. Other transitions are left out and named in the panel.
- Effects that After Effects has too, with their settings and keyframes, Lumetri Color among them. The curves, wheels and
  loaded looks of Lumetri and effect masks cannot be read by a script and stay behind **without a message**.
- Titles and graphics stay in Premiere. Deselect them, and the composition goes below them.

Of 56 stock effects of Premiere 27.0.1, 39 came along. The panel names those that After Effects does not have, among them
Ultra Key, Levels, ProcAmp, Extract, Luma Key, Lighting Effects and the newer effects such as Bevel Alpha.
Directional Blur, Mosaic, Brush Strokes and Noise look slightly different in After Effects.

If the NuxLink panel in Premiere is empty after a start, close it and open it again from **Window > Extensions**. We have
not measured playback of live compositions.

Adobe's own Dynamic Link importer reads the frames. With After Effects closed, Premiere starts a hidden copy of it, which
took about 4 GB of memory in our test. For heavy compositions, or to play without After Effects, [render instead](#edit-a-selection).

## Edit a selection

1. Save the Premiere project. Select video clips on one or more timeline tracks.
   In **Window > Extensions > NuxLink**, click **Send to After Effects or Blender**.
2. In After Effects, open **Window > NuxLink.jsx**, refresh the list and select the job.
   **Open as composition** adds a folder and composition in one undo group. Opening the
   same job again reuses the composition. Save your After Effects project normally.
3. Edit the comp. For publishing, After Effects needs **Allow Scripts to Write Files and
   Access Network** under **Preferences > Scripting & Expressions**. Adobe combines both
   permissions. This setting affects other scripts too. NuxLink only writes local files.
4. Uncheck other queued jobs. Select the linked comp, choose **Lossless AVI** or
   **H.264 MP4** and click **Render back to Premiere**. Leave the panel open until it
   reports completion. The output module must provide the corresponding English template.
5. In Premiere choose **Import finished renders**. Place the new item from the **NuxLink**
   bin above the originals at the indicated sequence time. Keep the original sound.
   Turn on **Sync new versions automatically** to refresh that item after future renders
   while the panel is visible. The original timeline clips remain editable.

## Blender

The same clips open in Blender 4.2 or newer, behind a 3D scene of the sequence's size, frame rate and length.
[Pair the editors](#pair-the-editors) once, since that connects Premiere to the job folder. Then close Blender
and add NuxLink to it from the PremiereNux checkout:

```sh
scripts/nuxlink_blender.py
```

It finds Blender from your package manager, Flatpak or Steam. For another copy add `--blender /path/to/blender`.
The add-on is a link to this checkout, so `git pull` updates it. `--remove` takes it out again.

1. Send clips from Premiere as above. In Blender press **N** in the 3D view, open the **NuxLink** tab and pick the clips.
2. Build your 3D scene in front of the camera, which shows the clips behind it. **Clips** switches to the sequencer
   with the clips and the 3D scene on top, and **3D scene** goes back. Any render engine works.
3. Press **Render back to Premiere**. It writes an H.264 MP4 without sound. A stopped render keeps the previous version.
4. In Premiere choose **Import finished renders**.

Clips keep their timing when their frame rate differs from the sequence. They keep their original size in pixels, as in After Effects.
Both new scenes use the **Standard** view, which leaves the colors of the clips alone; 3D scenes made for AgX look
different there. They do not get the position, effects or speed of the clips in Premiere. Blender cannot read `.influx`, R3D and BRAW files: convert those first. H.264 needs an even width and height.
Save the Blender file yourself, as with any other scene. Opening the same clips again finds the scenes of the open file.

### A timeline that follows Blender

Press **Keep Premiere up to date** in Blender's NuxLink tab. One second after each change a second Blender renders the
clips in the background, with up to 8 samples in EEVEE or 16 in Cycles, and Premiere puts the result above the clips and turns them
off. Later films replace it in place while the NuxLink panel in Premiere is visible. A new change ends an unfinished
render. NuxLink keeps the last three of these films. For the final quality press **Render back to Premiere**.

This is a quick render and not a live frame as with After Effects: four seconds at 1280×720 took about 10 seconds on our
machine. Long or heavy scenes take longer.

### Live camera

Turn on **Live camera in Premiere** in Blender's NuxLink tab and **Show the Blender camera live** in the panel in Premiere.
The panel then shows what the camera sees, with the clips behind it, while you move the camera, edit or play the scene.
It is a preview up to 640 pixels wide, shaded like the 3D view. It does not change the timeline.
Blender draws a picture only after a change, and the panel looks for one only while it is visible.
Keep a 3D view open in Blender. If the panel stays empty, close it and open it again from **Window > Extensions**.

## Background work

Automatic sync is opt-in. With the panel hidden or sync off, the panel stops its timer.
While visible, it checks a small local file every four seconds. An unchanged file needs no
call into Premiere. The first check and each new notification scan completed jobs and index
the NuxLink bin once. If CEP cannot read the notification, the panel falls back to a sync
every 30 seconds. Use **Import finished renders** after changing projects or when using an
older After Effects panel. Update both checkouts together.

## Tested workflows

| Premiere Pro under Wine | Workflow | Result |
| --- | --- | --- |
| 26.5.2 and 27.0.1 | Premiere side · 1080p60 | Sent one selected clip, imported a local MP4 and relinked the same bin item to a second MP4. The next sync returned idle. |
| 27.0.1 with After Effects 27.0.1 | Full round trip · 640×360 | Sent a two-second clip with a Turkish filename, imported the lossless AVI and automatically updated the same item. All three renders decoded to the same 60 frames. |
| 27.0.1 with After Effects 27.0.1 | Live link · 640×360 and 1080p24 | Replaced one clip and two stacked clips in a shared prefix. The original sound stayed. All 17 color changes in a 1080p composition, saved or not, showed on the program monitor 1.2 to 2.8 seconds later, with After Effects in front. New frames still came after After Effects was closed. |
| 27.0.1 with After Effects 27.0.1 | Live link with looks · 1280×720 | Compared 25 frames of a sequence before and after linking: eased motion, crop, held opacity, five effects, reversed and slow clips, a dissolve, a blend mode and a nested sequence. The mean difference was at most 0.31 of 255. After Effects stayed in the background with its panel closed, and the link took about 6 seconds. |
| 27.0.1 with Blender 5.3.1 | Timeline that follows · 1280×720 | The first film of a four-second scene was placed above the clips. After a cube was moved, the timeline showed it about 10 seconds later. |
| 27.0.1 with Blender 5.3.1 | Full round trip · 640×360 | Sent a two-second clip and rendered it back with an animated Blender camera. With automatic sync on, Premiere imported the first render and moved the timeline clip to a second one, with a changed camera, within 4 seconds. Three frames of each render matched on the timeline. |
| 27.0.1 with Blender 5.3.1 | Live camera · 1280×720 scene | The panel followed an orbiting camera with about 18 pictures a second. A picture was loaded 47 ms after Blender began to draw it (median of 104). |

The updated panel also opened from the Extensions menu in Premiere 27.0.1 under
Wine. Its Send button produced a request for a selected clip. Tests for older CEP
engines and missing host APIs use simulated objects.

The MP4 test used local files in place of After Effects renders. We haven’t verified
a full round trip with Premiere 26.5.2 or the H.264 output template in After Effects.
In the live link session, Adobe's own **Replace With After Effects Composition** command
stopped with “The importer reported a generic error”.

Blender 4.2.9 draws the live picture too, which was not checked in Premiere. Blender 4.2.9 and 5.3.1 opened a job with a 60 fps clip in a 24 fps sequence, and rendered it back with a 3D object
over the clips. Frame count, trims, speed and colors matched the sources. The test wrote those jobs itself.

## Scope and recovery

- The transfer preserves order, gaps, overlaps, source trims, sequence resolution and frame rate.
  Use square pixels and normal speed. Nested sequences, time remapping, proxies, Premiere
  effects, transforms, transitions, masks, color management and audio edits do not transfer.
  Use the matching effect in After Effects when needed. AVI and MP4 returns are opaque.
- Keep the saved Premiere project path, the NuxLink bin and the AE comp comment intact.
  A **Save As** to another project path needs a new send. Source drive assignments come
  from Premiere's Wine dosdevices at pairing. Pair again after remounting a drive.
- New renders get unique names. Premiere checks a completion marker and byte count before
  updating the project item. A failed or cancelled render keeps the previous link.
  Lossless files can be large. Keep referenced versions under `~/.local/share/nuxlink/jobs`.
  To roll back, manually relink the item to an earlier version with automatic sync off.
- Run `bash tests/nuxlink.sh` from the repository root to check the panel manifest.
  With Node.js installed, the tests also check selection, relinking, render names and idle
  polling using mock Adobe objects. An adjacent NuxFX checkout enables the After Effects
  script tests. These checks run without Wine.
- `BLENDER=/path/to/blender bash tests/nuxlink_blender.sh` opens and renders a job in a real Blender, with separate settings.
