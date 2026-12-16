#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
. scripts/media_mounts.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
args=(--unshare-net)
prnux_media_mounts args "$tmp/missing"
[ "${#args[@]}" = 1 ]
# Exercise the real directory checks in a temporary mount namespace, without touching any host disk.
if ! command -v bwrap > /dev/null || ! bwrap --ro-bind / / --dev /dev --tmpfs /mnt true 2>/dev/null; then
    echo "media_mounts: skipped mount test (no working bwrap)"
    exit 0
fi
mkdir -p "$tmp/disk/!YENİ KLİPLER" "$tmp/disk/second"
ln -s /etc "$tmp/disk/link"
touch "$tmp/disk/file"
printf '%s\n' '# optional disks' '' /mnt/absent /etc /mnt/disk/link /mnt/disk/../disk /mnt/disk/file > "$tmp/list"
printf '/mnt/disk/!YENİ KLİPLER/\r\n/mnt/disk/second' >> "$tmp/list"
bwrap --ro-bind / / --dev /dev --tmpfs /mnt --ro-bind "$tmp/disk" /mnt/disk bash -eu -s "$tmp/list" <<'CHECK'
. scripts/media_mounts.sh
args=(--unshare-net)
prnux_media_mounts args "$1"
[ "${#args[@]}" = 7 ]
[ "${args[0]}" = --unshare-net ]
[ "${args[1]}" = --ro-bind-try ] && [ "${args[4]}" = --ro-bind-try ] || exit 1
[ "${args[2]}" = '/mnt/disk/!YENİ KLİPLER' ]
[ "${args[2]}" = "${args[3]}" ]
[ "${args[5]}" = /mnt/disk/second ]
[ "${args[5]}" = "${args[6]}" ]
CHECK
echo 'media_mounts: passed'
