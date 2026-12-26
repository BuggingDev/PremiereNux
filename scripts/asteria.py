# SPDX-License-Identifier: GPL-3.0-or-later
"""Install Asteria's CEP panel, AEX and license tools without starting the WebView2 installer."""
import getpass
import hashlib
import os
import re
import shutil
import subprocess
import tempfile
import zipfile

import premiere_extensions as pe

BUNDLE = "com.adobebasics.asteria"
VERSION = "2.0.6"
# Only extract the verified NSIS archive. Discard the executable stub and any trailing installer data.
OFFSET = 70144
SIZE = 3346281
SHA256 = "65369c658b3acc03bf9c11854cbba3d9200feaad11edd76677d56d0c2c091b8b"
PANEL = "$COMMONFILES/Adobe/CEP/extensions/" + BUNDLE
EFFECT = "$_0_/Asteria.aex"
TOOLS = ("Asteria.exe", "Activate-Asteria.ps1")


def payload(package):
    if package.suffix.lower() != ".exe":
        return None
    with package.open("rb") as stream:
        stream.seek(OFFSET)
        if stream.read(20).endswith(b"NullsoftInst"):
            stream.seek(OFFSET)
            data = stream.read(SIZE)
            if hashlib.sha256(data).hexdigest() == SHA256:
                return data
    if package.name.lower() == "asteria.exe":
        raise ValueError("Expected the supported Asteria 2.0.6 installer.")
    return None


def install(px, data, folder, backups):
    tool = shutil.which("7zz") or shutil.which("7z")
    if not tool:
        raise ValueError("Asteria requires 7-Zip (7zz or 7z)")
    source = folder / "asteria.nsis"
    source.write_bytes(data)
    files = folder / "files"
    subprocess.run([tool, "x", "-tNsis", "-y", "-o" + str(files), "--", source,
                    EFFECT, PANEL + "/*", *TOOLS], check=True, stdout=subprocess.DEVNULL)
    root = files / PANEL
    manifest = pe.cep_manifest(root)
    if not manifest or manifest.get("id") != BUNDLE or manifest.get("version") != VERSION:
        raise ValueError("Unexpected Asteria panel")
    package = folder / "Asteria.zxp"
    with zipfile.ZipFile(package, "x") as zf:
        for path in root.rglob("*"):
            if path.is_file():
                zf.write(path, path.relative_to(root))
    companions = [(files / EFFECT, px.media_core / "Asteria.aex")]
    companions.extend((files / name, px.drive / "Program Files/Asteria" / name) for name in TOOLS)
    message = pe.install_zxp(px, package, backups, companions=companions)
    return (message + "\nInstalled Asteria.aex. Use install_plugin.sh --asteria-license for a new key."
            "\nExperimental: check for red activation stripes on a test title before using it.")


def set_license(px, gui):
    """The vendor's Windows license tool uses this per-user file. The effect validates the key."""
    effect = px.media_core / "Asteria.aex"
    target = px.user / "AppData/Roaming/Asteria/license-key.txt"
    pe.check_destination(px, target)
    pe.check_destination(px, effect)
    if not effect.is_file() or not pe.find_cep(px, BUNDLE):
        raise ValueError("Install Asteria first.")
    if any(os.path.lexists(target.parent / name) for name in
           ("license-key.txt", "seat.txt", "install-pass.txt", "receipt.txt")):
        raise ValueError("Asteria already has license data. Use the vendor's license manager to change it.")
    if gui:
        result = subprocess.run(["zenity", "--password", "--title=Asteria license key"],
                                text=True, stdout=subprocess.PIPE)
        if result.returncode:
            raise SystemExit(1)
        key = result.stdout.strip()
    else:
        if not os.isatty(0):
            raise ValueError("Enter the Asteria key in a terminal or use --gui.")
        key = getpass.getpass("Asteria license key: ").strip()
    key = key.upper()
    if not re.fullmatch(r"AS-[A-Z0-9-]{5,61}", key):
        raise ValueError("Invalid Asteria key format.")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent) as temp:
        temp.write((key + "\r\n").encode("ascii"))
        temp.flush()
        os.link(temp.name, target)
    return "Key saved. Apply Asteria to a clip in Premiere to let the effect check the license."
