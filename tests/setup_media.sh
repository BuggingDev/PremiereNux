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
