#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Starts a companion app (scripts/companion_apps.py: a Windows program that installs plug-ins) in Premiere's prefix:
#   run_app.sh ID [ARG...]      e.g. run_app.sh misterhorse
# The menu entry hands it the link that the browser opens after sign-in; a second start passes it to the running app.
# Its output goes to $PRNUX_LOG_DIR/<ID>_<time>.log.
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/common.sh"
if [ $# -lt 1 ]; then
    echo "usage: run_app.sh ID [ARG...]; IDs: misterhorse" >&2
    exit 2
fi
id=$1
shift
if ! exe=$(python3 -I "$HERE/companion_apps.py" exe "$id" 2>&1); then
    echo "$exe" >&2
    command -v notify-send > /dev/null 2>&1 && notify-send -t 5000 Premiere "$exe"
    exit 1
fi
prnux_env
mkdir -p "$PRNUX_LOG_DIR"
log="$PRNUX_LOG_DIR/${id}_$(date +%Y%m%d-%H%M%S).log"
cd "$WINEPREFIX/drive_c"
# Browser sign-in callbacks go straight to the running Product Manager.
if [[ $id == misterhorse && $# == 0 && ${PRNUX_COMPOSER:-1} == 1 && -f $PRNUX_HOME/composer/composer.py ]]; then
    exec python3 -I "$PRNUX_HOME/composer/composer.py" manager wine "$exe" > "$log" 2>&1
fi
exec wine "$exe" "$@" > "$log" 2>&1
