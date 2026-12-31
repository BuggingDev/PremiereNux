#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
"""Premiere's extension panels (CEP), UXP plug-ins, MediaCore plug-ins and VST3 plug-ins in the Wine prefix: what is
installed and whether Premiere loads it, the install and removal of a package in place (only what it replaces goes to
a backup), and the check that launch_premiere.sh runs before each start. Checked with Premiere Pro 27.0.1 (CEP 12.2,
UXP plug-in client 2.6.0) under Wine 11, in CEP12-PPRO.log and UXPLogs_*.log with their logging turned up:

- CEP reads Premiere's own CEP\\extensions, then Program Files (x86)\\Common Files\\Adobe\\CEP\\extensions, Program
  Files\\Common Files\\Adobe\\CEP\\extensions and the user's AppData\\Roaming\\Adobe\\CEP\\extensions. It opens an
  extension that has a signature (META-INF\\signatures.xml; a self-signed one does) only when the extension has each
  file that the signature lists, unchanged, and no other file; one without a signature, or with other files, only
  with PlayerDebugMode "1" under HKCU\\Software\\Adobe\\CSXS.<major version of CEP>. Otherwise its item in Window >
  Extensions opens nothing, and CEP12-PPRO.log says "Signature verification failed". Signatures verify under Wine.
- UXP: each scope, all users (Program Files\\Common Files\\Adobe\\UXP) and the user (AppData\\Roaming\\Adobe\\UXP),
  loads the plug-ins that Adobe's list of the scope (PluginsInfo\\v1\\premierepro.json) names when the scope has that
  file, and else each plug-in folder in its Plugins\\External folder (the user's scope also reads Program Files\\Common
  Files\\Adobe\\UXP\\Plugins\\<user>\\External). A plug-in that the list leaves out does not load, nor does any plug-in
  of the scope when UXP cannot read the list; an entry without hostMinVersion is passed over. A plug-in without a
  signature loads.
- MediaCore plug-ins (.prm, .aex) are in Program Files\\Adobe\\Common\\Plug-ins\\7.0\\MediaCore.
- VST3 plug-ins are in Program Files\\Common Files\\VST3. Premiere looks for them at its first start; one added later
  shows after Scan for Plug-Ins in Preferences > Audio > Audio Plug-in Manager.

    premiere_extensions.py version PP_DIR
    premiere_extensions.py list PREFIX PP_DIR
    premiere_extensions.py check PREFIX PP_DIR OUT_REG [CACHE]

version reads the host version without starting Wine. launch-check has the same arguments and exit status as check.
It writes the version to stdout and the check log to stderr so the launcher only needs one probe.
list prints what is installed and whether Premiere loads it. check prints a line for each extension and UXP plug-in
(for the log of a start), enters in the user's list of UXP plug-ins a plug-in folder that the list leaves out (and
moves a list that UXP cannot read out of the way), and writes OUT_REG, a file for `wine regedit /s` that turns
PlayerDebugMode on, when an extension needs it (one without a signature, one whose files differ from its signature, or
one that CEP refused at the last start) and it is off. Exit status 0 when it wrote OUT_REG, 1 when not, 2 on an error.
CACHE keeps the result of each signature check with the sizes and times of the extension's files: a start reads the
files of a signed extension again only after one of them changed. install_plugin.py installs, lists and removes
through this module."""
import base64
import errno
import hashlib
import json
import mmap
import os
from pathlib import Path
import re
import shutil
import stat
import struct
import sys
import time
import urllib.parse
import xml.etree.ElementTree as ET

PREMIERE_CEP = "PPRO"           # Premiere's name in a CEP manifest
PREMIERE_UXP = "premierepro"    # and in a UXP manifest and Adobe's lists
UXP_FIRST = (25, 0, 0)          # the first Premiere with UXP plug-ins
MODULES = (".prm", ".aex")
CEP_VERSIONS = (9, 10, 11, 12)  # PlayerDebugMode goes to these when the version of Premiere's CEP cannot be read
SIGNATURE = "meta-inf/signatures.xml"
DIGESTS = {"sha1", "sha224", "sha256", "sha384", "sha512"}
SAFE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
MAX_UNPACKED = 8 << 30          # bytes that a package may unpack to
STAGE = ".premierenux-new-"
LINK_MARKER = ".premierenux-source"  # a MediaCore folder that premiere_ext.py (--ext-location) fills with links
VST3_ARCHES = ("x86_64-win", "arm64ec-win", "arm64x-win", "arm64-win", "x86-win")
KINDS = ("CEP", "UXP", "MediaCore", "VST3")
USAGE = """usage: premiere_extensions.py list PREFIX PP_DIR
       premiere_extensions.py version PP_DIR
       premiere_extensions.py check PREFIX PP_DIR OUT_REG [CACHE]"""


class Scope:
    """A scope of UXP plug-ins: Adobe's list of it, and the folders that it reads when it has no list."""

    def __init__(self, name, base, placeholder, more=()):
        self.name = name
        self.list = base / "PluginsInfo" / "v1" / (PREMIERE_UXP + ".json")
        self.plugins = base / "Plugins"
        self.placeholder = placeholder  # the list's name for self.plugins
        self.external = self.plugins / "External"
        self.folders = [self.external, *more]


class Prefix:
    """The folders of a prefix and the version of the Premiere in it."""

    def __init__(self, prefix, pp_dir=None):
        self.root = Path(prefix).absolute()
        self.drive = self.root / "drive_c"
        self.user = user_dir(self.drive)
        self.pp_dir = Path(pp_dir) if pp_dir else premiere_dir(self.drive)
        self.version = premiere_version(self.pp_dir)
        self.csxs = cep_version(self.pp_dir)
        # Some CC releases lack PlugPlug version metadata. Only infer runtimes
        # where the major release identifies the legacy CEP generation.
        if not self.csxs and self.version:
            self.csxs = {7: 4, 8: 5, 9: 6, 10: 6, 11: 6, 12: 8}.get(self.version[0])
        cep = "CEPServiceManager4" if self.csxs == 4 else "CEP"
        common = self.drive / "Program Files" / "Common Files"
        roaming = self.user / "AppData" / "Roaming" / "Adobe"
        # in the order in which CEP reads them; the first is where Adobe's installers put an extension
        self.cep_dirs = [self.drive / "Program Files (x86)" / "Common Files" / "Adobe" / cep / "extensions",
                         common / "Adobe" / cep / "extensions", roaming / cep / "extensions"]
        self.uxp = [Scope("all users", common / "Adobe" / "UXP", "$systemPlugins"),
                    Scope("user", roaming / "UXP", "$localPlugins",
                          [common / "Adobe" / "UXP" / "Plugins" / self.user.name / "External"])]
        self.vst3 = common / "VST3"
        self.media_core = self.drive / "Program Files" / "Adobe" / "Common" / "Plug-ins" / "7.0" / "MediaCore"
        self.temp = self.user / "AppData" / "Local" / "Temp"

    def shown(self, path):
        """A path for messages: C:\\... for one in drive_c, else as it is."""
        try:
            return "C:\\" + str(Path(path).relative_to(self.drive)).replace("/", "\\")
        except ValueError:
            return str(path)


def user_dir(drive):
    """The Windows user folder of the prefix (drive_c/users/<name>), as launch_premiere.sh takes it."""
    users = drive / "users"
    name = os.environ.get("USER") or os.environ.get("LOGNAME") or ""
    if not name:
        try:
            import getpass
            name = getpass.getuser()
        except (ImportError, KeyError, OSError):
            pass
    if name and (users / name).is_dir():
        return users / name
    try:
        found = [d for d in sorted(users.iterdir()) if d.is_dir() and not d.is_symlink()
                 and d.name not in ("Public", "All Users", "Default", "Default User")]
    except OSError:
        found = []
    return found[0] if len(found) == 1 else users / (name or "user")


def premiere_dir(drive):
    """The newest Premiere in the prefix, as common.sh takes it when PP_DIR is not set; None when there is none."""
    found = sorted((drive / "Program Files" / "Adobe").glob("Adobe Premiere Pro 20*"))
    found = [d for d in found if (d / "Adobe Premiere Pro.exe").is_file()]
    return found[-1] if found else None


def numbers(text):
    """The leading numbers of a version: "27.0.1" is (27, 0, 1), "25.0-beta" (25, 0)."""
    out = []
    for part in str(text or "").strip().split("."):
        m = re.match(r"\s*(\d+)", part)
        if not m:
            break
        out.append(int(m.group(1)))
        if m.end() != len(part):
            break
    return tuple(out)


def compare(a, b):
    """-1, 0 or 1 as version a is before, the same as or after version b (missing parts count as 0)."""
    n = max(len(a), len(b))
    a, b = tuple(a) + (0,) * (n - len(a)), tuple(b) + (0,) * (n - len(b))
    return (a > b) - (a < b)


def dotted(version, parts=3):
    version = tuple(version)
    return ".".join(str(n) for n in (version + (0,) * parts)[:max(parts, len(version))])


def in_range(version, spec):
    """Whether a version is in the range of a host in a CEP manifest: "[22.0,99.9]", "(22,27)", or "22.0" for that
    version and later. A bound counts the parts that it has: 27.0.1 is in [22,27]."""
    spec = re.sub(r"\s+", "", spec or "")
    if not spec or not version:
        return True
    m = re.fullmatch(r"([\[(])([^,]*),([^\])]*)([\])])", spec)
    if not m:
        low = numbers(spec)
        return not low or compare(version, low) >= 0
    low, high = numbers(m.group(2)), numbers(m.group(3))
    if low:
        c = compare(version, low)
        if c < 0 or (c == 0 and m.group(1) == "("):
            return False
    if high:
        c = compare(tuple(version)[:len(high)], high)
        if c > 0 or (c == 0 and m.group(4) == ")"):
            return False
    return True


def executable_version(path, *, product=True):
    """Read VS_FIXEDFILEINFO from the PE resource section without loading a 750 MiB executable."""
    try:
        with path.open("rb") as stream:
            if stream.read(2) != b"MZ":
                return ()
            stream.seek(60)
            stream.seek(struct.unpack("<I", stream.read(4))[0])
            header = stream.read(24)
            if len(header) != 24 or header[:4] != b"PE\0\0":
                return ()
            count = struct.unpack_from("<H", header, 6)[0]
            stream.seek(struct.unpack_from("<H", header, 20)[0], 1)
            for _ in range(min(count, 96)):
                section = stream.read(40)
                if section[:8] != b".rsrc\0\0\0":
                    continue
                size, start = struct.unpack_from("<II", section, 16)
                if not 32 <= size <= 64 * 1024 * 1024 or start + size > os.fstat(stream.fileno()).st_size:
                    return ()
                offset = start - start % mmap.ALLOCATIONGRANULARITY
                with mmap.mmap(stream.fileno(), start + size - offset, access=mmap.ACCESS_READ, offset=offset) as data:
                    tag = "VS_VERSION_INFO\0".encode("utf-16-le")
                    at = data.rfind(tag, start - offset)
                    if at < start - offset + 6:
                        return ()
                    length, value_size, kind = struct.unpack_from("<3H", data, at - 6)
                    fixed = (at + len(tag) + 3) & ~3
                    end = at - 6 + length
                    if kind or value_size != 52 or not fixed + value_size <= end <= len(data):
                        return ()
                    if data[fixed:fixed + 4] != b"\xbd\x04\xef\xfe":
                        return ()
                    # The low word comes first in each little-endian DWORD.
                    minor, major, _, patch = struct.unpack_from("<4H", data, fixed + (16 if product else 8))
                    return (major, minor, patch) if major else ()
    except (OSError, ValueError, struct.error):
        pass
    return ()


def premiere_version(pp_dir):
    """Some 26.5.2 packages ship only the BridgeTalk base version in AMT."""
    if not pp_dir:
        return ()
    try:
        text = (Path(pp_dir) / "AMT" / "application.xml").read_text(encoding="utf-8", errors="replace")
    except OSError:
        text = ""
    m = re.search(r'<Data key="ProductVersion">\s*([0-9]+(?:\.[0-9]+)*)', text)
    if m:
        return numbers(m.group(1))
    version = executable_version(Path(pp_dir) / "Adobe Premiere Pro.exe")
    if version:
        return version
    base = re.search(r'<Data key="Specifier">\s*premierepro-(\d+\.\d+)\s*</Data>', text)
    return numbers(base.group(1)) if base else ()


def cep_version(pp_dir):
    """Major file version of PlugPlug.dll, independently of Premiere's product version."""
    version = executable_version(Path(pp_dir) / "PlugPlug.dll", product=False) if pp_dir else ()
    return version[0] if version else None


def child(folder, *parts):
    """folder/parts with the case that the names have on the disk, as Windows finds them in any case; None when one is
    not there."""
    path = Path(folder)
    for part in parts:
        if (path / part).exists():
            path = path / part
            continue
        try:
            names = os.listdir(path)
        except OSError:
            return None
        match = next((n for n in names if n.lower() == part.lower()), None)
        if match is None:
            return None
        path = path / match
    return path


def local(tag):
    return tag.rsplit("}", 1)[-1] if isinstance(tag, str) else ""


def is_linked(path):
    """Whether launch_premiere.sh --ext-location put it there: a link, or a MediaCore folder of links."""
    return Path(path).is_symlink() or (Path(path) / LINK_MARKER).is_file()


# CEP extensions

def cep_manifest(folder=None, data=None):
    """What an extension's CSXS/manifest.xml says: {"id", "version", "name", "hosts": {host: version range}, "csxs":
    the version of CEP that it needs, "extensions": the ids of its extensions}, or {"error": ...} when the file cannot
    be read; None when there is no manifest. data: the bytes of the file, for one in a package."""
    if data is None:
        path = child(folder, "CSXS", "manifest.xml")
        if path is None or not path.is_file():
            return None
        try:
            data = path.read_bytes()
        except OSError as exc:
            return {"error": "its CSXS/manifest.xml cannot be read (%s)" % exc.strerror}
    try:
        root = ET.fromstring(data)
    except ET.ParseError:
        return {"error": "its CSXS/manifest.xml is not valid XML"}
    hosts, csxs, extensions = {}, (), []
    for node in root.iter():
        if local(node.tag) == "Host" and node.get("Name"):
            hosts[node.get("Name").strip().upper()] = node.get("Version", "")
        elif local(node.tag) == "RequiredRuntime" and (node.get("Name") or "").strip().upper() == "CSXS":
            csxs = numbers(node.get("Version"))
        elif local(node.tag) == "Extension" and node.get("Id") and node.get("Id").strip() not in extensions:
            extensions.append(node.get("Id").strip())
    bundle = (root.get("ExtensionBundleId") or "").strip()
    name = (root.get("ExtensionBundleName") or "").strip()
    if not name or name.startswith("%"):
        menus = (m.text.strip() for m in root.iter() if local(m.tag) == "Menu" and m.text and m.text.strip())
        name = next((m for m in menus if not m.startswith("%")), "") or bundle
    return {"id": bundle, "version": (root.get("ExtensionBundleVersion") or "").strip(), "name": name,
            "hosts": hosts, "csxs": csxs, "extensions": extensions}


def cep_fit(px, man):
    """Why this Premiere leaves the extension out, or None when it is for this Premiere."""
    if man.get("error"):
        return man["error"]
    hosts = man["hosts"]
    if PREMIERE_CEP not in hosts:
        return "not for Premiere: it is for %s" % (", ".join(sorted(hosts)) or "no app")
    if not in_range(px.version, hosts[PREMIERE_CEP]):
        return "for Premiere %s, and this one is %s" % (hosts[PREMIERE_CEP], dotted(px.version))
    if px.csxs and man["csxs"] and man["csxs"][0] > px.csxs:
        return "needs CEP %s, and this Premiere has CEP %d" % (dotted(man["csxs"], 2), px.csxs)
    return None


def signed_files(folder):
    """{path in the extension: (hash name, base64 digest)} of each file that META-INF/signatures.xml lists; None when
    the extension has no signature. Raises ValueError when the signature cannot be read."""
    path = child(folder, "META-INF", "signatures.xml")
    if path is None or not path.is_file():
        return None
    try:
        if path.stat().st_size > 64 << 20:
            raise ValueError("its signature file is too large")
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as exc:
        raise ValueError("its signature file cannot be read") from exc
    files = {}
    # the references of the manifest that the signature signs; "#PackageContents" names that manifest itself
    for ref in root.iter():
        uri = ref.get("URI") if local(ref.tag) == "Reference" else None
        if not uri or uri.startswith("#"):
            continue
        method = next((n.get("Algorithm", "") for n in ref if local(n.tag) == "DigestMethod"), "")
        value = next(((n.text or "").strip() for n in ref if local(n.tag) == "DigestValue"), "")
        files[urllib.parse.unquote(uri)] = (method.rsplit("#", 1)[-1].lower(), value)
    if not files:
        raise ValueError("its signature lists no files")
    return files


def check_signature(folder):
    """("unsigned" | "signed" | "changed", {"missing" | "changed" | "extra" | "unreadable": [...]}): changed when a
    file that the signature lists is missing or differs, or the extension has a file that it does not list (CEP
    refuses the extension then), or the signature cannot be read."""
    try:
        files = signed_files(folder)
    except ValueError as exc:
        return "changed", {"unreadable": [str(exc)]}
    if files is None:
        return "unsigned", {}
    top = os.path.realpath(folder)
    on_disk = {}
    for root, _dirs, names in os.walk(top):
        for name in names:
            rel = os.path.relpath(os.path.join(root, name), top).replace(os.sep, "/")
            on_disk[rel.lower()] = rel
    missing, changed, listed = [], [], set()
    for rel, (method, want) in sorted(files.items()):
        key = "/".join(p for p in rel.replace("\\", "/").split("/") if p not in ("", ".")).lower()
        listed.add(key)
        if key not in on_disk:
            missing.append(rel)
            continue
        digest = hashlib.new(method) if method in DIGESTS else None
        try:
            with open(os.path.join(top, on_disk[key]), "rb") as f:
                for block in iter(lambda: f.read(1 << 20), b""):
                    digest.update(block)
            same = base64.b64decode(want) == digest.digest()
        except (OSError, ValueError, AttributeError):
            same = False
        if not same:
            changed.append(rel)
    extra = sorted(rel for key, rel in on_disk.items() if key not in listed and key != SIGNATURE)
    problems = {k: v for k, v in (("missing", missing), ("changed", changed), ("extra", extra)) if v}
    return ("changed" if problems else "signed"), problems


def describe(problems):
    """The problems of check_signature in words."""
    out = list(problems.get("unreadable", []))
    for key, words in (("missing", "missing"), ("changed", "changed"), ("extra", "not in the signature")):
        names = problems.get(key) or []
        if names:
            out.append("%d file%s %s (%s%s)" % (len(names), "" if len(names) == 1 else "s", words,
                                                ", ".join(names[:3]), ", ..." if len(names) > 3 else ""))
    return "; ".join(out)


def fingerprint(folder):
    """A hash of the names, sizes and times of the files in a folder."""
    digest = hashlib.sha1()
    stack = [(os.path.realpath(folder), "")]
    while stack:
        root, prefix = stack.pop()
        with os.scandir(root) as entries:
            for entry in sorted(entries, key=lambda e: e.name):
                name = prefix + entry.name
                if entry.is_dir(follow_symlinks=False):
                    stack.append((entry.path, name + "/"))
                    continue
                st = entry.stat()
                # An installer can preserve size and mtime when replacing a file.
                line = "%s\0%d\0%d\0%d\0%d\n" % (name, st.st_size, st.st_mtime_ns, st.st_ctime_ns, st.st_ino)
                digest.update(line.encode("utf-8", "surrogateescape"))
    return digest.hexdigest()


def signature(folder, cache=None):
    """check_signature, with a cache (a dict) of its result for the fingerprint of the folder."""
    if child(folder, "META-INF", "signatures.xml") is None:
        return "unsigned", {}
    if cache is None:
        return check_signature(folder)
    try:
        key, mark = str(folder), fingerprint(folder)
    except OSError:
        # Never reuse a partial directory scan.
        return check_signature(folder)
    hit = cache.get(key)
    if isinstance(hit, dict) and hit.get("fingerprint") == mark and hit.get("state") in ("signed", "changed"):
        return hit["state"], hit.get("problems") or {}
    state, problems = check_signature(folder)
    cache[key] = {"fingerprint": mark, "state": state, "problems": problems}
    return state, problems


def cep_extensions(px):
    """(folder, manifest) of each extension in CEP's folders apart from Premiere's own."""
    out = []
    for top in px.cep_dirs:
        try:
            names = sorted(os.listdir(top))
        except OSError:
            continue
        for name in names:
            folder = top / name
            if name.startswith(".") or not folder.is_dir():
                continue
            man = cep_manifest(folder)
            if man is not None:
                out.append((folder, man))
    return out


def find_cep(px, bundle):
    """The folders of the extension with this bundle id in CEP's folders."""
    low = bundle.lower()
    return [folder for folder, man in cep_extensions(px) if (man.get("id") or "").lower() == low]


def debug_value(text, version):
    """PlayerDebugMode under HKCU\\Software\\Adobe\\CSXS.<version> in the text of user.reg, or None."""
    key = re.escape("[Software\\\\Adobe\\\\CSXS.%d]" % version)
    m = re.search(r"^" + key + r"[^\n]*\n(.*?)(?:\n\n|\Z)", text, re.M | re.S | re.I)
    if not m:
        return None
    m = re.search(r'^"PlayerDebugMode"="([^"]*)"', m.group(1), re.M | re.I)
    return m.group(1) if m else None


def debug_mode(px, text=None):
    """The CEP versions (CSXS.<n>) of this Premiere, and those of them with PlayerDebugMode "1" in user.reg."""
    versions = (px.csxs,) if px.csxs else CEP_VERSIONS
    if text is None:
        try:
            text = (px.root / "user.reg").read_text(encoding="utf-8", errors="replace")
        except OSError:
            text = ""
    return versions, [v for v in versions if debug_value(text, v) == "1"]


def debug_reg(versions):
    out = ["Windows Registry Editor Version 5.00", ""]
    for v in versions:
        out += ["[HKEY_CURRENT_USER\\Software\\Adobe\\CSXS.%d]" % v, '"PlayerDebugMode"="1"', ""]
    return "\r\n".join(out) + "\r\n"


def cep_refused(px):
    """The extensions (their ids, not the bundle's) whose signature CEP did not verify at the last start, from its log
    in the user's Temp."""
    found = []
    name = r"CEP%d-PPRO\.log" % px.csxs if px.csxs else r"CEP\d+-PPRO\.log"
    try:
        logs = [p for p in px.temp.iterdir() if re.fullmatch(name, p.name, re.I)]
    except OSError:
        return found
    for log in logs:
        try:
            with open(log, "rb") as f:
                text = f.read(32 << 20).decode("utf-8", "replace")
        except OSError:
            continue
        for ext in re.findall(r"Signature verification failed for extension (\S+)", text):
            if ext not in found:
                found.append(ext)
    return found


# UXP plug-ins

def uxp_manifest(folder=None, data=None):
    """A UXP plug-in's manifest.json as {"id", "version", "name", "hosts": {app: minVersion}}, or {"error": ...} when
    it cannot be read; None when there is none."""
    if data is None:
        path = child(folder, "manifest.json")
        if path is None or not path.is_file():
            return None
        try:
            data = path.read_bytes()
        except OSError:
            return {"error": "its manifest.json cannot be read"}
    try:
        man = json.loads(data.decode("utf-8-sig"))
    except (ValueError, UnicodeDecodeError):
        return {"error": "its manifest.json is not valid JSON"}
    if not isinstance(man, dict):
        return {"error": "its manifest.json is not a UXP manifest"}
    host = man.get("host")
    hosts = {}
    for h in host if isinstance(host, list) else [host]:
        if isinstance(h, dict) and isinstance(h.get("app"), str):
            hosts[h["app"].strip().lower()] = str(h.get("minVersion") or "")
    name = man.get("name")
    if isinstance(name, dict):
        name = name.get("default")
    plugin_id = str(man.get("id") or "")
    return {"id": plugin_id, "version": str(man.get("version") or ""),
            "name": name if isinstance(name, str) and name else plugin_id, "hosts": hosts}


def uxp_fit(px, man):
    """Why this Premiere leaves the plug-in out, or None when it is for this Premiere."""
    if man.get("error"):
        return man["error"]
    if PREMIERE_UXP not in man["hosts"]:
        return "not for Premiere: it is for %s" % (", ".join(sorted(man["hosts"])) or "no app")
    need = numbers(man["hosts"][PREMIERE_UXP])
    if px.version and need and compare(px.version, need) < 0:
        return "for Premiere %s and later, and this one is %s" % (man["hosts"][PREMIERE_UXP], dotted(px.version))
    return None


def read_list(path):
    """Adobe's list of UXP plug-ins as (its data, its entries); (None, None) when there is no list. Raises ValueError
    when UXP cannot read it."""
    try:
        raw = path.read_bytes()
    except FileNotFoundError:
        return None, None
    except OSError as exc:
        raise ValueError("%s cannot be read" % path.name) from exc
    try:
        data = json.loads(raw.decode("utf-8-sig"))
    except (ValueError, UnicodeDecodeError):
        raise ValueError("%s is not valid JSON" % path.name) from None
    if not isinstance(data, dict) or not isinstance(data.get("plugins"), list):
        raise ValueError("%s has no list of plug-ins" % path.name)
    return data, data["plugins"]


def write_list(path, data):
    tmp = path.with_name(STAGE + path.name)
    tmp.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
    os.replace(tmp, path)


def list_folder(px, entry):
    """The folder in the prefix that an entry of Adobe's list names, or None."""
    where = entry.get("path") if isinstance(entry, dict) else None
    if not isinstance(where, str):
        return None
    parts = [p for p in where.replace("/", "\\").split("\\") if p not in ("", ".")]
    if not parts or ".." in parts:
        return None
    bases = {"$localplugins": px.uxp[1].plugins, "$systemplugins": px.uxp[0].plugins, "c:": px.drive}
    base = bases.get(parts[0].lower())
    if base is None:
        return None
    return child(base, *parts[1:]) or base.joinpath(*parts[1:])


def list_entry(man, scope, folder):
    """The entry of Adobe's list for a plug-in folder in the External folder of a scope, in the form that UXP reads."""
    need = numbers(man["hosts"].get(PREMIERE_UXP)) or UXP_FIRST
    return {"hostMinVersion": dotted(need), "name": man["name"],
            "path": "%s\\External\\%s" % (scope.placeholder, folder.name), "pluginId": man["id"], "status": "enabled",
            "type": "uxp", "versionString": man["version"]}


def uxp_folders(folder):
    """(plug-in folder, manifest) of each UXP plug-in in a folder."""
    out = []
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        return out
    for name in names:
        path = Path(folder) / name
        if name.startswith(".") or not path.is_dir():
            continue
        man = uxp_manifest(path)
        if man is not None:
            out.append((path, man))
    return out


def uxp_plugins(px):
    """Each UXP plug-in of each scope: {"scope", "folder", "manifest", "entry" (of Adobe's list), "listed": None when
    the scope has no list, else whether the list names it, "error": why UXP cannot read the list}."""
    out = []
    for scope in px.uxp:
        error = None
        try:
            _data, entries = read_list(scope.list)
        except ValueError as exc:
            error, entries = str(exc), []
        listed = {}
        for entry in entries or []:
            folder = list_folder(px, entry)
            if folder is not None:
                listed[str(folder).lower()] = (folder, entry)
        seen = set()
        for top in scope.folders:
            for folder, man in uxp_folders(top):
                key = str(folder).lower()
                seen.add(key)
                entry = listed.get(key, (None, None))[1]
                out.append({"scope": scope, "folder": folder, "manifest": man, "entry": entry,
                            "listed": None if entries is None else entry is not None, "error": error})
        for key, (folder, entry) in listed.items():
            if key not in seen:
                man = uxp_manifest(folder) if folder.is_dir() else None
                out.append({"scope": scope, "folder": folder, "manifest": man, "entry": entry, "listed": True,
                            "error": error})
    return out


def sync_user_list(px):
    """Brings the user's list of UXP plug-ins, when there is one, in line with the plug-in folders in the user's
    External folder: a plug-in for this Premiere that the list leaves out is entered, an entry without hostMinVersion
    gets one, and an entry whose folder is gone goes. A list that UXP cannot read is renamed, so that UXP reads the
    folders. Returns the changes, one line each."""
    scope = px.uxp[1]
    changes = []
    try:
        data, entries = read_list(scope.list)
    except ValueError as exc:
        aside = scope.list.with_name("%s.unreadable-%s" % (scope.list.name, time.strftime("%Y%m%d-%H%M%S")))
        try:
            os.replace(scope.list, aside)
            changes.append("UXP: %s; it is now %s, and UXP loads each plug-in in %s" % (exc, aside.name,
                                                                                       px.shown(scope.external)))
        except OSError as err:
            changes.append("UXP: %s, and it could not be moved (%s)" % (exc, err.strerror))
        return changes
    if entries is None:
        return changes
    plugins = {str(f).lower(): (f, m) for f, m in uxp_folders(scope.external)}
    inside = str(scope.external).lower() + os.sep
    keep, ids, changed = [], set(), False
    for entry in entries:
        folder = list_folder(px, entry)
        key = str(folder).lower() if folder is not None else None
        if key and key.startswith(inside) and key not in plugins and not folder.is_dir():
            changes.append("UXP: %s taken out of the user's list (%s is gone)" % (entry.get("pluginId"), folder.name))
            changed = True
            continue
        if isinstance(entry, dict):
            if key in plugins and not entry.get("hostMinVersion"):
                entry["hostMinVersion"] = list_entry(plugins[key][1], scope, plugins[key][0])["hostMinVersion"]
                changes.append("UXP: %s got the hostMinVersion that UXP needs in the user's list" % entry.get("pluginId"))
                changed = True
            ids.add(str(entry.get("pluginId") or "").lower())
        plugins.pop(key, None)
        keep.append(entry)
    for _key, (folder, man) in sorted(plugins.items()):
        if man.get("error") or uxp_fit(px, man) or man["id"].lower() in ids:
            continue
        keep.append(list_entry(man, scope, folder))
        ids.add(man["id"].lower())
        changes.append("UXP: %s %s entered in the user's list (%s), which left it out" % (man["id"], man["version"],
                                                                                         px.shown(scope.list)))
        changed = True
    if changed:
        data["plugins"] = keep
        write_list(scope.list, data)
    return changes


# MediaCore and VST3 plug-ins

def media_core_items(px):
    """(entry, its .prm and .aex files) of each file or folder in MediaCore."""
    out = []
    try:
        names = sorted(os.listdir(px.media_core))
    except OSError:
        return out
    for name in names:
        path = px.media_core / name
        if name.startswith("."):
            continue
        if path.is_dir():
            found = [p for p in path.rglob("*") if p.suffix.lower() in MODULES]
        else:
            found = [path] if path.suffix.lower() in MODULES else []
        out.append((path, found))
    return out


def vst3_items(px):
    """Each VST3 plug-in (a .vst3 file or bundle) in the VST3 folder, up to three folders down."""
    out = []

    def walk(folder, depth):
        try:
            names = sorted(os.listdir(folder))
        except OSError:
            return
        for name in names:
            path = folder / name
            if name.startswith("."):
                continue
            if name.lower().endswith(".vst3"):
                out.append(path)
            elif path.is_dir() and depth < 3:
                walk(path, depth + 1)
    walk(px.vst3, 1)
    return out


def vst3_bundle(path):
    """The bundle folder (X.vst3) of a file X.vst3 in its Contents/<arch>-win folder, else the path itself."""
    path = Path(path)
    up = path.parent
    if (up.name.lower() in VST3_ARCHES and up.parent.name.lower() == "contents"
            and up.parent.parent.name.lower().endswith(".vst3")):
        return up.parent.parent
    return path


# Moving things in the prefix: what an install or a removal takes away goes to a backup folder

def rename_exchange(a, b):
    """Swaps two paths in one step (renameat2 RENAME_EXCHANGE); raises OSError."""
    import ctypes
    libc = ctypes.CDLL(None, use_errno=True)
    if not hasattr(libc, "renameat2"):
        raise OSError(errno.ENOSYS, "renameat2 is not available")
    if libc.renameat2(-100, os.fsencode(str(a)), -100, os.fsencode(str(b)), 2):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


def move(src, dst):
    """Moves a file, folder or link; to another file system by a copy."""
    try:
        os.rename(src, dst)
    except OSError as exc:
        if exc.errno != errno.EXDEV:
            raise
        if os.path.isdir(src) and not os.path.islink(src):
            shutil.copytree(src, dst, symlinks=True)
            shutil.rmtree(src)
        else:
            shutil.copy2(src, dst, follow_symlinks=False)
            os.unlink(src)


def remove_tree(path):
    if os.path.islink(path) or not os.path.isdir(path):
        os.unlink(path)
    else:
        shutil.rmtree(path)


class Backup:
    """A folder in plugin-backups that keeps what an install or a removal took away, and item.json, which says from
    where: install_plugin.py --restore puts it back and keeps what it replaces in the backup (a second restore undoes
    the first)."""

    def __init__(self, backups, label):
        import tempfile
        Path(backups).mkdir(mode=0o700, parents=True, exist_ok=True)
        label = re.sub(r"[^A-Za-z0-9._-]+", "-", label).strip("-")[:60] or "item"
        self.path = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-") + label + "-", dir=backups))
        self.items = []

    def slot(self):
        return self.path / str(len(self.items))

    def note(self, px, target, saved):
        self.items.append({"target": os.path.relpath(target, px.root), "saved": saved.name})
        (self.path / "item.json").write_text(json.dumps({"items": self.items}, indent=1) + "\n", encoding="utf-8")

    def keep(self, px, target):
        """Moves target into the backup (a missing target is noted: a restore then takes away what took its place)."""
        saved = self.slot()
        if os.path.lexists(target):
            move(target, saved)
        self.note(px, target, saved)


def is_item_backup(path):
    return (Path(path) / "item.json").is_file()


def restore(px, backup):
    """Swaps each item of a backup with what is in its place now. Returns (path, "restored" | "removed") for each
    path that it changed: removed when the backup noted that it was not there."""
    try:
        items = json.loads((Path(backup) / "item.json").read_text(encoding="utf-8"))["items"]
        items = [(Path(str(i["target"])), str(i["saved"])) for i in items]
    except (OSError, ValueError, KeyError, TypeError) as exc:
        raise ValueError("The backup's item.json cannot be read") from exc
    for rel, saved in items:
        if rel.is_absolute() or ".." in rel.parts or not rel.parts or not saved.isdigit():
            raise ValueError("The backup names a place outside the prefix")
    done = []
    for rel, saved in reversed(items):
        target, kept = px.root / rel, Path(backup) / saved
        here, there = os.path.lexists(target), os.path.lexists(kept)
        if here and there:
            try:
                rename_exchange(kept, target)
            except OSError:
                aside = target.with_name(STAGE + target.name)
                move(target, aside)
                move(kept, target)
                move(aside, kept)
        elif there:
            target.parent.mkdir(parents=True, exist_ok=True)
            move(kept, target)
        elif here:
            move(target, kept)
        else:
            continue
        done.append((target, "restored" if there else "removed"))
    sync_user_list(px)
    return done


def place(px, stage, target, backup):
    """Puts the staged file or folder in target's place in one step; what was there goes to the backup."""
    target.parent.mkdir(parents=True, exist_ok=True)
    saved = backup.slot()
    if os.path.lexists(target):
        try:
            rename_exchange(stage, target)
        except OSError:
            move(target, saved)
            os.rename(stage, target)
        else:
            move(stage, saved)
    else:
        os.rename(stage, target)
    backup.note(px, target, saved)


def stage_in(folder, name):
    folder.mkdir(parents=True, exist_ok=True)
    stage = folder / (STAGE + name)
    if os.path.lexists(stage):
        remove_tree(stage)
    return stage


# Packages

def unpack_zip(path, dest):
    """Unpacks a ZIP file (a .zxp or .ccx) into dest, a new folder: no path outside it, no link, no two names that
    Windows takes for one."""
    import zipfile
    try:
        zf = zipfile.ZipFile(path)
    except (OSError, zipfile.BadZipFile) as exc:
        raise ValueError("%s is not a ZIP package" % Path(path).name) from exc
    with zf:
        members, seen, total = [], set(), 0
        for info in zf.infolist():
            name = info.filename.replace("\\", "/")
            parts = [p for p in name.split("/") if p not in ("", ".")]
            if not parts:
                continue
            if name.startswith("/") or ".." in parts or ":" in parts[0]:
                raise ValueError("The package has a path outside its folder: %s" % info.filename)
            if stat.S_ISLNK(info.external_attr >> 16):
                raise ValueError("The package has a link: %s" % info.filename)
            if info.is_dir():
                continue
            key = "/".join(parts).lower()
            if key in seen:
                raise ValueError("The package has two files named %s" % "/".join(parts))
            seen.add(key)
            total += info.file_size
            members.append((info, parts))
        dest.mkdir(parents=True)
        if total > MAX_UNPACKED or total > shutil.disk_usage(dest).free:
            raise ValueError("Not enough space to unpack the package (%d MB)" % (total >> 20))
        for info, parts in members:
            target = dest.joinpath(*parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            try:
                with zf.open(info) as src, open(target, "xb") as out:
                    shutil.copyfileobj(src, out, 1 << 20)
            except (RuntimeError, zipfile.BadZipFile, EOFError, NotImplementedError) as exc:
                raise ValueError("The package cannot be unpacked (%s)" % exc) from exc


def read_member(package, name, kind):
    """A file of a ZIP package (its name in any case), or None."""
    import zipfile
    try:
        with zipfile.ZipFile(package) as zf:
            names = {n.replace("\\", "/").lower(): n for n in zf.namelist()}
            return zf.read(names[name]) if name in names else None
    except (OSError, zipfile.BadZipFile, RuntimeError, NotImplementedError) as exc:
        raise ValueError("%s cannot be read as a %s package (%s)" % (Path(package).name, kind, exc)) from exc


def refusal(label, why):
    return ("%s is %s. Nothing was changed." if why.startswith("not for") else "%s: %s. Nothing was changed.") % (
        label, why)


def check_destination(px, target):
    """A bundled installer must never follow links into another prefix or the host."""
    path = px.root
    for part in target.relative_to(px.root).parts:
        path /= part
        if part == ".." or path.is_symlink():
            raise ValueError("Refusing a linked destination: " + str(path))


def install_zxp(px, package, backups, *, user=False, companions=()):
    """Installs a CEP extension package (.zxp) where the extension is already, else in Program Files (x86)\\Common
    Files\\Adobe\\CEP\\extensions\\<bundle id>, where Adobe's installers put it.
    With user=True, new panels go in the user's roaming CEP directory. Companion files
    are (staged file, destination) pairs covered by the same backup as the panel."""
    data = read_member(package, "csxs/manifest.xml", "ZXP")
    if data is None:
        raise ValueError("%s has no CSXS/manifest.xml: it is not a CEP extension" % package.name)
    man = cep_manifest(data=data)
    if man.get("error"):
        raise ValueError("%s: %s" % (package.name, man["error"]))
    if not SAFE_ID.match(man["id"]):
        raise ValueError("%s has no usable ExtensionBundleId in its CSXS/manifest.xml" % package.name)
    label = "%s %s (%s)" % (man["name"], man["version"], man["id"])
    why = cep_fit(px, man)
    if why:
        raise ValueError(refusal(label, why))
    found = find_cep(px, man["id"])
    for folder in found:
        if is_linked(folder):
            raise ValueError("%s is linked from %s (launch_premiere.sh --ext-location); change it there"
                             % (px.shown(folder), os.path.realpath(folder)))
    old = cep_manifest(found[0]) if found else None
    default = px.cep_dirs[-1] if user else px.cep_dirs[0]
    target = found[0] if found else default / man["id"]
    if companions:
        for folder in found or [target]:
            check_destination(px, folder)
        if old and compare(numbers(old.get("version", "")), numbers(man["version"])) > 0:
            raise ValueError("A newer version of %s is already installed." % man["name"])
        for source, destination in companions:
            check_destination(px, destination)
            if not source.is_file() or (destination.exists() and not destination.is_file()):
                raise ValueError("Expected a file for %s" % destination.name)
    stage = stage_in(target.parent, target.name)
    try:
        unpack_zip(package, stage)
        state, problems = check_signature(stage)
        backup = Backup(backups, man["id"])
        try:
            for other in found[1:]:
                backup.keep(px, other)
            place(px, stage, target, backup)
            for source, destination in companions:
                place(px, source, destination, backup)
        except OSError:
            if backup.items:
                restore(px, backup.path)
            raise
    finally:
        if os.path.lexists(stage):
            remove_tree(stage)
    lines = ["Installed the extension %s in %s%s." % (label, px.shown(target), ", in place of version %s" % (
        old.get("version") or "?") if old else "")]
    if state != "signed":
        lines.append("%s: CEP opens it only with PlayerDebugMode, which the launcher turns on at the next start." % (
            "It has no signature" if state == "unsigned" else "Its files differ from its signature, " +
            describe(problems)))
    lines += ["Start Premiere and open it in Window > Extensions.",
              "Backup (install_plugin.sh --restore undoes the install): %s" % backup.path]
    return "\n".join(lines)


def install_ccx(px, package, backups):
    """Installs a UXP plug-in package (.ccx) in the user's External folder as <id>_<version>, in place of each version
    of it there, and enters it in the user's list of UXP plug-ins when there is one."""
    data = read_member(package, "manifest.json", "CCX")
    if data is None:
        raise ValueError("%s has no manifest.json: it is not a UXP plug-in" % package.name)
    man = uxp_manifest(data=data)
    if man.get("error"):
        raise ValueError("%s: %s" % (package.name, man["error"]))
    if not SAFE_ID.match(man["id"]) or not SAFE_ID.match(man["version"]):
        raise ValueError("%s has no usable id and version in its manifest.json" % package.name)
    label = "%s %s (%s)" % (man["name"], man["version"], man["id"])
    why = uxp_fit(px, man)
    if why:
        raise ValueError(refusal(label, why))
    scope = px.uxp[1]
    target = scope.external / ("%s_%s" % (man["id"], man["version"]))
    found = [f for top in scope.folders for f, m in uxp_folders(top) if (m.get("id") or "").lower() == man["id"].lower()]
    for folder in found:
        if is_linked(folder):
            raise ValueError("%s is a link to %s; change it there" % (px.shown(folder), os.path.realpath(folder)))
    replaced = [(uxp_manifest(f) or {}).get("version") or "?" for f in found]
    stage = stage_in(scope.external, target.name)
    try:
        unpack_zip(package, stage)
        backup = Backup(backups, man["id"])
        for other in found:
            if str(other).lower() != str(target).lower():
                backup.keep(px, other)
        place(px, stage, target, backup)
    finally:
        if os.path.lexists(stage):
            remove_tree(stage)
    lines = ["Installed the UXP plug-in %s in %s%s." % (label, px.shown(target), ", in place of version %s" % ", ".join(
        replaced) if replaced else "")]
    lines += sync_user_list(px)
    for plugin in uxp_plugins(px):
        other = plugin["manifest"] or {}
        if plugin["scope"] is px.uxp[0] and (other.get("id") or "").lower() == man["id"].lower():
            lines.append("It is installed for all users as well, in %s: remove one of the two." % px.shown(
                plugin["folder"]))
    lines += ["Start Premiere and open it in Window > UXP Plugins.",
              "Backup (install_plugin.sh --restore undoes the install): %s" % backup.path]
    return "\n".join(lines)


def install_copy(px, source, folder, backups):
    """Copies a file or folder into folder, in place of the one of the same name; returns (target, whether it
    replaced one, backup)."""
    target = folder / source.name
    if is_linked(target):
        raise ValueError("%s is a link to %s; it is left as it is" % (px.shown(target), os.path.realpath(target)))
    replaced = os.path.lexists(target)
    stage = stage_in(folder, source.name)
    try:
        if source.is_dir():
            shutil.copytree(source, stage, symlinks=False)
        else:
            shutil.copyfile(source, stage)
        backup = Backup(backups, source.name)
        place(px, stage, target, backup)
    finally:
        if os.path.lexists(stage):
            remove_tree(stage)
    return target, replaced, backup


def install_vst3(px, source, backups):
    """Installs a VST3 plug-in: a .vst3 file, or a .vst3 bundle folder (also when the file in its
    Contents\\<arch>-win folder is given)."""
    source = vst3_bundle(source)
    binary = source
    if source.is_dir():
        found = (child(source, "Contents", arch, source.name) for arch in VST3_ARCHES)
        binary = next((f for f in found if f is not None and f.is_file()), None)
        if binary is None:
            raise ValueError("%s has no Windows plug-in (Contents\\x86_64-win\\%s)" % (source.name, source.name))
    try:
        with open(binary, "rb") as f:
            head = f.read(2)
    except OSError as exc:
        raise ValueError("%s cannot be read (%s)" % (binary.name, exc.strerror)) from exc
    if head != b"MZ":
        raise ValueError("%s is not a Windows VST3 plug-in" % source.name)
    target, replaced, backup = install_copy(px, source, px.vst3, backups)
    return "\n".join([
        "Installed the VST3 plug-in %s in %s%s." % (source.name, px.shown(target), ", in place of the one there"
                                                    if replaced else ""),
        "Premiere lists it after Scan for Plug-Ins in Preferences > Audio > Audio Plug-in Manager.",
        "Backup (install_plugin.sh --restore undoes the install): %s" % backup.path])


def install_module(px, source, backups):
    """Installs a MediaCore plug-in file (.prm, .aex)."""
    path = px.root
    for part in px.media_core.relative_to(px.root).parts:
        path /= part
        if path.is_symlink():
            raise ValueError("Refusing a linked MediaCore path")
    with open(source, "rb") as f:
        head = f.read(2)
    if not head:
        raise ValueError("%s is empty" % source.name)
    if head != b"MZ":
        raise ValueError("Expected a Windows executable or plug-in")
    target = px.media_core / source.name
    if target.is_symlink():
        raise ValueError("Cannot replace a linked plug-in")
    if target.is_file() and same_file(source, target):
        raise ValueError("No new or updated MediaCore plug-ins found: %s is installed already" % source.name)
    target, replaced, backup = install_copy(px, source, px.media_core, backups)
    return "\n".join([
        "Installed the plug-in %s in %s%s." % (source.name, px.shown(target), ", in place of the one there"
                                               if replaced else ""),
        "Its effects are in the Effects panel after the next start of Premiere.",
        "Backup (install_plugin.sh --restore undoes the install): %s" % backup.path])


def same_file(a, b):
    try:
        if os.path.getsize(a) != os.path.getsize(b):
            return False
        with open(a, "rb") as f, open(b, "rb") as g:
            while True:
                x, y = f.read(1 << 20), g.read(1 << 20)
                if x != y:
                    return False
                if not x:
                    return True
    except OSError:
        return False


def install(px, package, backups):
    """Installs a .zxp, .ccx, .vst3, .prm or .aex; returns the message for the user."""
    package = Path(package)
    suffix = vst3_bundle(package).suffix.lower()
    if suffix == ".zxp":
        return install_zxp(px, package, backups)
    if suffix == ".ccx":
        return install_ccx(px, package, backups)
    if suffix == ".vst3":
        return install_vst3(px, package, backups)
    if suffix in MODULES:
        return install_module(px, package, backups)
    raise ValueError("Not an extension or plug-in package: %s" % package.name)


# What is installed

def inventory(px, cache=None, kinds=KINDS, mode=None):
    """Each extension and plug-in: {"kind", "id", "name", "version", "path", "state" (of a CEP signature), "fit" (why
    this Premiere leaves it out, or None), "loads", "note", "linked"}."""
    items = []
    _versions, on = mode or debug_mode(px)
    debug = ("it opens, PlayerDebugMode is on" if on
             else "CEP opens it only with PlayerDebugMode, which the launcher turns on at the next start")
    if "CEP" in kinds:
        extensions = cep_extensions(px)
        for folder, man in extensions:
            fit = cep_fit(px, man)
            state, problems = signature(folder, cache)
            if fit:
                note = fit
            elif state == "signed":
                note = "signed"
            elif state == "unsigned":
                note = "no signature: " + debug
            else:
                note = "its files differ from its signature, %s: %s" % (describe(problems), debug)
            others = [px.shown(f) for f, m in extensions if f != folder and man.get("id") and m.get("id") == man["id"]]
            if others:
                note += "; also in %s (CEP takes one of them)" % ", ".join(others)
            linked = is_linked(folder)
            if linked:
                note += "; linked from %s" % os.path.realpath(folder)
            items.append({"kind": "CEP", "id": man.get("id") or folder.name, "name": man.get("name") or folder.name,
                          "version": man.get("version", ""), "path": folder, "state": state, "fit": fit,
                          "loads": fit is None and (state == "signed" or bool(on)), "note": note, "linked": linked,
                          "extensions": man.get("extensions", [])})
    if "UXP" in kinds:
        for plugin in uxp_plugins(px):
            man, folder, entry, scope = plugin["manifest"], plugin["folder"], plugin["entry"] or {}, plugin["scope"]
            mine = scope is px.uxp[1]
            if man is None:
                items.append({"kind": "UXP", "id": str(entry.get("pluginId")), "name": str(entry.get("name")),
                              "version": str(entry.get("versionString") or ""), "path": folder, "state": "",
                              "fit": "missing", "loads": False, "linked": False,
                              "note": "%s names it, and %s has no plug-in" % (px.shown(scope.list),
                                                                             px.shown(folder))})
                continue
            fit = uxp_fit(px, man)
            loads = False
            if fit:
                note = fit
            elif plugin["error"]:
                note = "UXP cannot read %s (%s)%s" % (px.shown(scope.list), plugin["error"],
                                                      ": the launcher moves it out of the way" if mine else "")
            elif plugin["listed"] is False:
                note = "%s leaves it out%s" % (px.shown(scope.list), ": the launcher enters it"
                                               if mine and folder.parent == scope.external else "")
            elif entry.get("status") not in (None, "enabled"):
                note = "%s in %s" % (entry.get("status"), px.shown(scope.list))
            else:
                loads, note = True, "for %s" % ("the user" if mine else "all users")
            linked = is_linked(folder)
            if linked:
                note += "; linked from %s" % os.path.realpath(folder)
            items.append({"kind": "UXP", "id": man.get("id") or folder.name, "name": man.get("name") or folder.name,
                          "version": man.get("version", ""), "path": folder, "state": "", "fit": fit, "loads": loads,
                          "note": note, "linked": linked})
    if "MediaCore" in kinds:
        for entry, found in media_core_items(px):
            linked = is_linked(entry)
            if not found:
                note = "no .prm or .aex in it"
            elif entry.is_dir():
                note = "%d plug-in file%s" % (len(found), "" if len(found) == 1 else "s")
            else:
                note = "plug-in file"
            if linked:
                note += ", linked from %s" % (os.path.realpath(entry) if entry.is_symlink() else
                                              (entry / LINK_MARKER).read_text(errors="replace").strip())
            items.append({"kind": "MediaCore", "id": entry.name, "name": entry.name, "version": "", "path": entry,
                          "state": "", "fit": None, "loads": bool(found), "note": note, "linked": linked})
    if "VST3" in kinds:
        for path in vst3_items(px):
            items.append({"kind": "VST3", "id": path.name, "name": path.name, "version": "", "path": path,
                          "state": "", "fit": None, "loads": True, "linked": is_linked(path),
                          "note": "one added after Premiere's first start shows after Scan for Plug-Ins in the Audio "
                                  "Plug-in Manager"})
    return items


def remove(px, name, backups):
    """Moves an extension or plug-in into a backup (install_plugin.py --restore puts it back)."""
    low = name.strip().lower()
    hits = [i for i in inventory(px) if i["path"] is not None and os.path.lexists(i["path"])
            and low in (str(i["id"]).lower(), str(i["name"]).lower(), Path(i["path"]).name.lower())]
    if not hits:
        raise ValueError("Nothing named %s is installed (install_plugin.sh --list shows what is)" % name)
    if len({str(i["path"]) for i in hits}) > 1:
        raise ValueError("More than one item is named %s; give the name of its folder:\n%s" % (name, "\n".join(
            "  %s %s %s" % (i["kind"], i["id"], px.shown(i["path"])) for i in hits)))
    item = hits[0]
    if item["linked"]:
        raise ValueError("%s is linked from %s by launch_premiere.sh --ext-location, which links it again at each "
                         "start with that folder" % (px.shown(item["path"]), os.path.realpath(item["path"])))
    backup = Backup(backups, str(item["id"]))
    backup.keep(px, Path(item["path"]))
    what = {"CEP": "extension", "UXP": "UXP plug-in", "MediaCore": "MediaCore plug-in", "VST3": "VST3 plug-in"}
    lines = ["Removed the %s %s from %s." % (what[item["kind"]], " ".join(filter(None, [item["name"], item["version"]])),
                                              px.shown(item["path"]))]
    if item["kind"] == "UXP":
        lines += sync_user_list(px)
    if item["kind"] == "MediaCore":
        lines.append("Other files of its installer stay; its own uninstaller removes them.")
    lines.append("Backup (install_plugin.sh --restore puts it back): %s" % backup.path)
    return "\n".join(lines)


def report(px, cache=None):
    """The inventory as text."""
    versions, on = debug_mode(px)
    items = inventory(px, cache, mode=(versions, on))
    titles = {"CEP": "Extension panels (CEP), in Window > Extensions", "UXP": "UXP plug-ins, in Window > UXP Plugins",
              "MediaCore": "MediaCore plug-ins (effects, importers, exporters)", "VST3": "VST3 audio plug-ins"}
    out = ["Premiere %s%s, prefix %s" % (dotted(px.version) if px.version else "(version not known)",
                                         " with CEP %d" % px.csxs if px.csxs else "", px.root)]
    for kind in KINDS:
        group = [i for i in items if i["kind"] == kind]
        out += ["", titles[kind] + ":"]
        if not group:
            out.append("  none")
        for i in group:
            label = i["name"] if i["name"] == i["id"] else "%s (%s)" % (i["name"], i["id"])
            out.append("  %s %s%s" % ("ok" if i["loads"] else "--", label, " " + i["version"] if i["version"] else ""))
            out.append("     %s" % i["note"])
            out.append("     %s" % (px.shown(i["path"]) if i["path"] is not None else "?"))
    out += ["", "PlayerDebugMode (CSXS.%s): %s" % ("/".join(map(str, versions)), "on" if on else "off")]
    return "\n".join(out)


def check(px, out_reg, cache=None, registry=None):
    """Before a start (see the text of the module). Returns (lines for the log, whether OUT_REG was written)."""
    lines = sync_user_list(px)
    need, bundles = [], {}
    versions, on = debug_mode(px, registry)
    for item in inventory(px, cache, ("CEP", "UXP"), (versions, on)):
        lines.append("%s %s%s: %s" % (item["kind"], item["id"], " " + item["version"] if item["version"] else "",
                                      item["note"] if item["loads"] or item["fit"] else "not loaded, " + item["note"]))
        if item["kind"] == "CEP" and item["fit"] is None:
            if item["state"] in ("unsigned", "changed"):
                need.append(item["id"])
            for ext in item["extensions"]:
                bundles[ext] = item["id"]
    # CEP's log names the extensions of a bundle: those of an extension that is still there and not counted already
    refused = []
    unchecked = set(bundles.values()).difference(need)
    for ext in cep_refused(px) if unchecked and not on else ():
        if bundles.get(ext) and bundles[ext] not in need + refused:
            refused.append(bundles[ext])
            lines.append("CEP: %s was refused at the last start (Signature verification failed in CEP's log)" %
                         bundles[ext])
    missing = [v for v in versions if v not in on]
    if (need or refused) and missing:
        Path(out_reg).write_text(debug_reg(missing), encoding="ascii", newline="")
        lines.append("CEP: PlayerDebugMode=1 for CSXS.%s, for %s" % ("/".join(map(str, missing)),
                                                                     ", ".join(need + refused)))
        return lines, True
    return lines, False


def settled(px, lines, wrote, registry):
    """"CSXS DEBUG" when check() gives the same lines at the next start for as long as launch/prepare.c finds the same
    files, PlayerDebugMode and no refusal in CEP's log; None when it changed something or read other files."""
    if wrote or not px.csxs or any(re.match(r"(CEP|UXP): ", line) for line in lines):
        return None
    for scope in px.uxp:
        try:
            _data, entries = read_list(scope.list)
        except ValueError:
            return None
        for entry in entries or []:
            # A list can name a folder anywhere on C:, which the helper does not look at.
            folder = list_folder(px, entry)
            if folder is not None and scope.plugins not in folder.parents:
                return None
    return "%d %d" % (px.csxs, bool(debug_mode(px, registry)[1]))


def load_cache(path):
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def save_cache(path, cache):
    path = Path(path)
    tmp = path.with_name(STAGE + path.name)
    try:
        tmp.write_text(json.dumps(cache, sort_keys=True), encoding="utf-8")
        os.replace(tmp, path)
    except OSError:
        pass


def check_cached(px, out_reg, path, registry=None):
    cache = load_cache(path) if path else None
    before = cache.copy() if cache is not None else None
    result = check(px, out_reg, cache, registry)
    if cache is not None:
        current = {k: v for k, v in cache.items() if os.path.isdir(k)}
        if current != before or not Path(path).is_file():
            save_cache(path, current)
    return result


def main(argv):
    if len(argv) == 3 and argv[1] == "version":
        print(".".join(map(str, premiere_version(argv[2]))))
        return 0
    if len(argv) == 4 and argv[1] == "list":
        print(report(Prefix(argv[2], argv[3])))
        return 0
    if len(argv) in (5, 6) and argv[1] in ("check", "launch-check"):
        px = Prefix(argv[2], argv[3])
        lines, wrote = check_cached(px, argv[4], argv[5] if len(argv) == 6 else None)
        launch = argv[1] == "launch-check"
        print("\n".join(lines) if lines else "extensions: none apart from Premiere's own",
              file=sys.stderr if launch else sys.stdout)
        if launch:
            print(".".join(map(str, px.version)))
        return 0 if wrote else 1
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except (OSError, ValueError) as exc:
        print("premiere_extensions.py: %s" % exc, file=sys.stderr)
        sys.exit(2)
