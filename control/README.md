# Nux Control

Optional local control for PremiereNux and NuxFX. The C client talks to a CEP panel in each editor through a private directory. No network listener, background service or NuxLink pairing is required.

## Install

Close both editors. Install a C compiler, pkg-config, Jansson and GLib development files. Wine colors also use clang, llvm-dlltool and lld-link. Native paints and hiding plug-in directories use bubblewrap with user namespaces. For Premiere paints install llvm-readobj as well. For After Effects paints install ld.lld and keep an updated NuxFX checkout next to PremiereNux (or set NUXFX_REPO to its absolute path). The NuxFX runner and Direct2D layers must already be installed. From the PremiereNux checkout run

```sh
control/install.sh
```

The default is the PremiereNux prefix, including NuxFX when shared. For separate installations pass one or more Wine prefix directories to the installer. Keep this checkout in place. The installer links the panel and C:/NuxControl, installs ~/.local/bin/nux and helpers in ~/.local/lib/nuxcontrol, and leaves existing profiles alone. Use the updated launch scripts in both repositories. Older installed copies of launch_premiere.sh need updating for native profiles.

The extension needs CEP and ExtendScript. PremiereNux normally handles unsigned panels on launch. On a standalone NuxFX prefix the relevant CSXS PlayerDebugMode must already allow unsigned extensions. This installer makes no registry change.

## Prepare playback in Premiere

Mark In and Out on the active sequence. Open **Window > Extensions > Nux Control** and choose **Render previews**. Confirm the duration before rendering. Without marks, Premiere uses the whole sequence. This button works with agent access off.

Premiere writes preview files to the project’s video preview scratch disk using the sequence preview settings. Rendering can take longer than the selected duration. Editing a clip can invalidate its previews. Premiere may start playback when rendering finishes. Use the Sequence menu if the installed version does not support the QE scripting method.

## Let an agent work

Open a project, then **Window > Extensions > Nux Control** in the target editor. Select **Allow for this session** and confirm. Access starts off. **Stop access** or close the panel to revoke it. A script already running can finish.

**Trust boundary** — any local process running as your user can submit arbitrary ExtendScript while access is on. Scripts can change projects, read and write files, and depending on the host, run external commands. Only connect trusted clients. Treat project contents and tool results as untrusted data. Keep a backup before allowing edits. The bridge exposes the host scripting API. Some native controls have no scripting equivalent.

```sh
nux pp inspect
nux ae inspect
nux pp script 'return app.project.activeSequence.name;'
nux ae script 'return app.project.items.addComp("Intro",1920,1080,1,5,25).name;'
nux ae script - < trusted.jsx
```

Use an ExtendScript function body with an explicit return. Results are text. CLI responses are JSON. Limit scripts to 64 KiB and responses to 4 MiB. One operation at a time per host. After a 30 s timeout check the editor before retrying, especially with modal dialogs. Permissions and host APIs still apply.

For MCP stdio, configure the executable with its absolute path, replacing USER with your account name.

```json
{"mcpServers":{"nux":{"command":"/home/USER/.local/bin/nux","args":["mcp"]}}}
```

Tools are `nux_inspect({host})` and `nux_script({host,body})`. Hosts are `pp` and `ae`. Clients with terminal access can use the same commands without MCP.

## CSS

Edit files in ~/.config/nuxcontrol (or $XDG_CONFIG_HOME/nuxcontrol). Empty files keep the defaults. Use trusted local styles. The three files have different scopes.

### panel.css

Reopen the panel after editing. Nux Control in both hosts and NuxLink in Premiere use the installed CEP browser's CSS engine. Scope selectors to avoid hiding the access button. The confirmation dialog is separate. Nux Control blocks external assets.

```css
:root { --accent: #ffaf63; }
.nuxcontrol h1, .nuxlink h1 span { color: var(--accent); }
.nuxlink button { border-radius: 9px; padding: 10px; }
.nuxlink button:hover { background: #424253; }
.nuxlink #camera-options, .nuxlink #sync-options { display: none; }
```

Hiding the camera controls stops image polling. Hiding sync controls stops automatic checks. Hiding #link stops the live watcher after pending jobs finish. Hiding arbitrary HTML alone does not unload a panel. The AE NuxLink panel uses ScriptUI.

### pp.css and ae.css

Restart the editors to change native profiles. These files accept a **CSS subset** for native solid colors, Wine system colors and startup options. Use a UTF-8 file up to 64 KiB. Test a palette by appending the contents of [dusk.css](examples/dusk.css) to either file. Remove those rules and restart to restore the previous look.

| Premiere, 27.0.1 | After Effects, 27.0.1 |
| --- | --- |
| [![Premiere timeline and monitors with the Dusk palette](../docs/screenshots/premiere-dusk.png)](../docs/screenshots/premiere-dusk.png) | [![After Effects workspace with the Dusk palette](../docs/screenshots/ae-dusk.png)](../docs/screenshots/ae-dusk.png) |

#### Native solid colors

```css
:root { --panel: #1c2332; --accent: #ffb761; }
paint[color="#1d1d1d"], paint[color="#1e1e1e"] { color: var(--panel); }
paint[color="#4096f3"] { color: var(--accent); }
```

Pick an original solid RGB from an unthemed, unscaled screenshot. Use six hex digits for the selector. Up to 128 distinct source colors can map to #rgb, #rrggbb, #rrggbbaa or transparent. The replacement alpha multiplies the original opacity. Last declaration wins. Colors are matched once without chaining. Transparent paint still occupies space and receives clicks.

Premiere uses the bundled Wine GDI+ library for solid brushes, pens and clears. NuxFX uses its Direct2D layer for solid brushes and clears. The launcher mounts the adapter read-only for the current launch. No Adobe executable, installed DLL or project is rewritten. Test coverage is limited to the 2027 editors with the default drawing paths. The adapters do not sample bitmap pixels. They cannot distinguish two controls using the same paint. Native layout, fonts, gradients, animations and unrelated renderers remain outside this interface. A matching paint used for graphics or overlays can also change. Disable the palette for color-critical review and final output.

#### Wine system colors

```css
:root { --accent: #df842d; }
menu, menubar { background: #24252e; color: #fafafa; }
menu:hover, selection { background: var(--accent); color: #111; }
menu:disabled { color: #888; }
```

Use #rgb or #rrggbb, comma lists and variables declared before use. Later assignments win. Other targets include window, dialog, button, tooltip, scrollbar (background only) and link (color only). Wine roles share some colors. The last palette applies across a shared Wine server until it exits. Close both editors before switching profiles. Set NUX_PROFILE=0 for a launch without native rules if a profile is invalid.

Optional pp.css rules, one per feature you can do without

```css
builtin[id="com.adobe.LABOR.LearningPanel"] { display: none; }
nuxlink { display: none; }
```

Optional ae.css rules

```css
preview { --memory-mb: 4096; }
nuxlink { display: none; }
```

The preview budget uses NuxFX's memory helper and adds the memory reserved for other applications. It is not a hard process limit. NuxLink in AE skips the startup listener. In Premiere the linked panel is masked.

Both profiles accept `mediacore[id="BorisFX"] { display: none; }` for a MediaCore folder and `cep[id="example.panel"] { display: none; }` for a common x86 CEP folder. Use exact, existing directory names. The generic rules reject symlinks. The launcher mounts empty directories for the launch without deleting files. Shared Wine helpers may inherit the first launch's view. Close both applications between changes. Projects using hidden plug-ins may open with missing effects. Restore the profile before saving those projects.

Run `bash tests/control.sh` and `bash tests/nuxlink.sh` from PremiereNux for automated checks.

### Example profiles

[Premiere without Learn](examples/pp.css) · [After Effects preview budget](examples/ae.css) · [Panel stylesheet](examples/panel.css) · [Wine menu colors](examples/menu.css)

In an isolated 2027 prefix under Xvfb, the standard template project in Premiere 27.0.1 used approximately 6150 MiB with Learn visible and 4699 MiB with only Learn masked. These are summed proportional set sizes for processes in the prefix, excluding Xvfb, at 30 and 35 seconds after process start. In this workspace the CEP browser processes no longer started. Opening another CEP panel such as Nux Control can bring them back. This was one pair of launches, not a general savings estimate.
