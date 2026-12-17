#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# premiere_ext.py tests on made-up prefixes and a Windows root, without Wine.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
drive="$tmp/drive_c"
u="$drive/users/me"
src="$tmp/src"
mc="$drive/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore"
cep="$u/AppData/Roaming/Adobe/CEP/extensions"
mkdir -p "$u" "$src/MediaCore/BorisFX/Sapphire Plug-ins" "$src/MediaCore/MisterHorse" \
    "$src/exts/com.example.One/CSXS" "$src/exts/com.example.Two/csxs" \
    "$src/single/CSXS" "$src/plugin/BorisFX/Sapphire Plug-ins" \
    "$src/source/Voukoder" "$src/other/Voukoder2/Voukoder" \
    "$src/adobe/CEP/extensions/Third/CSXS"
touch "$src/MediaCore/BorisFX/Sapphire Plug-ins/S_Blur.aex" \
      "$src/MediaCore/VoukoderR2.prm" "$src/MediaCore/.hidden" \
      "$src/exts/com.example.One/CSXS/manifest.xml" \
      "$src/exts/com.example.Two/csxs/manifest.xml" \
      "$src/single/CSXS/manifest.xml" \
      "$src/plugin/BorisFX/Sapphire Plug-ins/S_Blur.aex" \
      "$src/source/Voukoder/Voukoder.prm" \
      "$src/other/Voukoder2/Voukoder/Voukoder.prm" \
      "$src/adobe/CEP/extensions/Third/CSXS/manifest.xml"
run() { python3 scripts/premiere_ext.py "$u" "$@"; }

# MediaCore: plug-in folders are real directories with linked files; files are linked by name
run "$src/MediaCore" > /dev/null
[[ -d "$mc/BorisFX" && ! -L "$mc/BorisFX" ]]
[[ $(cat "$mc/BorisFX/.premierenux-source") == "$src/MediaCore/BorisFX" ]]
[[ -L "$mc/BorisFX/Sapphire Plug-ins/S_Blur.aex" ]]
[[ -d "$mc/MisterHorse" && ! -L "$mc/MisterHorse" ]]
[[ -L "$mc/VoukoderR2.prm" ]]
[[ ! -e "$mc/.hidden" ]]

# CEP extension folders keep directory links
run "$src/MediaCore" "$src/exts" > /dev/null
[[ -L "$cep/com.example.One" && -L "$cep/com.example.Two" ]]
run "$src/single" "$src/plugin" > /dev/null
[[ -L "$cep/single" ]]
[[ -d "$mc/plugin" && ! -L "$mc/plugin" && -L "$mc/plugin/BorisFX/Sapphire Plug-ins/S_Blur.aex" ]]
run "$src/source/Voukoder/Voukoder.prm" > /dev/null
[[ -L "$mc/Voukoder.prm" ]]
run "$src/adobe" > /dev/null
[[ -L "$cep/Third" ]]

# A second run changes nothing; another source replaces the folder
out=$(run "$src/MediaCore" "$src/exts")
[[ $out == *"plugin already linked: $mc/BorisFX"* && $out == *"extension already linked: $cep/com.example.One"* ]]
run "$src/other/Voukoder2/Voukoder" > /dev/null
[[ -d "$mc/Voukoder" && $(cat "$mc/Voukoder/.premierenux-source") == "$src/other/Voukoder2/Voukoder" ]]
ln -sfn "$src/other/Voukoder2/Voukoder" "$mc/Voukoder"
run "$src/source/Voukoder" > /dev/null
[[ -d "$mc/Voukoder" && ! -L "$mc/Voukoder" && $(cat "$mc/Voukoder/.premierenux-source") == "$src/source/Voukoder" ]]
touch "$src/source/Voukoder/Second.prm"
run "$src/source/Voukoder" > /dev/null
[[ -L "$mc/Voukoder/Second.prm" ]]

# A real file or folder with the name stays; missing and empty locations fail
mkdir -p "$src/clash/MediaCore/Real" "$mc/Real" "$src/empty"
touch "$src/clash/MediaCore/New.prm"
if run "$src/clash/MediaCore" > /dev/null 2> "$tmp/err"; then echo "clash should fail"; exit 1; fi
[[ -d "$mc/Real" && ! -L "$mc/Real" ]] && grep -q 'there is a file or folder of that name' "$tmp/err"
[[ -L "$mc/New.prm" ]]
if run "$tmp/nope" > /dev/null 2> "$tmp/err"; then echo "missing should fail"; exit 1; fi
if run "$src/empty" > /dev/null 2> "$tmp/err"; then echo "empty should fail"; exit 1; fi

# A Windows root: plug-ins, extensions, support folders and a Windows user's AppData
win="$tmp/win"
wmc="$win/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore"
mkdir -p "$win/Windows" "$wmc/BorisFX/Sapphire Plug-ins" \
    "$win/Program Files/BorisFX/Sapphire 2024 Adobe/lib64" "$win/Program Files/Voukoder" \
    "$win/ProgramData/BorisFX/Sapphire" "$win/ProgramData/GenArts/rlm" \
    "$win/Program Files (x86)/Common Files/Adobe/CEP/extensions/SysExt/CSXS" \
    "$win/Users/bob/AppData/Roaming/Adobe/CEP/extensions/UserExt/CSXS" \
    "$win/Users/bob/AppData/Local/BorisFX/SapphireAE"
touch "$wmc/BorisFX/Sapphire Plug-ins/S_Distort.aex" "$wmc/VoukoderR2.prm" \
      "$win/Program Files/Voukoder/voukoder.dll" \
      "$win/Program Files (x86)/Common Files/Adobe/CEP/extensions/SysExt/CSXS/manifest.xml" \
      "$win/Users/bob/AppData/Roaming/Adobe/CEP/extensions/UserExt/CSXS/manifest.xml" \
      "$win/Users/bob/AppData/Local/BorisFX/SapphireAE/x.log"
printf '...Version 2024.51 (17.51)...' > "$win/Program Files/BorisFX/Sapphire 2024 Adobe/lib64/sapphire_ae.dll"
drive2="$tmp/prefix2/drive_c"
u2="$drive2/users/me"
mkdir -p "$u2" "$tmp/prefix2"
run2() { python3 scripts/premiere_ext.py "$@" ; }
run2 "$u2" "$win" > /dev/null
mc2="$drive2/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore"
[[ -d "$mc2/BorisFX" && -L "$mc2/BorisFX/Sapphire Plug-ins/S_Distort.aex" && -L "$mc2/VoukoderR2.prm" ]]
[[ -L "$u2/AppData/Roaming/Adobe/CEP/extensions/SysExt" && -L "$u2/AppData/Roaming/Adobe/CEP/extensions/UserExt" ]]
[[ -L "$drive2/Program Files/BorisFX" && -L "$drive2/Program Files/Voukoder" ]]
[[ -L "$drive2/ProgramData/BorisFX" && -L "$drive2/ProgramData/GenArts" ]]
[[ -L "$u2/AppData/Local/BorisFX" ]]

# --register with a stand-in wine: Voukoder's COM server and Sapphire's registry entries
mkdir -p "$tmp/bin"
cat > "$tmp/bin/wine" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_WINE_LOG"
for a; do last=$a; done
if [ "$1" = regedit ]; then cat "$last" >> "$FAKE_WINE_LOG"; fi
exit 0
SH
chmod +x "$tmp/bin/wine"
printf 'REGISTRY\n' > "$tmp/prefix2/system.reg"
: > "$tmp/fake.wine.log"
PATH="$tmp/bin:$PATH" FAKE_WINE_LOG="$tmp/fake.wine.log" \
    python3 scripts/premiere_ext.py --register "$u2" "$win" > /dev/null
grep -Fq 'regsvr32 /s C:\Program Files\Voukoder\voukoder.dll' "$tmp/fake.wine.log"
grep -Fq 'Sapphire AE\2024.51' "$tmp/fake.wine.log"
grep -Fq '"ConfigDir"="C:\\Program Files\\BorisFX\\Sapphire 2024 Adobe"' "$tmp/fake.wine.log"
grep -Fq 'RlmLicensePath' "$tmp/fake.wine.log"
printf '%s\n' '[Software\\BorisFX\\Sapphire AE\\2024.51]' \
    '[Software\\Classes\\CLSID\\{E9661BFA-4B8E-4217-BCD8-24074D75000B}]' > "$tmp/prefix2/system.reg"
: > "$tmp/fake.wine.log"
PATH="$tmp/bin:$PATH" FAKE_WINE_LOG="$tmp/fake.wine.log" \
    python3 scripts/premiere_ext.py --register "$u2" "$win" > /dev/null
[[ ! -s "$tmp/fake.wine.log" ]]

# The 2026.5 layout has no vendor folder under MediaCore.
mv "$wmc/BorisFX/Sapphire Plug-ins" "$wmc/"
rmdir "$wmc/BorisFX"
drive3="$tmp/prefix3/drive_c"
mkdir -p "$drive3/users/me"
: > "$tmp/fake.wine.log"
PATH="$tmp/bin:$PATH" FAKE_WINE_LOG="$tmp/fake.wine.log" \
    python3 scripts/premiere_ext.py --register "$drive3/users/me" "$win" > /dev/null
[[ -L "$drive3/Program Files/Adobe/Common/Plug-ins/7.0/MediaCore/Sapphire Plug-ins/S_Distort.aex" ]]
[[ -L "$drive3/Program Files/BorisFX" && -L "$drive3/ProgramData/BorisFX" ]]
grep -Fq 'Sapphire AE\2024.51' "$tmp/fake.wine.log"

echo "Premiere extensions tests passed"
