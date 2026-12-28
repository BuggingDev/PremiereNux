# NuxLink for PremiereNux and NuxFX

Send selected video clips to an editable After Effects composition. Both editors read the
same source files. The return trip uses a rendered version, so Premiere can play it with
After Effects closed. This is a local workflow with no network service or background daemon.
It does not implement Adobe's live Dynamic Link protocol.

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

## Edit a selection

1. Save the Premiere project. Select video clips on one or more timeline tracks.
   In **Window > Extensions > NuxLink**, click **Send to After Effects**.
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

The updated panel also opened from the Extensions menu in Premiere 27.0.1 under
Wine. Its Send button produced a request for a selected clip. Tests for older CEP
engines and missing host APIs use simulated objects.

The MP4 test used local files in place of After Effects renders. We haven’t verified
a full round trip with Premiere 26.5.2 or the H.264 output template in After Effects.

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
