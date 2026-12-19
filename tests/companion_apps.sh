#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks scripts/companion_apps.py without Wine: the registry file, the apps it finds in a prefix, their menu entries
# (with the handler of their sign-in links) and the paths that run_app.sh starts.
set -eu
cd "$(dirname "$0")/.."
t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
export WINEPREFIX="$t/prefix" XDG_DATA_HOME="$t/data" XDG_CONFIG_HOME="$t/config"
mkdir -p "$WINEPREFIX/drive_c" "$XDG_CONFIG_HOME"
tool="python3 -I scripts/companion_apps.py"

# the registry file: UTF-16 with a BOM, Premiere's keys for its version, Wine's settings for the app and its helper
PP_DIR="$WINEPREFIX/drive_c/Program Files/Adobe/Adobe Premiere Pro 2027" $tool registry "$t/a.reg"
head -c 2 "$t/a.reg" | od -An -tx1 | grep -q "ff fe"
iconv -f UTF-16 -t UTF-8 "$t/a.reg" | tr -d '\r' > "$t/a.txt"
grep -qx 'Windows Registry Editor Version 5.00' "$t/a.txt"
grep -qxF '[HKEY_LOCAL_MACHINE\SOFTWARE\Adobe\Premiere Pro\27.0]' "$t/a.txt"
grep -qxF '"InstallPath"="C:\\Program Files\\Adobe\\Adobe Premiere Pro 2027\\"' "$t/a.txt"
grep -qxF '"PluginInstallPath"="C:\\Program Files\\Adobe\\Common\\Plug-ins\\7.0\\MediaCore\\"' "$t/a.txt"
grep -qxF '[HKEY_LOCAL_MACHINE\SOFTWARE\Adobe\Premiere Pro\CurrentVersion]' "$t/a.txt"
grep -qxF '"Plug-InsDir"="C:\\Program Files\\Adobe\\Common\\Plug-ins\\7.0\\MediaCore\\"' "$t/a.txt"
for exe in ProductManager.exe MisterHorseReportIssue.exe; do
    grep -qxF "[HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\$exe\\DllOverrides]" "$t/a.txt"
done
test "$(grep -c '^"dxgi"="builtin"$' "$t/a.txt")" = 2
# 2024 gives 24.0; a folder of another name gives no Premiere keys, the app settings stay
PP_DIR="/x/Adobe Premiere Pro 2024" $tool registry "$t/b.reg"
iconv -f UTF-16 -t UTF-8 "$t/b.reg" | grep -qF 'Premiere Pro\24.0]'
PP_DIR="/x/Premiere" $tool registry "$t/c.reg"
if iconv -f UTF-16 -t UTF-8 "$t/c.reg" | grep -qF 'Adobe\Premiere Pro'; then exit 1; fi
iconv -f UTF-16 -t UTF-8 "$t/c.reg" | grep -qF 'AppDefaults\ProductManager.exe'

# no app in the prefix: nothing found, no entry, and run_app.sh's lookup says how to install it
test -z "$($tool found)"
test -z "$($tool entries)"
if $tool exe misterhorse 2> "$t/err"; then exit 1; fi
grep -q "install_plugin.sh" "$t/err"
if $tool exe nosuchapp 2> /dev/null; then exit 1; fi

# with its program in the prefix: found, an entry that starts run_app.sh and takes misterhorsepm:// links
pm="$WINEPREFIX/drive_c/Program Files/Mister Horse Product Manager"
mkdir -p "$pm"
printf 'MZ' > "$pm/ProductManager.exe"
test "$($tool found)" = misterhorse
test "$($tool exe misterhorse)" = 'C:\Program Files\Mister Horse Product Manager\ProductManager.exe'
entry="$XDG_DATA_HOME/applications/premierenux-app-misterhorse.desktop"
test "$($tool entries)" = "$entry"
scripts=$(cd scripts && pwd -P)
grep -qxF "Exec=\"$scripts/run_app.sh\" misterhorse %u" "$entry"
grep -qxF 'MimeType=x-scheme-handler/misterhorsepm;' "$entry"
if command -v xdg-mime > /dev/null 2>&1; then
    grep -qxF 'x-scheme-handler/misterhorsepm=premierenux-app-misterhorse.desktop' "$XDG_CONFIG_HOME/mimeapps.list"
fi
# the app gone: its entry goes, another file of that name is left alone
rm "$pm/ProductManager.exe"
$tool entries > /dev/null
test ! -e "$entry"
echo "[Desktop Entry]" > "$entry"
$tool entries > /dev/null
test -e "$entry"
bash -n scripts/run_app.sh
echo "Companion app tests passed"
