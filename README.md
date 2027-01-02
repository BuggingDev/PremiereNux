<div align="center">

<img src="assets/readme/icon.svg" alt="" width="76">

# PremiereNux

Adobe Premiere Pro on Linux with Wine.

[![Tests](https://github.com/BuggingDev/PremiereNux/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/BuggingDev/PremiereNux/actions/workflows/tests.yml)
[![Wine patches](https://github.com/BuggingDev/PremiereNux/actions/workflows/wine-speed.yml/badge.svg?branch=main)](https://github.com/BuggingDev/PremiereNux/actions/workflows/wine-speed.yml)
[![License](https://img.shields.io/github/license/BuggingDev/PremiereNux?color=9999ff)](LICENSE)
[![Discord](https://img.shields.io/badge/Discord-Join_us-5865F2?logo=discord&logoColor=white)](https://discord.gg/AuFs3x7EZC)

<a href="#quick-start"><img src="assets/readme/install.svg" alt="" width="16"> Install</a> &nbsp;&nbsp; <a href="#screenshots"><img src="assets/readme/photos.svg" alt="" width="16"> Screenshots</a> &nbsp;&nbsp; <a href="nuxlink/README.md"><img src="assets/readme/link.svg" alt="" width="16"> NuxLink</a> &nbsp;&nbsp; <a href="GUIDE.md"><img src="assets/readme/guide.svg" alt="" width="16"> Guide</a>
<br><sub><a href="control/README.md">Let your agent use Adobe apps on Linux</a></sub>

</div>

<p align="center">
<a href="docs/screenshots/premiere-2027-timeline.png"><img src="docs/screenshots/premiere-2027-timeline.png" alt="Premiere Pro 2027 with two landscape shots in the monitors and five cuts on the timeline" width="100%"></a>
<br><sub>Premiere Pro 27.0.1 on Linux · Wine 11.17 · 1080p sequence at 24 fps · Half-resolution preview</sub>
</p>

## The easy way: NuxApps

<a href="https://github.com/BuggingDev/AdobeNuxApp"><img src="docs/readme/nuxapps.png" alt="NuxApps installs, updates and opens both editors from one window" width="100%"></a>

[NuxApps](https://github.com/BuggingDev/AdobeNuxApp) is our launcher. It downloads PremiereNux for you, installs it, keeps it up to date and manages plug-ins. Paste this into a terminal once:

```sh
curl -fsSL https://raw.githubusercontent.com/BuggingDev/AdobeNuxApp/main/get.sh | sh
```

It takes a few seconds, builds nothing and does not use `sudo`. No terminal? Download `nuxapps` from the [latest release](https://github.com/BuggingDev/AdobeNuxApp/releases/latest), allow it to run in its file properties, and open it.
Open **NuxApps** from your applications menu and press **Get PremiereNux**. Prefer the terminal? Continue with the quick start.

## Quick start

Bring a licensed Windows installation of **Premiere Pro 2024, 2026 or 2027**.
You’ll need x86-64 Linux, Vulkan 1.3, PipeWire or PulseAudio, and about 15 GB free.

```sh
git clone https://github.com/BuggingDev/PremiereNux.git
cd PremiereNux
./install.sh --dry-run
```

Review the [installation plan and system changes](docs/system-changes.md), then run `./install.sh` as your regular user.
Launch Premiere from your applications menu.

[Requirements](GUIDE.md#requirements) · [Update](GUIDE.md#fast-update) · [Plug-ins](GUIDE.md#install-a-plug-in-or-extension) · [Troubleshooting](GUIDE.md#troubleshooting) · [Uninstall](GUIDE.md#uninstalling)

## After Effects in the same prefix

[Install NuxFX with `--shared`](https://github.com/BuggingDev/NuxFX/blob/main/GUIDE.md#share-premierenux)
to reuse this Wine runner, registry and MediaCore folder. Both launchers respect the
`.nuxfx-shared` marker. Close both editors before updating or changing plug-ins.
Keep this prefix and runner while After Effects uses them.

## Tested configurations

| Version | Checked on Linux |
| --- | --- |
| **2027** · 27.0.1 | [Influx 1.7.1 imports](INFLUX.md), [NuxLink round trip with After Effects](nuxlink/README.md#tested-workflows), Sapphire and Continuum effects |
| **2026** · 26.5.2 | CUDA playback, Sapphire `S_Glow`, [NuxLink import and relink](nuxlink/README.md#tested-workflows), mask tracking, software and NVENC exports |
| **2024** · 24.4.1 | Home, New Project and Import screens |

**2026 and 2027** both played the same 84-second 1080p H.264/Opus MP4 at **Full** with NukeAV and NVDEC.
The file had two Opus streams, but only one stereo clip appeared on the timeline. [Compare playback results](playback/README.md#premiere-playback-results).

GPU tests used an RTX 4060 Ti. AMD and Intel GPUs remain unverified in PremiereNux.
[Native timings in ms](docs/performance.md#native-helper-timings) · [Playback measurements](GUIDE.md#measure-playback) · [Known limitations](GUIDE.md#known-limitations) · [Automated tests](docs/development.md#tests)

## Screenshots

Premiere Pro 26.0 on Arch Linux under WSL, with software rendering. Select any image for full resolution.

<details>
<summary>Masks and H.264 export</summary>

<p align="center">
<a href="docs/screenshots/04-mask-draw.png"><img src="docs/screenshots/04-mask-draw.png" width="48%" alt="Drawing an ellipse"></a>
<a href="docs/screenshots/05-mask-opacity.png"><img src="docs/screenshots/05-mask-opacity.png" width="48%" alt="Opacity mask"></a>
<br><sub>Drawing an ellipse &nbsp; · &nbsp; Opacity mask</sub>
</p>

<p align="center">
<a href="docs/screenshots/07-object-mask.png"><img src="docs/screenshots/07-object-mask.png" width="48%" alt="Object Mask on the first frame"></a>
<a href="docs/screenshots/08-object-mask-tracked.png"><img src="docs/screenshots/08-object-mask-tracked.png" width="48%" alt="Tracking on the final frame"></a>
<br><sub>Object Mask on the first frame &nbsp; · &nbsp; Tracking on the final frame</sub>
</p>

<p align="center">
<a href="docs/screenshots/06-exported-frame.png"><img src="docs/screenshots/06-exported-frame.png" width="48%" alt="Ellipse in the export"></a>
<a href="docs/screenshots/09-object-mask-export.png"><img src="docs/screenshots/09-object-mask-export.png" width="48%" alt="Tracked object in the export"></a>
<br><sub>Ellipse in the export &nbsp; · &nbsp; Tracked object in the export</sub>
</p>

</details>

<details>
<summary>Installation and test machine</summary>

<p align="center">
<a href="docs/screenshots/01-installer-plan.png"><img src="docs/screenshots/01-installer-plan.png" width="48%" alt="Dry run"></a>
<a href="docs/screenshots/02-installer-done.png"><img src="docs/screenshots/02-installer-done.png" width="48%" alt="Completed installation"></a>
<br><sub>Dry run &nbsp; · &nbsp; Completed installation</sub>
</p>

<p align="center">
<a href="docs/screenshots/03-home.png"><img src="docs/screenshots/03-home.png" width="48%" alt="Premiere Home"></a>
<a href="docs/screenshots/10-fastfetch.png"><img src="docs/screenshots/10-fastfetch.png" width="48%" alt="System and Wine versions"></a>
<br><sub>Premiere Home &nbsp; · &nbsp; System and Wine versions</sub>
</p>

</details>

## Community

<a href="https://discord.gg/AuFs3x7EZC"><img src="docs/readme/discord.png" alt="Join us on Discord" width="100%"></a>

Independent project. Adobe software and licenses are not included.
[Security](SECURITY.md) · [Changelog](CHANGELOG.md) · [Credits](GUIDE.md#credits-and-license)
