#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks prnux_locale_fix (scripts/common.sh), the locale that the launcher gives Premiere: en_US.UTF-8 in place of a
# tr_TR one when en_US.UTF-8 is installed, unless PRNUX_LOCALE_FIX=0 (from the environment or the settings file). Wine
# takes the Windows locale and code page from LC_CTYPE, so LC_ALL, then LC_CTYPE, then LANG decide. Stand-ins for
# `locale -a` list the installed locales.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/with" "$tmp/without"
printf '#!/bin/sh\nprintf "C\\nC.utf8\\nen_US.utf8\\nPOSIX\\ntr_TR.utf8\\n"\n' > "$tmp/with/locale"
printf '#!/bin/sh\nprintf "C\\nC.utf8\\nPOSIX\\ntr_TR.utf8\\n"\n' > "$tmp/without/locale"
chmod +x "$tmp/with/locale" "$tmp/without/locale"

# fix with|without [VAR=VALUE...]: what prnux_locale_fix prints with these variables, the other locale ones unset
fix() {
    local locales=$1
    shift
    env -u LC_ALL -u LC_CTYPE -u LANG -u PRNUX_LOCALE_FIX PRNUX_CONFIG="$tmp/none.conf" PATH="$tmp/$locales:$PATH" "$@" \
        bash -c '. scripts/common.sh && prnux_locale_fix'
}
[ "$(fix with LANG=tr_TR.UTF-8)" = en_US.UTF-8 ]
[ "$(fix with LC_ALL=tr_TR.UTF-8 LANG=de_DE.UTF-8)" = en_US.UTF-8 ]
[ "$(fix with LANG=en_US.UTF-8 LC_CTYPE=tr_TR.UTF-8)" = en_US.UTF-8 ]
[ -z "$(fix with LANG=tr_TR.UTF-8 LC_CTYPE=de_DE.UTF-8)" ]
[ -z "$(fix with LANG=de_DE.UTF-8)" ]
[ -z "$(fix with)" ]
[ -z "$(fix with LANG=tr_TR.UTF-8 PRNUX_LOCALE_FIX=0)" ]
[ -z "$(fix without LANG=tr_TR.UTF-8)" ]
printf 'PRNUX_LOCALE_FIX=0\n' > "$tmp/off.conf"
[ -z "$(fix with LANG=tr_TR.UTF-8 PRNUX_CONFIG="$tmp/off.conf")" ]
[ "$(fix with LANG=tr_TR.UTF-8 PRNUX_CONFIG="$tmp/off.conf" PRNUX_LOCALE_FIX=1)" = en_US.UTF-8 ]

# the launcher exports what it prints as LANG and LC_ALL
grep -qxF 'LOCALE_FIX=$(prnux_locale_fix)' scripts/launch_premiere.sh
grep -qxF '[ -n "$LOCALE_FIX" ] && export LANG="$LOCALE_FIX" LC_ALL="$LOCALE_FIX"' scripts/launch_premiere.sh
echo "Locale tests passed"
