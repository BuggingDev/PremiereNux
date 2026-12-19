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
    /* Media and the other files that Premiere Pro 2027 imports, and those that scripts/prepare_media.py makes editing
     * copies of (tests/media_view.sh checks both lists). */
    static const char *const suffixes[] = {
        /* video */
        "264","3g2","3gp","3gpp","ari","arx","asf","asx","avc","avi","braw","cine","crm","dif","divx",
        "dv","dvr-ms","f4v","flv","h264","h265","hevc","ivf","m1v","m2p","m2t","m2ts","m2v","m4v","mk3d",
        "mkv","mod","mov","mp4","mpe","mpeg","mpg","mpv","mts","mxf","nev","nut","obu","ogm","ogv","qt",
        "r3d","rm","rmf","rmvb","tod","trp","ts","vob","vro","webm","wmv","wtv","xvid","y4m",
        /* sound */
        "aac","ac3","aif","aifc","aiff","amb","amr","ape","au","awb","bwf","caf","dff","dsf","dts",
        "eac3","ec3","flac","m1a","m2a","m4a","m4b","mka","mlp","mp2","mp3","mpa","mpc","oga","ogg",
        "opus","ra","rf64","shn","snd","spx","tak","thd","tta","voc","w64","wav","weba","wma","wv",
        /* pictures */
        "ai","arw","avif","bmp","cin","cr2","cr3","dds","dib","dng","dpx","eps","exr","gif","hdr",
        "heic","heif","icb","ico","j2k","jfif","jp2","jpe","jpeg","jpg","jxl","mxr","nef","pam","pbm",
        "pcx","pgm","png","pnm","ppm","psb","psd","qoi","ras","rle","sgi","sun","svg","sxr","tga","tif",
        "tiff","vda","vst","webp","xbm","xpm","xwd",
        /* subtitles and captions */
        "ass","dfxp","lrc","mcc","sami","sbv","scc","smi","srt","ssa","stl","sub","vtt",
        /* projects, graphics, LUTs and the metadata of camera cards */
        "3dl","aaf","aecap","aegraphic","aep","aepx","ale","bdm","bim","bvh","chproj","cpi","csp","csv",
        "cube","edl","epr","fcpxml","ilut","json","look","mgjson","mogrt","mpl","olut","otio","ppn",
        "prfpset","prproj","prtextstyle","sqpreset","tsv","xml","xmp",
        /* Motion Bro's CEP panel reads the original package on drop. */
        "mbr",
        NULL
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
