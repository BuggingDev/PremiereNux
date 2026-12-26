#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Update an existing installation from this checkout, without network access.
set -eu
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/scripts/common.sh"
exec python3 -IB "$HERE/tools/update.py" "$@"
