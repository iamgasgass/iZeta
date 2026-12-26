#include "izcodecs.h"

#include <locale.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(__APPLE__)
#include <xlocale.h>
#endif
#include "archive.h"
#include "archive_entry.h"

struct iz_archive {
    struct archive *a;
    locale_t utf8;
};

/* I nomi Unicode si convertono in UTF-8 solo con una localizzazione UTF-8 (l'app parte con "C"). */
static locale_t utf8_locale(void) {
#if defined(__APPLE__)
    locale_t l = newlocale(LC_CTYPE_MASK, "UTF-8", (locale_t)0);
    return l ? l : newlocale(LC_CTYPE_MASK, "en_US.UTF-8", (locale_t)0);
#else
    return newlocale(LC_CTYPE_MASK, "C.UTF-8", (locale_t)0);
#endif
}

iz_archive *iz_archive_open(const char *path, char *error, size_t error_length) {
    if (error && error_length) error[0] = 0;
    iz_archive *h = calloc(1, sizeof(*h));
    if (!h) return NULL;
    h->utf8 = utf8_locale();
    h->a = archive_read_new();
    if (!h->a) { iz_archive_close(h); return NULL; }
    archive_read_support_filter_bzip2(h->a);
    archive_read_support_filter_compress(h->a);
    archive_read_support_filter_gzip(h->a);
    archive_read_support_filter_lzip(h->a);
    archive_read_support_filter_lzma(h->a);
    archive_read_support_filter_rpm(h->a);
    archive_read_support_filter_uu(h->a);
    archive_read_support_filter_xz(h->a);
    archive_read_support_filter_zstd(h->a);
    archive_read_support_format_cab(h->a);
    archive_read_support_format_cpio(h->a);
    archive_read_support_format_iso9660(h->a);
    archive_read_support_format_lha(h->a);
    archive_read_support_format_tar(h->a);
    archive_read_support_format_warc(h->a);
    archive_read_support_format_zip(h->a);
    /* gli ZIP passano di qui solo per PPMd: CRC e HMAC li verifica il motore di iZeta */
    archive_read_set_options(h->a, "zip:ignorecrc32");
    archive_clear_error(h->a);
    locale_t old = h->utf8 ? uselocale(h->utf8) : (locale_t)0;
    int r = archive_read_open_filename(h->a, path, 128 * 1024);
    if (h->utf8) uselocale(old);
    if (r != ARCHIVE_OK) {
        if (error && error_length) {
            const char *m = archive_error_string(h->a);
            snprintf(error, error_length, "%s", m ? m : "");
        }
        iz_archive_close(h);
        return NULL;
    }
    return h;
}

int iz_archive_next(iz_archive *h, iz_entry *out) {
    memset(out, 0, sizeof(*out));
    struct archive_entry *e = NULL;
    locale_t old = h->utf8 ? uselocale(h->utf8) : (locale_t)0;
    int r = archive_read_next_header(h->a, &e);
    int result;
    if (r == ARCHIVE_EOF) {
        result = 0;
    } else if (r < ARCHIVE_WARN) {
        result = IZ_ERR_DATA;
    } else {
        const char *utf8 = archive_entry_pathname_utf8(e);
        const char *raw = archive_entry_pathname(e);
        out->path = utf8 ? utf8 : (raw ? raw : "");
        out->path_is_utf8 = utf8 != NULL;
        out->path_length = strlen(out->path);
        out->has_size = archive_entry_size_is_set(e) != 0;
        out->size = out->has_size ? archive_entry_size(e) : 0;
        out->has_mtime = archive_entry_mtime_is_set(e) != 0;
        out->mtime = out->has_mtime ? (int64_t)archive_entry_mtime(e) : 0;
        out->mode = (int)archive_entry_perm(e);
        out->encrypted = archive_entry_is_data_encrypted(e) == 1;
        const char *hard = archive_entry_hardlink_utf8(e);
        if (!hard) hard = archive_entry_hardlink(e);
        if (hard) {
            out->type = IZ_TYPE_HARDLINK;
            out->link = hard;
        } else {
            switch (archive_entry_filetype(e)) {
            case AE_IFREG:
            case 0:
                out->type = IZ_TYPE_FILE;
                break;
            case AE_IFDIR:
                out->type = IZ_TYPE_DIRECTORY;
                break;
            case AE_IFLNK: {
                const char *l = archive_entry_symlink_utf8(e);
                out->type = IZ_TYPE_SYMLINK;
                out->link = l ? l : archive_entry_symlink(e);
                break;
            }
            default:
                out->type = IZ_TYPE_OTHER;
                break;
            }
        }
        result = 1;
    }
    if (h->utf8) uselocale(old);
    return result;
}

long iz_archive_read(iz_archive *h, uint8_t *buffer, size_t capacity) {
    la_ssize_t n = archive_read_data(h->a, buffer, capacity);
    return n < 0 ? IZ_ERR_DATA : (long)n;
}

const char *iz_archive_error(iz_archive *h) {
    const char *m = archive_error_string(h->a);
    return m ? m : "";
}

const char *iz_archive_format(iz_archive *h) {
    const char *f = archive_format_name(h->a);
    return f ? f : "";
}

void iz_archive_close(iz_archive *h) {
    if (!h) return;
    if (h->a) archive_read_free(h->a);
    if (h->utf8) freelocale(h->utf8);
    free(h);
}
