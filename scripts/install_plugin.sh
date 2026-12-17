#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/common.sh"
exec python3 -I "$HERE/install_plugin.py" "$@"
