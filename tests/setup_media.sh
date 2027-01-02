#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp/bin:$PATH" XDG_DATA_HOME="$tmp/user data" WINEPREFIX="$tmp/runtime"
media="$tmp/Adobe Media"
mkdir -p "$media/setup" "$tmp/bin"
touch "$media/setup/SET-UP.exe"
cat > "$tmp/bin/wine" <<'MOCK'
#!/bin/bash
set -eu
[[ $1 == ./SET-UP.exe && -f $1 && $WINEPREFIX == "$XDG_DATA_HOME"/premierenux-setup/pfx.* ]]
case ${MODE:-} in fail) exit 1 ;; cancel) exit 0 ;; esac
app="$WINEPREFIX/drive_c/Program Files/Adobe/Adobe Premiere Pro 2026"
mkdir -p "$app"
echo mock > "$app/Adobe Premiere Pro.exe"
MOCK
printf '#!/bin/bash\n[[ $1 == -w && ${MODE:-} != busy ]]\n' > "$tmp/bin/wineserver"
chmod +x "$tmp/bin/"*
# install.sh refuses root, also for a dry run (which changes nothing): as root, its `id -u` gets another answer
mkdir -p "$tmp/user"
if [ "$(id -u)" = 0 ]; then
    printf '#!/bin/bash\n[ "$*" = -u ] && { echo 1000; exit; }\nexec %q "$@"\n' "$(command -v id)" > "$tmp/user/id"
    chmod +x "$tmp/user/id"
fi
installer() { PATH="$tmp/user:$PATH" ./install.sh "$@"; }
installer --setup "$media" --dry-run > /dev/null
[[ ! -e $XDG_DATA_HOME ]]
touch "$media/Set-up.exe"
if installer --setup "$media" --dry-run &>/dev/null; then exit 1; fi
if installer --setup "$media/setup" --windows "$tmp" --dry-run &>/dev/null; then exit 1; fi
source scripts/setup_media.sh
say() { :; }
die() { exit 1; }
ask_yn() { return 0; }
have() { command -v "$1" >/dev/null; }
DRY=0
for MODE in fail cancel busy; do
    export MODE
    if (setup_media "$media/setup"); then exit 1; fi
done
unset MODE
setup_media "$media/setup/SET-UP.exe"
[[ $OPT_PP == "$OPT_WIN/Program Files/Adobe/Adobe Premiere Pro 2026" ]]
[[ -s "$OPT_PP/Adobe Premiere Pro.exe" && $WINEPREFIX == "$tmp/runtime" ]]
# ZIPs: of Adobe's setup, of a Premiere folder alone, of a copied Windows drive, and ones that have to be refused.
make_zip() { # ZIP NAME...
    python3 -I - "$@" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    for name in sys.argv[2:]:
        z.writestr(name, "mock")
PY
}
HERE=$PWD
make_zip "$tmp/Setup Media.zip" "Premiere/SET-UP.exe" "Premiere/products/PPRO/AdobePremierePro27All.zip" "readme.txt"
(setup_media "$tmp/Setup Media.zip"; [[ $OPT_PP == */drive_c/* && ! -e $SETUP_UNPACKED/zip/readme.txt ]])
make_zip "$tmp/folder.ZIP" "Adobe Premiere Pro.exe" "Plug-Ins/a.prm"
(setup_media "$tmp/folder.ZIP"; [[ -s $OPT_PP/Plug-Ins/a.prm ]])
python3 -I - "$tmp/empty.zip" << 'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("P/Adobe Premiere Pro.exe", "x")
    for name in ("P/Required/", "P/Required/data/", "Other/"):
        z.writestr(name, "")
PY
(setup_media "$tmp/empty.zip"; [[ -d $OPT_PP/Required/data && ! -e $SETUP_UNPACKED/zip/Other ]])
make_zip "$tmp/drive.zip" "C/Program Files/Adobe/Adobe Premiere Pro 2026/Adobe Premiere Pro.exe" "C/Windows/System32/a.dll" "D/other"
(setup_media "$tmp/drive.zip"; [[ -s ${OPT_PP%/Program Files/Adobe/*}/Windows/System32/a.dll && ! -e $SETUP_UNPACKED/zip/D ]])
make_zip "$tmp/evil.zip" "a/Set-up.exe" "a/../../../evil"
make_zip "$tmp/two.zip" "a/Set-up.exe" "b/Set-up.exe"
make_zip "$tmp/none.zip" "a/readme.txt"
head -c 100 "$tmp/folder.ZIP" > "$tmp/broken.zip"
for bad in evil two none broken; do
    if (setup_media "$tmp/$bad.zip") 2> /dev/null; then echo "accepted $bad.zip" >&2; exit 1; fi
done
[[ ! -e $tmp/evil && -z $(find "$XDG_DATA_HOME/premierenux-setup" -name 'media.*') ]]
id=$(setup_media_id "$tmp/drive.zip"); [[ -n $id && $id == "$(setup_media_id "$tmp/drive.zip")" ]]
[[ -z $(setup_media_id "$tmp/missing.zip") ]]
# Simulate a broker left running after setup, with and without an active installer.
(
    export WINEPREFIX="${OPT_WIN%/drive_c}"
    printf 'AdobeIPCBroker.' > "/proc/$BASHPID/comm"
    broker_pid=$BASHPID
    prnux_prefix_pids() { echo "$broker_pid"; }
    if setup_broker_idle; then exit 1; fi
    mkdir -p "$OPT_PP/AMT"
    echo mock > "$OPT_PP/AMT/application.xml"
    setup_broker_idle
    prnux_prefix_pids() { echo "$broker_pid"; echo "$$"; }
    if setup_broker_idle; then exit 1; fi
)
echo "Setup media tests passed"
