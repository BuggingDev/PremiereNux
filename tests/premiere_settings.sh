#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# premiere_settings.py on a made-up prefix: new files, files as Premiere writes them, a second run that changes nothing,
# a latency the user chose, the one for the runner's winmm.dll, the switches that turn it off, broken files, Premiere 27,
# Premiere 25 and an older Premiere.
set -eu
unset PRNUX_PLAYBACK_BUFFER
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
u="$tmp/users/me"
app="$u/AppData/Roaming/Adobe/Premiere Pro/26.0"
prefs="$u/Documents/Adobe/Premiere Pro/26.0/Profile-me/Adobe Premiere Pro Prefs"
run() { python3 scripts/premiere_settings.py "$u" "${1-26.0}"; }
run_mme() { python3 scripts/premiere_settings.py "$u" "$1" "$2"; }  # run_mme VERSION MME_MS
check_prefs() {  # check_prefs GPU_UI MME_LATENCY [ENTRY_THAT_MUST_STAY]
    python3 - "$prefs" "$@" <<'PY'
import json, sys, xml.etree.ElementTree as ET
path, gpu, latency = sys.argv[1], sys.argv[2], int(sys.argv[3])
props = ET.parse(path).getroot().find('./Preferences[@ObjectID="1"]/Properties')
assert props.find('MZ.Prefs.UseGpuAcceleration').text == gpu, 'GPU interface'
setup = json.loads(props.find('App.Prefs.AudioHardwareSetup').text)
assert [c['abe.io.audio.mme.latency'] for c in setup['abe.io.audio.classes'] if 'abe.io.audio.mme.latency' in c] == [latency]
for name in sys.argv[4:]:
    assert props.find(name) is not None, name
PY
}

# Nothing there yet (the first start): every file is created with the settings alone
run > /dev/null
grep -q $'^DS.DisableDirectXDisplay\ttrue\tfalse\r$' "$app/Debug Database.txt"
grep -q $'^NewMasking.ForceSoftwareMode\ttrue\tfalse\r$' "$app/Debug Database.txt"
[[ $(cat "$app/SCRPriorState.json") == '{"last_match_job":"","warn_matches":[],"show_issues_at_startup":false}' ]]
check_prefs false 30
grep -q '<BE.Prefs.MediaIntelligence.AnalyzeImportedMediaForMISO>false</BE' "$prefs"  # a new install: analysis off
[[ -z $(run) ]]

# Files as Premiere writes them: values change in place, Premiere's own entries and line ends stay
printf 'A.Key\t1\t1\r\r\nDS.DisableDirectXDisplay\tfalse\tfalse\r\r\nPlayer.RedrawAfterResizeDelayMs\t250\t250\r\r\n' \
    > "$app/Debug Database.txt"
printf '{"last_match_job":"x","warn_matches":["jira:DVAAP-3358"]}' > "$app/SCRPriorState.json"
setup='{"abe.io.audio.classes":[{"abe.io.audio.class.default":true,"abe.io.audio.class.id":1835885856,"abe.io.audio.mme.latency":200,"abe.io.audio.mme.outputdevicename":"System Default - Hoparlör (PulseAudio Output)"}],"abe.io.audio.outputonly":false}'
cat > "$prefs" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<PremiereData Version="3">
	<Preferences ObjectRef="1"/>
	<Preferences ObjectID="1" ClassID="f06902ec-e637-4744-a586-c26202143e36" Version="30">
		<Properties Version="1">
			<text.panel.ui.check.spelling>true</text.panel.ui.check.spelling>
			<MZ.Prefs.UseGpuAcceleration>true</MZ.Prefs.UseGpuAcceleration>
			<App.Prefs.AudioHardwareSetup>$setup</App.Prefs.AudioHardwareSetup>
		</Properties>
	</Preferences>
</PremiereData>
EOF
run > /dev/null
grep -q $'^A.Key\t1\t1\r\r$' "$app/Debug Database.txt"
grep -q $'^DS.DisableDirectXDisplay\ttrue\tfalse\r\r$' "$app/Debug Database.txt"
grep -q $'^Player.RedrawAfterResizeDelayMs\t25\t250\r\r$' "$app/Debug Database.txt"
grep -q $'^GF.DisableAcceleratedDisplay\ttrue\tfalse\r\r$' "$app/Debug Database.txt"
[[ $(grep -c 'DS.DisableDirectXDisplay' "$app/Debug Database.txt") == 1 ]]
[[ $(cat "$app/SCRPriorState.json") == '{"last_match_job":"x","warn_matches":["jira:DVAAP-3358"],"show_issues_at_startup":false}' ]]
check_prefs false 30 text.panel.ui.check.spelling
grep -q '"System Default - Hoparlör (PulseAudio Output)"' "$prefs"  # written as UTF-8, as Premiere does
if grep -q AnalyzeImportedMediaForMISO "$prefs"; then exit 1; fi  # media analysis is the user's in a file Premiere wrote
[[ -z $(run) ]]

# A latency the user chose in Premiere stays
sed -i 's/"abe.io.audio.mme.latency":30/"abe.io.audio.mme.latency":80/' "$prefs"
[[ -z $(run) ]]
check_prefs false 80
[[ -z $(run_mme 26.0 20) ]]
check_prefs false 80

# With wine-speed/'s winmm.dll the launcher asks for 20 ms: it replaces 30 and Premiere's 200, and gives way to 30 again
# with another winmm.dll; any other latency stays
sed -i 's/"abe.io.audio.mme.latency":80/"abe.io.audio.mme.latency":30/' "$prefs"
[[ $(run_mme 26.0 20) == *"MME latency 20 ms"* ]]
check_prefs false 20 text.panel.ui.check.spelling
[[ -z $(run_mme 26.0 20) ]]
[[ $(run) == *"MME latency 30 ms"* ]]
check_prefs false 30
sed -i 's/"abe.io.audio.mme.latency":30/"abe.io.audio.mme.latency":200/' "$prefs"
run_mme 26.0 20 > /dev/null
check_prefs false 20
sed -i 's/"abe.io.audio.mme.latency":20/"abe.io.audio.mme.latency":25/' "$prefs"
[[ -z $(run_mme 26.0 20) && -z $(run) ]]
check_prefs false 25
sed -i 's/"abe.io.audio.mme.latency":25/"abe.io.audio.mme.latency":80/' "$prefs"

# The switches: PRNUX_PREMIERE_SETTINGS=0 and PRNUX_SCR_DIALOG=1 leave their files alone
sed -i 's/<MZ.Prefs.UseGpuAcceleration>false/<MZ.Prefs.UseGpuAcceleration>true/' "$prefs"
printf '{}' > "$app/SCRPriorState.json"
[[ -z $(PRNUX_PREMIERE_SETTINGS=0 PRNUX_SCR_DIALOG=1 run) ]]
check_prefs true 80
[[ $(cat "$app/SCRPriorState.json") == '{}' ]]

# Broken files are left as they are, and the other steps still run
printf 'not json' > "$app/SCRPriorState.json"
printf '<PremiereData><Properties Version="1">' > "$prefs"
out=$(run)
[[ $out == *"left as is"* && $(cat "$app/SCRPriorState.json") == 'not json' ]]
[[ $(cat "$prefs") == '<PremiereData><Properties Version="1">' ]]
ls "$app" "$(dirname "$prefs")" | grep -q '\.tmp$' && exit 1

# Premiere 25: two monitor entries in the Debug Database, and the interface setting only in a preferences file that
# Premiere wrote (no audio setting, media analysis left alone)
a25="$u/AppData/Roaming/Adobe/Premiere Pro/25.0"
p25="$u/Documents/Adobe/Premiere Pro/25.0/Profile-me/Adobe Premiere Pro Prefs"
run 25.0 > /dev/null
grep -q $'^DS.DisableDirectXDisplay\ttrue\tfalse\r$' "$a25/Debug Database.txt"
grep -q $'^Player.DirectXAcceleratedRenderer\tfalse\ttrue\r$' "$a25/Debug Database.txt"
[[ $(wc -l < "$a25/Debug Database.txt") == 2 && ! -e "$p25" && ! -e "$a25/SCRPriorState.json" ]]
mkdir -p "$(dirname "$p25")"
cat > "$p25" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<PremiereData Version="3">
	<Preferences ObjectRef="1"/>
	<Preferences ObjectID="1" ClassID="f06902ec-e637-4744-a586-c26202143e36" Version="29">
		<Properties Version="1">
			<MZ.Prefs.UseGpuAcceleration>true</MZ.Prefs.UseGpuAcceleration>
		</Properties>
	</Preferences>
</PremiereData>
EOF
run 25.0 > /dev/null
grep -q '<MZ.Prefs.UseGpuAcceleration>false</MZ.Prefs.UseGpuAcceleration>' "$p25"
if grep -q -e AudioHardwareSetup -e AnalyzeImportedMediaForMISO "$p25"; then exit 1; fi
[[ -z $(run 25.0) ]]

# Premiere 27 (2027) gets every setting of 26, in its own folders
v27="$u/AppData/Roaming/Adobe/Premiere Pro/27.0"
p27="$u/Documents/Adobe/Premiere Pro/27.0/Profile-me/Adobe Premiere Pro Prefs"
[[ -n $(run 27.0) ]]
grep -q $'^DS.DisableDirectXDisplay\ttrue\tfalse\r$' "$v27/Debug Database.txt"
[[ $(cat "$v27/SCRPriorState.json") == '{"last_match_job":"","warn_matches":[],"show_issues_at_startup":false}' ]]
prefs="$p27" check_prefs false 30
grep -q '<BE.Prefs.MediaIntelligence.AnalyzeImportedMediaForMISO>false</BE' "$p27"
[[ -z $(run 27.0) ]]
rm "$p27"
[[ $(run_mme 27.0 20) == *"MME output at 20 ms"* ]]
prefs="$p27" check_prefs false 20

# Only the requested Premiere 27 queue changes. Preserve the current values on ordinary starts.
db="$v27/Debug Database.txt"
! grep -Eq '^(PlayerMain|SpeculativePrefetcher)\.' "$db" || exit 1
printf 'PlayerMain.MaxQueuedFrames\t360\t300\r\r\n' >> "$db"
[[ -z $(PRNUX_PLAYBACK_BUFFER=invalid run_mme 27.0 20) ]]
grep -q $'^PlayerMain.MaxQueuedFrames\t360\t300\r\r$' "$db"
PRNUX_PLAYBACK_BUFFER=1 run_mme 27.0 20 >/dev/null
grep -q $'^PlayerMain.MaxQueuedFrames\t600\t300\r\r$' "$db"
grep -q $'^PlayerMain.MaxOutstandingPendingAheadOfPlayback\t96\t16\r\r$' "$db"
grep -q $'^SpeculativePrefetcher.OverrideSpeculativePrefetchDistance\t300\t0\r\r$' "$db"
grep -q $'^SpeculativePrefetcher.OverrideOutstandingPrefetchesStopped\t16\t0\r\r$' "$db"
[[ -z $(PRNUX_PLAYBACK_BUFFER=1 run_mme 27.0 20) && -z $(run_mme 27.0 20) ]]
PRNUX_PLAYBACK_BUFFER=0 run_mme 27.0 20 >/dev/null
grep -q $'^PlayerMain.MaxQueuedFrames\t300\t300\r\r$' "$db"
grep -q $'^PlayerMain.MaxOutstandingPendingAheadOfPlayback\t16\t16\r\r$' "$db"
grep -q $'^SpeculativePrefetcher.OverrideSpeculativePrefetchDistance\t0\t0\r\r$' "$db"
grep -q $'^SpeculativePrefetcher.OverrideOutstandingPrefetchesStopped\t0\t0\r\r$' "$db"
[[ $(grep -Ec '^(PlayerMain|SpeculativePrefetcher)\.' "$db") == 4 ]]
PRNUX_PLAYBACK_BUFFER=1 run 26.0 >/dev/null
! grep -Eq '^(PlayerMain|SpeculativePrefetcher)\.' "$app/Debug Database.txt" || exit 1

# Opt in to lower preview resolution. Keep user settings on ordinary launches.
for divisor in 2 4 1; do
    PRNUX_PREVIEW_DIVISOR=$divisor run_mme 27.0 20 > /dev/null
    for mode in Playback Scrubbing; do
        grep -Fq "<MZ.Sequence.${mode}FractionalResolution>$divisor<" "$p27"
    done
    [[ -z $(PRNUX_PREVIEW_DIVISOR=$divisor run_mme 27.0 20) ]]
    [[ -z $(PRNUX_PREVIEW_DIVISOR=3 run_mme 27.0 20) ]]
    [[ -z $(run_mme 27.0 20) ]]
done

# An older Premiere (24.0): only a start-up report state that Premiere wrote changes; with an unknown version that file
# changes in every folder
old="$u/AppData/Roaming/Adobe/Premiere Pro/24.0"
mkdir -p "$old"
[[ -z $(run 24.0) && ! -e "$old/SCRPriorState.json" && ! -e "$old/Debug Database.txt" ]]
printf '{"a":1}' > "$old/SCRPriorState.json"
run 24.0 > /dev/null
[[ $(cat "$old/SCRPriorState.json") == '{"a":1,"last_match_job":"","warn_matches":[],"show_issues_at_startup":false}' ]]
printf '{"b":1}' > "$old/SCRPriorState.json"
run '' > /dev/null
[[ $(cat "$old/SCRPriorState.json") == '{"b":1,"last_match_job":"","warn_matches":[],"show_issues_at_startup":false}' ]]

# The profile of the Windows user is created even when another one exists; that other one changes only when it has prefs
rm -r "$u/Documents"
mkdir -p "$u/Documents/Adobe/Premiere Pro/26.0/Profile-me.old" "$u/Documents/Adobe/Premiere Pro/26.0/Profile-CreativeCloud-x"
touch "$u/Documents/Adobe/Premiere Pro/26.0/Profile-CreativeCloud-x/Adobe Premiere Pro Prefs"
out=$(run)
check_prefs false 30
[[ -z $(ls "$u/Documents/Adobe/Premiere Pro/26.0/Profile-me.old") ]]
[[ $out == *"left as is: $u/Documents/Adobe/Premiere Pro/26.0/Profile-CreativeCloud-x/Adobe Premiere Pro Prefs"* ]]
[[ ! -s "$u/Documents/Adobe/Premiere Pro/26.0/Profile-CreativeCloud-x/Adobe Premiere Pro Prefs" ]]  # not Premiere's: left alone
echo "Premiere settings tests passed"
