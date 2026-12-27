#include "izcodecs.h"

#include <stdlib.h>
#include <string.h>
#include <bzlib.h>
#include <zlib.h>
#include "infback9.h"
#include "lzma.h"
#include "zstd.h"
#include "zstd_errors.h"

struct iz_codec {
    int kind;
    int ended;
    int lib_ready;        /* la libreria è inizializzata e va chiusa */
    int in_frame;         /* un flusso concatenato è in corso */
    int frames;           /* flussi completati */
    z_stream z;
    bz_stream bz;
    lzma_stream lz;
    ZSTD_DCtx *zd;
    ZSTD_CCtx *zc;
    uint8_t head[9];      /* intestazione LZMA dei file ZIP */
    size_t head_len;
};

static int lzma_status(lzma_ret r) {
    switch (r) {
    case LZMA_OK: return IZ_OK;
    case LZMA_STREAM_END: return IZ_END;
    case LZMA_MEM_ERROR:
    case LZMA_MEMLIMIT_ERROR: return IZ_ERR_MEMORY;
    case LZMA_OPTIONS_ERROR: return IZ_ERR_UNSUPPORTED;
    case LZMA_BUF_ERROR: return IZ_ERR_TRUNCATED;
    default: return IZ_ERR_DATA;
    }
}

iz_codec *iz_codec_new(int kind, int level) {
    iz_codec *c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->kind = kind;
    int ok = 0;
    switch (kind) {
    case IZ_ZSTD_DECODE:
        c->zd = ZSTD_createDCtx();
        /* finestre fino a 128 MB (comprese quelle di "zstd --long") */
        ok = c->zd && !ZSTD_isError(ZSTD_DCtx_setParameter(c->zd, ZSTD_d_windowLogMax, 27));
        break;
    case IZ_ZSTD_ENCODE:
        c->zc = ZSTD_createCCtx();
        ok = c->zc && !ZSTD_isError(ZSTD_CCtx_setParameter(c->zc, ZSTD_c_compressionLevel, level))
            && !ZSTD_isError(ZSTD_CCtx_setParameter(c->zc, ZSTD_c_checksumFlag, 1));
        break;
    case IZ_BZIP2_DECODE:
        ok = BZ2_bzDecompressInit(&c->bz, 0, 0) == BZ_OK;
        break;
    case IZ_BZIP2_ENCODE:
        ok = BZ2_bzCompressInit(&c->bz, level < 1 || level > 9 ? 9 : level, 0, 0) == BZ_OK;
        break;
    case IZ_LZMA_DECODE:
        ok = lzma_auto_decoder(&c->lz, UINT64_C(512) << 20, LZMA_CONCATENATED) == LZMA_OK;
        break;
    case IZ_XZ_ENCODE:
        ok = lzma_easy_encoder(&c->lz, (uint32_t)level, LZMA_CHECK_CRC64) == LZMA_OK;
        break;
    case IZ_LZMA_ENCODE: {
        lzma_options_lzma opt;
        ok = !lzma_lzma_preset(&opt, (uint32_t)level) && lzma_alone_encoder(&c->lz, &opt) == LZMA_OK;
        break;
    }
    case IZ_DEFLATE_ENCODE:
        ok = deflateInit2(&c->z, level, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) == Z_OK;
        break;
    case IZ_DEFLATE_DECODE:
        ok = inflateInit2(&c->z, -MAX_WBITS) == Z_OK;
        break;
    case IZ_ZIP_LZMA_DECODE:
        ok = 1; /* si prepara quando arriva l'intestazione */
        break;
    default:
        break;
    }
    c->lib_ready = ok && kind != IZ_ZIP_LZMA_DECODE;
    if (!ok) {
        iz_codec_free(c);
        return NULL;
    }
    return c;
}

void iz_codec_free(iz_codec *c) {
    if (!c) return;
    if (c->lib_ready) {
        switch (c->kind) {
        case IZ_BZIP2_DECODE: BZ2_bzDecompressEnd(&c->bz); break;
        case IZ_BZIP2_ENCODE: BZ2_bzCompressEnd(&c->bz); break;
        case IZ_DEFLATE_ENCODE: deflateEnd(&c->z); break;
        case IZ_DEFLATE_DECODE: inflateEnd(&c->z); break;
        default: break;
        }
    }
    lzma_end(&c->lz);
    ZSTD_freeDCtx(c->zd);
    ZSTD_freeCCtx(c->zc);
    free(c);
}

static int run_lzma(iz_codec *c, const uint8_t *in, size_t in_len, size_t *consumed,
                    uint8_t *out, size_t cap, size_t *produced, int finish) {
    c->lz.next_in = in;
    c->lz.avail_in = in_len;
    c->lz.next_out = out;
    c->lz.avail_out = cap;
    lzma_ret r = lzma_code(&c->lz, finish ? LZMA_FINISH : LZMA_RUN);
    *consumed = in_len - c->lz.avail_in;
    *produced = cap - c->lz.avail_out;
    if (r == LZMA_BUF_ERROR && !finish) return IZ_OK; /* serve altro ingresso */
    if (r == LZMA_OK && finish && c->kind == IZ_LZMA_DECODE && *consumed == in_len && *produced < cap)
        return IZ_ERR_TRUNCATED;
    return lzma_status(r);
}

static int zstd_decode(iz_codec *c, const uint8_t *in, size_t in_len, size_t *consumed,
                       uint8_t *out, size_t cap, size_t *produced, int finish) {
    if (in_len == 0 && !c->in_frame) {
        if (!finish) return IZ_OK;
        return c->frames > 0 ? IZ_END : IZ_ERR_TRUNCATED;
    }
    ZSTD_inBuffer ib = { in, in_len, 0 };
    ZSTD_outBuffer ob = { out, cap, 0 };
    size_t r = ZSTD_decompressStream(c->zd, &ob, &ib);
    *consumed = ib.pos;
    *produced = ob.pos;
    if (ZSTD_isError(r)) {
        switch (ZSTD_getErrorCode(r)) {
        case ZSTD_error_prefix_unknown:
            if (c->frames > 0 && !c->in_frame) { /* dati estranei dopo l'ultimo flusso */
                *consumed = in_len;
                return IZ_END;
            }
            return IZ_ERR_DATA;
        case ZSTD_error_memory_allocation: return IZ_ERR_MEMORY;
        case ZSTD_error_frameParameter_windowTooLarge:
        case ZSTD_error_dictionary_wrong: return IZ_ERR_UNSUPPORTED;
        default: return IZ_ERR_DATA;
        }
    }
    c->in_frame = r != 0;
    if (r == 0) c->frames++;
    if (!finish || ib.pos < in_len) return IZ_OK;
    if (r == 0) return IZ_END;
    return ob.pos == cap ? IZ_OK : IZ_ERR_TRUNCATED;
}

static int bzip2_decode(iz_codec *c, const uint8_t *in, size_t in_len, size_t *consumed,
                        uint8_t *out, size_t cap, size_t *produced, int finish) {
    if (!c->in_frame) {
        if (in_len == 0) {
            if (!finish) return IZ_OK;
            return c->frames > 0 ? IZ_END : IZ_ERR_TRUNCATED;
        }
        if (c->frames > 0) {
            if (in[0] != 'B') { *consumed = in_len; return IZ_END; } /* coda estranea */
            BZ2_bzDecompressEnd(&c->bz);
            memset(&c->bz, 0, sizeof(c->bz));
            if (BZ2_bzDecompressInit(&c->bz, 0, 0) != BZ_OK) {
                c->lib_ready = 0;
                return IZ_ERR_MEMORY;
            }
        }
        c->in_frame = 1;
    }
    c->bz.next_in = (char *)(uintptr_t)in;
    c->bz.avail_in = (unsigned)in_len;
    c->bz.next_out = (char *)out;
    c->bz.avail_out = (unsigned)cap;
    int r = BZ2_bzDecompress(&c->bz);
    *consumed = in_len - c->bz.avail_in;
    *produced = cap - c->bz.avail_out;
    if (r == BZ_STREAM_END) {
        c->in_frame = 0;
        c->frames++;
        return finish && *consumed == in_len ? IZ_END : IZ_OK;
    }
    if (r == BZ_OK) return finish && *consumed == in_len && *produced < cap ? IZ_ERR_TRUNCATED : IZ_OK;
    return r == BZ_MEM_ERROR ? IZ_ERR_MEMORY : IZ_ERR_DATA;
}

static int zip_lzma_decode(iz_codec *c, const uint8_t *in, size_t in_len, size_t *consumed,
                           uint8_t *out, size_t cap, size_t *produced, int finish) {
    size_t used = 0;
    if (!c->lib_ready) {
        while (used < in_len && c->head_len < 9) c->head[c->head_len++] = in[used++];
        *consumed = used;
        if (c->head_len < 9) return finish ? IZ_ERR_TRUNCATED : IZ_OK;
        /* versione (2), lunghezza delle proprietà (2, sempre 5), proprietà (5) */
        if (c->head[2] != 5 || c->head[3] != 0) return IZ_ERR_UNSUPPORTED;
        lzma_filter f[2];
        f[0].id = LZMA_FILTER_LZMA1;
        f[0].options = NULL;
        f[1].id = LZMA_VLI_UNKNOWN;
        f[1].options = NULL;
        if (lzma_properties_decode(&f[0], NULL, c->head + 4, 5) != LZMA_OK) return IZ_ERR_DATA;
        lzma_ret r = lzma_raw_decoder(&c->lz, f);
        free(f[0].options);
        if (r != LZMA_OK) return lzma_status(r);
        c->lib_ready = 1;
    }
    size_t n = 0;
    int result = run_lzma(c, in + used, in_len - used, &n, out, cap, produced, 0);
    *consumed = used + n;
    /* il marcatore di fine è facoltativo: CRC e dimensione li controlla il chiamante */
    if (result == IZ_OK && finish && *consumed == in_len && *produced < cap) return IZ_END;
    return result;
}

int iz_codec_process(iz_codec *c, const uint8_t *in, size_t in_len, size_t *consumed,
                     uint8_t *out, size_t cap, size_t *produced, int finish) {
    static const uint8_t none = 0;
    *consumed = 0;
    *produced = 0;
    if (c->ended) return IZ_END;
    if (!in) { in = &none; in_len = 0; }
    /* le librerie usano contatori a 32 bit */
    const size_t limit = (size_t)1 << 30;
    if (in_len > limit) { in_len = limit; finish = 0; }
    if (cap > limit) cap = limit;
    int result = IZ_ERR_UNSUPPORTED;

    switch (c->kind) {
    case IZ_ZSTD_DECODE:
        result = zstd_decode(c, in, in_len, consumed, out, cap, produced, finish);
        break;
    case IZ_BZIP2_DECODE:
        result = bzip2_decode(c, in, in_len, consumed, out, cap, produced, finish);
        break;
    case IZ_ZIP_LZMA_DECODE:
        result = zip_lzma_decode(c, in, in_len, consumed, out, cap, produced, finish);
        break;
    case IZ_LZMA_DECODE:
    case IZ_XZ_ENCODE:
    case IZ_LZMA_ENCODE:
        result = run_lzma(c, in, in_len, consumed, out, cap, produced, finish);
        break;
    case IZ_ZSTD_ENCODE: {
        ZSTD_inBuffer ib = { in, in_len, 0 };
        ZSTD_outBuffer ob = { out, cap, 0 };
        size_t r = ZSTD_compressStream2(c->zc, &ob, &ib, finish ? ZSTD_e_end : ZSTD_e_continue);
        *consumed = ib.pos;
        *produced = ob.pos;
        if (ZSTD_isError(r)) result = IZ_ERR_MEMORY;
        else result = finish && r == 0 ? IZ_END : IZ_OK;
        break;
    }
    case IZ_BZIP2_ENCODE: {
        if (in_len == 0 && !finish) { result = IZ_OK; break; }
        c->bz.next_in = (char *)(uintptr_t)in;
        c->bz.avail_in = (unsigned)in_len;
        c->bz.next_out = (char *)out;
        c->bz.avail_out = (unsigned)cap;
        int r = BZ2_bzCompress(&c->bz, finish ? BZ_FINISH : BZ_RUN);
        *consumed = in_len - c->bz.avail_in;
        *produced = cap - c->bz.avail_out;
        if (r == BZ_STREAM_END) result = IZ_END;
        else result = r >= 0 ? IZ_OK : IZ_ERR_DATA;
        break;
    }
    case IZ_DEFLATE_ENCODE: {
        c->z.next_in = (Bytef *)(uintptr_t)in;
        c->z.avail_in = (uInt)in_len;
        c->z.next_out = out;
        c->z.avail_out = (uInt)cap;
        int r = deflate(&c->z, finish ? Z_FINISH : Z_NO_FLUSH);
        *consumed = in_len - c->z.avail_in;
        *produced = cap - c->z.avail_out;
        if (r == Z_STREAM_END) result = IZ_END;
        else result = (r == Z_OK || r == Z_BUF_ERROR) ? IZ_OK : IZ_ERR_DATA;
        break;
    }
    case IZ_DEFLATE_DECODE: {
        c->z.next_in = (Bytef *)(uintptr_t)in;
        c->z.avail_in = (uInt)in_len;
        c->z.next_out = out;
        c->z.avail_out = (uInt)cap;
        int r = inflate(&c->z, Z_NO_FLUSH);
        *consumed = in_len - c->z.avail_in;
        *produced = cap - c->z.avail_out;
        if (r == Z_STREAM_END) result = IZ_END;
        else if (r == Z_OK || r == Z_BUF_ERROR)
            result = finish && *consumed == in_len && *produced < cap ? IZ_ERR_TRUNCATED : IZ_OK;
        else result = r == Z_MEM_ERROR ? IZ_ERR_MEMORY : IZ_ERR_DATA;
        break;
    }
    default:
        break;
    }
    if (result == IZ_END) c->ended = 1;
    return result;
}

/* ---- Deflate64 ---- */

struct inflate64_io {
    iz_read_fn read;
    iz_write_fn write;
    void *context;
    int aborted;
    uint8_t buffer[64 * 1024];
};

static unsigned inflate64_in(void *desc, z_const unsigned char **buf) {
    struct inflate64_io *io = desc;
    long n = io->read(io->context, io->buffer, sizeof(io->buffer));
    if (n < 0) { io->aborted = 1; return 0; }
    *buf = io->buffer;
    return (unsigned)n;
}

static int inflate64_out(void *desc, unsigned char *buf, unsigned len) {
    struct inflate64_io *io = desc;
    if (io->write(io->context, buf, len) == 0) return 0;
    io->aborted = 1;
    return 1;
}

int iz_inflate64(iz_read_fn read, iz_write_fn write, void *context) {
    int result = IZ_ERR_MEMORY;
    struct inflate64_io *io = calloc(1, sizeof(*io));
    unsigned char *window = malloc(65536);
    if (io && window) {
        io->read = read;
        io->write = write;
        io->context = context;
        z_stream s;
        memset(&s, 0, sizeof(s));
        if (inflateBack9Init(&s, window) == Z_OK) {
            int r = inflateBack9(&s, inflate64_in, io, inflate64_out, io);
            inflateBack9End(&s);
            if (io->aborted) result = IZ_ERR_ABORTED;
            else if (r == Z_STREAM_END) result = IZ_OK;
            else if (r == Z_BUF_ERROR) result = IZ_ERR_TRUNCATED;
            else if (r == Z_MEM_ERROR) result = IZ_ERR_MEMORY;
            else result = IZ_ERR_DATA;
        }
    }
    free(window);
    free(io);
    return result;
}
