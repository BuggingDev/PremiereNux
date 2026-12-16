#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
root="$tmp/YENİ KLİPLER"
cache="$tmp/cache"
project="$root/Deneme.prproj"
masks="$root/Deneme Masks"
file=48543a1e-5a0d-4423-a3f7-6b6fec532264.prmf
run_cache() { python3 -I scripts/mask_cache.py "$1" "$root" "$cache"; }
mkdir -p "$masks"
printf 'v1' > "$project"
printf 'original' > "$masks/$file"
run_cache save
mv "$masks" "$tmp/original"
printf 'v2' > "$project"
run_cache restore
test ! -e "$masks"
printf 'v1' > "$project"
run_cache restore
diff -r "$tmp/original" "$masks"
printf 'user edit' > "$masks/$file"
run_cache restore
test "$(cat "$masks/$file")" = 'user edit'
mv "$masks" "$tmp/edited"
ln -s "$tmp/edited" "$masks"
run_cache restore
test -L "$masks"
unlink "$masks"
printf 'broken' > "$cache/$(basename "$cache"/*.zip)"
run_cache restore
test ! -e "$masks"
mkdir "$masks"
ln -s "$tmp/original/$file" "$masks/$file"
printf 'v3' > "$project"
run_cache save
test "$(find "$cache" -type f | wc -l)" -eq 1
echo 'mask_cache: passed'
