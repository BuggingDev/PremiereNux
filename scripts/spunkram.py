# SPDX-License-Identifier: GPL-3.0-or-later
"""Install the pinned Spunkram Library panel and its Windows Motionflow components."""
import hashlib
import urllib.request

import premiere_extensions as pe

# The vendor EXE is a downloader. Never run it or use URLs supplied by the file.
INSTALLER_SIZE = 8688128
INSTALLER_SHA256 = "d934dbf024803a7d83b5d57ffe6989fa1a0ad956453bfcf8a4f4690337e98a2a"
BUNDLE = "com.spunkramlibrary.cep"
VERSION = "1.0.33"
CDN = "https://cdn.motionflow.pro/"
# From public/downloads/spunkram/latest.json, pinned together for reproducible installs.
PANEL = ("public/downloads/spunkram/1.0.33/spunkram.zxp",
         "20bf4f6221cc4230cf7c88ef533db88d2341cc08b03ac71ec01ec63963359208")
NATIVE = ("plugins/releases/caption-1.14.2/motionflow-plugins-windows-0b49c2714eb7.zip",
          "0b49c2714eb748d8e49c7238c34b35ff6e8c36397b473bc09b71f7ef5709f4d5")


def matches(package):
    if package.suffix.lower() != ".exe":
        return False
    if package.stat().st_size == INSTALLER_SIZE:
        with package.open("rb") as stream:
            if hashlib.sha256(stream.read(INSTALLER_SIZE + 1)).hexdigest() == INSTALLER_SHA256:
                return True
    if package.name.lower() == "spunkraminstaller.exe":
        raise ValueError("Unrecognized SpunkramInstaller.exe. Expected the supported 0.1.0 build.")
    return False


def download(path, asset):
    relative, expected = asset
    request = urllib.request.Request(CDN + relative, headers={"User-Agent": "PremiereNux"})
    with urllib.request.urlopen(request, timeout=45) as response:
        data = response.read(16 << 20)
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("Spunkram: SHA-256 mismatch for " + path.name)
    path.write_bytes(data)


def destinations(px):
    # Windows install.json, restricted to named files. Never expand paths from a download.
    roaming = px.user / "AppData" / "Roaming"
    control = px.media_core.parent.parent / "ControlSurface"
    return [
        roaming / "Motionflow/Native/win/Motionflow.dll",
        control / "MotionflowBridge.acsrf",
        px.media_core / "MotionflowInit.prm",
        px.media_core / "CaptionNative/MotionflowCaption.aex",
        px.media_core / "CaptionNative/MotionflowCaptionAE.aex",
    ]


def install(px, folder, backups):
    panel, archive, native = folder / "Spunkram.zxp", folder / "Motionflow.zip", folder / "native"
    targets = destinations(px)
    for target in targets:
        pe.check_destination(px, target)
    download(panel, PANEL)
    download(archive, NATIVE)
    pe.unpack_zip(archive, native)
    companions = [(native / target.name, target) for target in targets]
    message = pe.install_zxp(px, panel, backups, user=True, companions=companions)
    return ("Installed Motionflow Bridge and caption plug-ins.\n"
            "If the bridge is missing, add Motionflow Bridge under Preferences > Control Surface "
            "and restart Premiere.\n" + message)
