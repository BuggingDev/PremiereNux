#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# A healthy server should only be queried once per command. A server with no outputs is unusable.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PRNUX_HOME="$tmp/app" XDG_RUNTIME_DIR=$tmp PRNUX_CONFIG=/nonexistent PATH="$tmp:$PATH"
. scripts/common.sh
cat > "$tmp/pactl" <<'PROBE'
#!/bin/bash
printf '%s %s\n' "${PULSE_SERVER:-default}" "$*" >> "$XDG_RUNTIME_DIR/calls"
case "${PULSE_SERVER:-}" in
    down) exit 1 ;;
    empty) exit 0 ;;
esac
case "$*" in
    info) [ "${LC_ALL:-}" = C ] || exit 1; printf 'Server Name: Test (PipeWire)\nServer Version: 1\n' ;;
    'list short sinks') printf '0 output\n1 headphones\n' ;;
    *) exit 1 ;;
esac
PROBE
chmod +x "$tmp/pactl"
for server in "" explicit empty down; do
    export PULSE_SERVER=$server
    : > "$tmp/calls"
    prnux_audio_setup
    want=default
    if [ "$server" = explicit ]; then want=explicit; fi
    [ "$PRNUX_AUDIO" = ok ]
    [ "${PULSE_SERVER:-default}" = "$want" ]
    [ "$(grep -c "^$want " "$tmp/calls")" -eq 2 ]
    [ "$PRNUX_AUDIO_INFO" = "Test (PipeWire), 2 output(s), server ${PULSE_SERVER:-by default}" ]
done
mkdir -p "$PRNUX_HOME/lib"
helper="$PRNUX_HOME/lib/premierenux-audio"
printf '#!/bin/bash\necho "Native, 1 output(s)"\n' > "$helper"
chmod +x "$helper"
: > "$tmp/calls"
export PULSE_SERVER=explicit
prnux_audio_setup
[ "$PRNUX_AUDIO_INFO" = 'Native, 1 output(s), server explicit' ]
[ ! -s "$tmp/calls" ]
PRNUX_NATIVE_LAUNCH=0 prnux_audio_setup
[ "$(wc -l < "$tmp/calls")" = 2 ]
printf '#!/bin/bash\nexit 127\n' > "$helper"
prnux_audio_setup
[ "$(wc -l < "$tmp/calls")" = 4 ]
printf '#!/bin/bash\nexit 1\n' > "$tmp/pactl"
export PULSE_SERVER=original
if prnux_audio_setup; then exit 1; fi
[ "$PRNUX_AUDIO" = none ] && [ -z "$PRNUX_AUDIO_INFO" ] && [ "$PULSE_SERVER" = original ] || exit 1
echo 'audio_setup: passed'
