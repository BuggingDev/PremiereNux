#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/common.sh"
case "${1:-}" in
    --influx)
        [ "$#" -eq 2 ] || { echo "Usage: $0 --influx PACKAGE" >&2; exit 2; }
        exec python3 -IB "$HERE/influx.py" --prefix "$WINEPREFIX" --install "$2" ;;
    --remove-influx)
        [ "$#" -eq 1 ] || exit 2
        exec python3 -IB "$HERE/influx.py" --prefix "$WINEPREFIX" --remove ;;
esac
exec python3 -I "$HERE/install_plugin.py" "$@"
