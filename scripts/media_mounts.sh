# SPDX-License-Identifier: GPL-3.0-or-later
# Source from a Bash wrapper on the host, before bwrap. Keep the list and this script outside the guest's writable home.
# prnux_media_mounts ARRAY_NAME LIST_FILE appends read-only mounts, preserving the paths of file manager drops.
prnux_media_mounts() {
    local -n _prnux_mount_args=$1
    local file=$2 dir path
    [ -f "$file" ] || return 0
    while IFS= read -r dir || [ -n "$dir" ]; do
        dir=${dir%$'\r'}
        dir=${dir%/}
        case "$dir" in
            /mnt/?*|/media/?*|/run/media/?*) ;;
            ""|"#"*) continue ;;
            *) printf 'Ignoring media directory outside the mount roots: %s\n' "$dir" >&2; continue ;;
        esac
        # Skip unplugged disks and paths redirected to another directory, including symlinks on removable media.
        path=$(realpath -e -- "$dir" 2> /dev/null) || continue
        if [ "$path" != "$dir" ] || [ ! -d "$dir" ] || [ ! -x "$dir" ] || [ ! -r "$dir" ]; then
            printf 'Ignoring redirected or unreadable media directory: %s\n' "$dir" >&2
            continue
        fi
        _prnux_mount_args+=(--ro-bind-try "$dir" "$dir")
    done < "$file"
}
