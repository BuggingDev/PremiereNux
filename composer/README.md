<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
# Animation Composer on Premiere 2027

Tested with Mister Horse Product Manager 3.8.1, Animation Composer for Premiere 2.2.3, Premiere Pro 27.0.1
and the x86-64 Wine 11.17 runner from PremiereNux. Mister Horse supplies the software and presets through
[Product Manager](https://help.misterhorse.com/hc/en-us/articles/4405555986321-How-to-install-Animation-Composer).
The [older name was Premiere Composer](https://misterhorse.com/what-s-new/premiere-composer-renamed-to-animation-composer).

## Setup

1. Close Premiere and Product Manager. Run `./install.sh` with your usual options. Premiere 2027 enables
   the helpers by default. Use `--no-composer` to skip the build or `--composer` to stop on build failure.
   The installer offers to install missing tools. With `--no-packages`, provide Bubblewrap with user namespaces enabled, Node.js with npm,
   Python 3, Clang, LLD, LLVM tools (including `llvm-dlltool` and `llvm-strip`), Make, Flex, Bison, patch,
   pkg-config, curl, xz, tar, sha256sum and flock. Use Mesa with software OpenGL for the manager.
2. Check the installation output for `Animation Composer support installed`. The build uses
   the Wine source hash from `wine-speed/build.sh` and the npm lockfile here. On installations that already
   have the updated launchers, `bash composer/install.sh` rebuilds just these helpers.
3. Use *Install in Premiere* on the Product Manager MSI. Open *Mister Horse Product Manager* from the menu,
   sign in with your browser and accept the return to the app. Select Premiere, install *Animation Composer*
   and *Starter Pack*, then close Product Manager.
4. Open a project and choose *Window > Extensions > Animation Composer*. Try a title from *Cinematic Titles*
   in a test sequence. Click *Add* and check that the new clip appears under *Edit*.

## What changes

The helpers live under `$PRNUX_HOME/composer`. Bubblewrap gives each launch its own view of the files.
The launcher inherits the desktop session's existing filesystem and network permissions. These mounts do
not isolate third-party plug-ins from your files. Install only software you trust.

- When the Adobe agent is missing, Product Manager sees a small Windows client at the agent path only
  while it runs. The client sends the local path of the CCX to `composer.py`. It accepts the Premiere
  edition of Animation Composer from the manager's temporary install folder and reports success only
  after the UXP inventory lists the installed version. Other plug-ins are outside its scope.
- Premiere sees a locally built Wine `kernel32.dll` only with the matching stock files and the Composer
  render helper present. Standard notifications use `ReadDirectoryChangesW`. The extended class reports
  an unsupported filesystem operation, allowing the caller to fall back. This avoids Wine's missing
  `ReadDirectoryChangesExW` export aborting Premiere at startup.
- Wine lacks the WinRT WebSocket used by the UXP component. A temporary copy of the known 2.2.3 script
  uses the local adapter in `socket.js`. Its Node helper accepts text messages only for the loopback port
  advertised by the Premiere host and preserves the requested WebSocket subprotocol. Session messages
  live in a temporary filesystem. New client versions require a compatibility check before enabling this adapter.

Check `$PRNUX_LOG_DIR/composer.log` for installer results and `Composer UXP connected` after opening a project.
The first connection can precede the host starting. The client retries automatically. The standard
`scripts/install_plugin.sh --list` also shows the CEP panel, UXP plug-in and MediaCore components.
Set `PRNUX_COMPOSER=0` for a launch without the helpers. Remove Animation Composer through Product Manager
before disabling support permanently, since the render helper needs the Wine fix.

For a local check, run `NODE_PATH="$HOME/.local/share/premierenux/composer/node_modules" bash tests/composer.sh`
from the repository. It uses a temporary prefix, a synthetic CCX and a local WebSocket server.
