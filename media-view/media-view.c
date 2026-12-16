/* SPDX-License-Identifier: GPL-3.0-or-later
 * A read-only view for a Bubblewrap launcher. Enumerate on demand, without
 * walking the disks at startup. Only explicitly bound subtrees reach Wine.
 */
#define _GNU_SOURCE
#define FUSE_USE_VERSION 35
#include <fuse.h>
#include <linux/openat2.h>
#include <sys/syscall.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int root;

static int media(const char *path)
{
    static const char *const suffixes[] = {
        "mp4","mov","m4v","mxf","mkv","webm","avi","m2ts","mts","mpg","mpeg","vob","flv","3gp","wmv",
        "m2v","m2t","mpv","r3d","braw","ari","dv","mpe","ogv","ts",
        "png","jpg","jpeg","jpe","jfif","bmp","tif","tiff","gif","webp","avif","heic","heif","jxl","psd",
        "psb","tga","exr","dpx","dng","cr2","nef","arw","ico","hdr","svg","ai",
        "aac","m4a","flac","wav","mp3","ogg","opus","aif","aiff","wma","ac3","mka","weba",NULL
    };
    const char *ext = strrchr(path, '.');
    if (ext) for (int i = 0; suffixes[i]; ++i)
        if (!strcasecmp(ext + 1, suffixes[i])) return 1;
    return 0;
}

/* No symlink traversal, even if a path changes between listing and open. */
static int resolve(const char *path, int flags)
{
    struct open_how how = {
        .flags = flags | O_CLOEXEC,
        .resolve = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS
    };
    if (strstr(path, "/.")) return -ENOENT;
    int fd = syscall(SYS_openat2, root, path[1] ? path + 1 : ".", &how, sizeof(how));
    return fd < 0 ? -errno : fd;
}

static int attributes(const char *path, struct stat *st, struct fuse_file_info *fi)
{
    int fd = fi ? (int)fi->fh : resolve(path, O_PATH);
    if (fd < 0) return fd;
    int rc = fstat(fd, st) ? -errno : 0;
    if (!fi) close(fd);
    if (rc) return rc;
    if (!S_ISDIR(st->st_mode) && !(S_ISREG(st->st_mode) && media(path))) return -ENOENT;
    st->st_mode &= S_IFMT | 0555;
    return 0;
}

static int list_dir(const char *path, void *buf, fuse_fill_dir_t fill, off_t offset,
                    struct fuse_file_info *fi, enum fuse_readdir_flags flags)
{
    (void)offset; (void)fi; (void)flags;
    int fd = resolve(path, O_DIRECTORY | O_RDONLY);
    if (fd < 0) return fd;
    DIR *dir = fdopendir(fd);
    if (!dir) { int err = errno; close(fd); return -err; }
    struct dirent *e;
    while ((e = readdir(dir)))
    {
        if (e->d_name[0] == '.') continue;
        unsigned type = e->d_type;
        if (type == DT_UNKNOWN)
        {
            struct stat st;
            if (fstatat(fd, e->d_name, &st, AT_SYMLINK_NOFOLLOW)) continue;
            type = IFTODT(st.st_mode);
        }
        if ((type == DT_DIR || (type == DT_REG && media(e->d_name))) &&
            fill(buf, e->d_name, NULL, 0, 0)) break;
    }
    closedir(dir);
    return 0;
}

static int open_file(const char *path, struct fuse_file_info *fi)
{
    if ((fi->flags & O_ACCMODE) != O_RDONLY || !media(path)) return -EACCES;
    int fd = resolve(path, O_RDONLY | O_NONBLOCK | O_NOCTTY);
    if (fd < 0) return fd;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode)) { close(fd); return -EACCES; }
    fi->fh = fd;
    return 0;
}

static int read_file(const char *path, struct fuse_bufvec **buf, size_t length,
                     off_t pos, struct fuse_file_info *fi)
{
    (void)path;
    struct fuse_bufvec *v = malloc(sizeof(*v));
    if (!v) return -ENOMEM;
    *v = (struct fuse_bufvec) FUSE_BUFVEC_INIT(length);
    v->buf[0].flags = FUSE_BUF_IS_FD | FUSE_BUF_FD_SEEK;
    v->buf[0].fd = fi->fh;
    v->buf[0].pos = pos;
    *buf = v;
    return 0;
}

static int release_file(const char *path, struct fuse_file_info *fi)
{
    (void)path;
    close(fi->fh);
    return 0;
}

static int disk_space(const char *path, struct statvfs *st)
{
    int fd = resolve(path, O_PATH);
    if (fd < 0) return fd;
    int rc = fstatvfs(fd, st) ? -errno : 0;
    close(fd);
    return rc;
}

int main(int argc, char **argv)
{
    static const struct fuse_operations ops = {
        .getattr = attributes, .readdir = list_dir, .open = open_file,
        .read_buf = read_file, .release = release_file, .statfs = disk_space
    };
    root = open("/", O_PATH | O_DIRECTORY | O_CLOEXEC);
    if (root < 0) return 1;
    return fuse_main(argc, argv, &ops, NULL);
}
