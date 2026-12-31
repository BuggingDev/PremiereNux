# Media in a private Bubblewrap session

The optional Linux media view lists directories and files that Premiere Pro 2027 imports or
`scripts/prepare_media.py` converts on demand. These include video, sound, pictures, subtitles, captions,
projects, graphics, LUTs and camera card metadata. Motion Bro can also read `.mbr` files via drag and drop
or *Select a Package*. Applying transitions in Premiere requires a Premiere-compatible pack.

The view filters by file name and hides other file types, dotfiles, symlinks and special files. Only mount
trees you intend to share. Wine sees the ordinary Linux paths through Z: and any additional Wine drive letters.

Build the helper on Linux with the FUSE 3 development files, pkg-config and a C compiler. The host needs
`/dev/fuse`, `fusermount3` and `openat2`. Run `bash media-view/build.sh` in the checkout. The example below
is for a Bash wrapper that already runs PremiereNux in a private Bubblewrap home. Keep the executable and
wrapper outside the guest's writable directories.

```bash
view=$(mktemp -d "$XDG_RUNTIME_DIR/premiere-media.XXXXXXXX") || exit 1
cleanup_media() {
    if mountpoint -q "$view"; then fusermount3 -u "$view" || return; fi
    rmdir "$view"
}
trap cleanup_media EXIT
/path/to/PremiereNux/media-view/media-view -o ro,auto_cache,auto_unmount "$view" || exit 1
for dir in /mnt /media /run/media "$HOME/Pictures" "$HOME/Videos"; do
    if [[ -d "$dir" && ! -L "$dir" ]]; then
        args+=(--ro-bind-try "$view$dir" "$dir")
    fi
done
```

Pass `"${args[@]}"` after the base mounts to bwrap. Wait for bwrap so the wrapper can unmount the view.
Put any direct read-only bindings for high-bitrate source folders after the view. Bind a separate, writable
directory on an SSD for projects and prepared media. If its parent is read-only, create the directory on
the host first. For example, if `$HOME/Videos/Editing` exists, a wrapper could add the following.

```bash
args+=(--bind "$HOME/Videos/Editing" "$HOME/Videos/Editing"
       --setenv PRNUX_MEDIA_OUTPUT "$HOME/Videos/Editing/Compatible"
       --setenv PRNUX_MEDIA_SOCKET /tmp/premierenux-media.sock)
```

## Automatic conversion on drop

Use a **private** `--tmpfs /tmp` for the socket. Each session needs its own socket. Install the current
`scripts/` and helpers with `./update.sh` (the worker, `launch/media.c`, is built with libxcb's headers). The guest
needs FFmpeg, ffprobe, Python 3 and the Wine X11 driver. Leave the drop fix enabled. Omit both variables to disable conversion.

Drop video or images onto the Project panel of an open, saved project. The Wine helper offers Unicode
file drops to a local worker. It waits up to 120 ms for a queue decision. Conversion runs separately while
Premiere stays interactive. The worker checks the window, project title, geometry and focus before offering
the result at the original position. Keep the panel layout in place and avoid another drag until completion.
If the destination changes, look for prepared copies in the output folder. Compatible originals remain at
their original paths. The worker logs to `media.log` alongside the launcher's other logs. A wrapper may supply
a private FIFO in `PRNUX_MEDIA_STATUS` for status codes.

The worker remembers native inputs by path, size and modification time. A change to any of those invalidates
the entry. File > Import makes its own editing copies of the types that Premiere does not import
([docs/media.md](../docs/media.md#files-that-premiere-does-not-import)), in `PRNUX_MEDIA_OUTPUT` too. Mixed
drops containing folders or unrecognized extensions, very large lists (over 128 KiB of Wine format data),
timeouts and unavailable workers pass directly to Wine. Corrupt, encrypted or unsupported inputs can fail.
Some formats require a separate manual conversion. Use `scripts/prepare_media.py` for the manual path. The
initial conversion of long videos takes time and can use substantial disk space.

Tests cover the filtered mount, Wine's file list and queue handshake, native pass-through, remuxed video,
multiple audio tracks and cache invalidation. Run `tests/media_view.sh`, `tests/media_drop.sh` and
`tests/prepare_media.sh`. A Premiere 2027 check on a virtual KWin/Xwayland display imported a mixed drop of
243 items from three NTFS disks. This included H.264, AV1, VP9, WebM, WebP, JPEG and PNG sources.
