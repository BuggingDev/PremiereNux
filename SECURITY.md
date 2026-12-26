<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
# Security policy

## Reporting a vulnerability

Please do not report a security problem in a public issue. Use GitHub's private vulnerability reporting instead: the
repository's *Security* tab, *Report a vulnerability*
(<https://github.com/BuggingDev/PremiereNux/security/advisories/new>). If that form is not available to you, open an
issue that asks for a private way to reach the maintainers, without any details of the problem.

A useful report says what is affected (a file and line, a step of the installer, an option), how to make it happen,
and what someone gains from it: which files, rights or data they reach that they should not.

## Supported versions

PremiereNux has no releases yet. Only the current `main` branch is supported, and fixes go there. To update, pull the
repository and run the installer again; it keeps what is installed and puts the new scripts and files in place:

```sh
git pull
./install.sh
```

## Scope

In scope: `install.sh`, `scripts/`, the helpers in `x11-drop/`, `vk-present/` and `media-view/`, the prebuilt files in
`wine-speed/` and `winrt-json/` with their build scripts and patches, the pinned downloads, and documentation that
would lead you to an unsafe setup.

Out of scope, please report them to their projects: Wine, DXVK, vkd3d-proton, Mesa, winetricks, nvidia-libs, Adobe
Premiere Pro and Adobe's other software, and third-party plug-ins and extensions.

## Threat model

What PremiereNux does to keep your system safe, and what it cannot do. The details of each point are in
[docs/system-changes.md](docs/system-changes.md).

**The installer** runs as your user and refuses to run as root. It uses `sudo` only for system packages and three
small files in `/etc`, and `--no-packages` leaves all of that out. `--dry-run` shows the plan without changing
anything. It installs no system services, no setuid programs and no autostart entries; at boot or login only the three
files in `/etc` take effect.

**Downloads** are pinned to fixed releases and checked by SHA-256 before use; a file with another hash is deleted and
the installer stops. winetricks checks its own downloads, but in the unattended mode that the installer uses it goes on
after a hash mismatch, which happens for the Visual C++ runtime that Microsoft updates in place. Your Windows files are
copied as they are: PremiereNux does not check Adobe's or Microsoft's signatures on them.

**The pins protect the downloads, not the repository.** Whoever can change this repository can change the pins along
with the files. Run a commit that you have looked at (`git log -p`), and compare the prebuilt files with their source:
`tools/verify-binaries.sh` builds them again and compares the bytes, and `install.sh --stock-wine --build-shim` uses
none of them (the runner keeps its own files, and the JSON shim is built from `winrt-json/premierenux_json.c`). The
drop library and the present layer are always built on your machine from their source.

**Wine is not a sandbox.** Premiere and every Windows program in the prefix run with your user's rights. Wine maps your
whole file system as drive `Z:`, and the Windows user's Documents, Desktop, Downloads, Music, Pictures, Videos and
Templates are links to the folders of your home folder, where those exist. A harmful or compromised Windows program in
the prefix can read and change your files and start Linux programs.

**Plug-ins and extensions** run inside Premiere, with the same rights.

- Extension panels (`.zxp`), UXP plug-ins (`.ccx`), VST3 plug-ins and single `.prm` or `.aex` files are unpacked or
  copied into place; none of their code runs during the install, all of it may run in Premiere later.
- For Asteria 2.0.6, PremiereNux verifies the embedded NSIS payload against a pinned SHA-256 and extracts only the
  panel, effect and vendor license tools. The installer stub never runs. The optional `--asteria-license` prompt
  writes a plaintext key with owner-only permissions in `%APPDATA%\Asteria\license-key.txt`. Other programs running
  as your user can read it. Keep the prefix, its backups and the Asteria profile private.
- The recognized Spunkram installer selects two pinned downloads from `cdn.motionflow.pro`. PremiereNux checks the
  SHA-256 of the EXE and both packages, installs the CEP panel and five fixed files, and never executes the EXE.
  The panel can make its own network requests and download tools such as FFmpeg when opened.
- Other EXE or MSI installers run in a Bubblewrap sandbox on a copy of the prefix: no network, its own `/tmp`, read-only
  `/usr`, `/etc` and `/sys`, your home folder not mounted, and only the copy of the prefix writable. Inno Setup and
  MSI installers run unattended on a private Xvfb display. Other installers, and any installer with `--interactive`,
  open on your X11 display, and a program on an X11 display can read the screen and send input to the other windows on
  it. What an installer puts into the prefix runs in Premiere later, outside the sandbox.
- CEP opens an extension without a valid signature only with `PlayerDebugMode`. The launcher turns `PlayerDebugMode`
  on in the prefix as soon as an installed extension needs it, and then CEP also opens extensions whose files were
  changed after they were signed. `PRNUX_EXT_CHECK=0` leaves this out. UXP loads plug-ins without a signature, and
  the launcher enters the plug-in folders that Adobe's list of UXP plug-ins leaves out into it.
- `--ext-location` links folders of a Windows disk into the prefix, registers Voukoder's DLL with `regsvr32` (which runs
  code of that DLL under Wine) and writes Sapphire's registry entries.

Install only plug-ins and extensions that you trust.

**`--setup`** runs Adobe's `Set-up.exe` with your system's Wine, without a sandbox.

**The launcher** loads the drop library into Wine's processes with `LD_PRELOAD`, turns the Vulkan present layer on for
Premiere's processes only, and changes the scheduling of Premiere's own threads within the limits of your user. It
makes no network connections.

**Reports that you share.** `doctor.sh` prints folder paths, with your user name in them, your hardware and drivers,
mount points, and the plug-ins and extensions that are installed; `playback_report.py` writes what Premiere's threads,
your disks and your memory did. Read them before you post them, and remove what you do not want to share.

## Running it with less trust

- Read the plan first (`./install.sh --dry-run`), and the install log afterwards.
- `--no-packages` runs nothing with `sudo`; install the packages that the plan names yourself.
- Check the prebuilt files with `tools/verify-binaries.sh`, or leave them out with `--stock-wine --build-shim`.
- Give PremiereNux a Linux user of its own: Wine's `Z:` drive then reaches only what that user may read.
- Run the launcher inside a Bubblewrap sandbox of your own, with a private home folder and only the media folders
  that Premiere needs. The regular installer does not set one up; [docs/media.md](docs/media.md) and
  [media-view/README.md](media-view/README.md) describe the helpers for such a wrapper.
- A virtual machine with its own GPU separates Premiere from your system the most.
