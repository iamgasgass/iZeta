/*
 * Interfaccia C ridotta usata dal motore di iZeta: codec a blocchi e lettura sequenziale di
 * archivi. Le librerie sottostanti non sono visibili dal codice Swift.
 */
#ifndef IZCODECS_H
#define IZCODECS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---- Codec a blocchi ---- */

#define IZ_ZSTD_DECODE 1
#define IZ_ZSTD_ENCODE 2      /* livello 1…19 */
#define IZ_BZIP2_DECODE 3     /* flussi concatenati compresi */
#define IZ_BZIP2_ENCODE 4     /* livello 1…9 */
#define IZ_LZMA_DECODE 5      /* riconosce XZ, LZMA e LZIP, anche concatenati */
#define IZ_XZ_ENCODE 6        /* livello 0…9 */
#define IZ_DEFLATE_ENCODE 7   /* DEFLATE grezzo, livello 1…9 */
#define IZ_ZIP_LZMA_DECODE 8  /* metodo 14 dei file ZIP, con la sua intestazione */
#define IZ_LZMA_ENCODE 9      /* .lzma, livello 0…9 */
#define IZ_DEFLATE_DECODE 10  /* DEFLATE grezzo: si ferma esattamente alla fine dei dati */

#define IZ_OK 0
#define IZ_END 1
#define IZ_ERR_DATA (-1)
#define IZ_ERR_MEMORY (-2)
#define IZ_ERR_UNSUPPORTED (-3)
#define IZ_ERR_TRUNCATED (-4)
#define IZ_ERR_ABORTED (-5)

typedef struct iz_codec iz_codec;

iz_codec *iz_codec_new(int kind, int level);
void iz_codec_free(iz_codec *codec);

/*
 * Consuma parte dell'ingresso e produce parte dell'uscita. Con `finish` diverso da zero
 * l'ingresso è l'ultimo: si richiama finché restituisce IZ_END. Restituisce IZ_OK, IZ_END o un errore.
 */
int iz_codec_process(iz_codec *codec, const uint8_t *in, size_t in_len, size_t *consumed,
                     uint8_t *out, size_t out_cap, size_t *produced, int finish);

/* ---- Deflate64 (metodo 9 dei file ZIP) ---- */

/* Restituisce i byte letti, 0 alla fine, negativo in caso di errore. */
typedef long (*iz_read_fn)(void *context, uint8_t *buffer, size_t capacity);
/* Restituisce 0 se i dati sono stati scritti. */
typedef int (*iz_write_fn)(void *context, const uint8_t *data, size_t length);

int iz_inflate64(iz_read_fn read, iz_write_fn write, void *context);

/* ---- Archivi letti in sequenza ---- */

typedef struct iz_archive iz_archive;

#define IZ_TYPE_FILE 0
#define IZ_TYPE_DIRECTORY 1
#define IZ_TYPE_SYMLINK 2
#define IZ_TYPE_HARDLINK 3
#define IZ_TYPE_OTHER 4

typedef struct {
    const char *path;       /* byte del nome: UTF-8 se path_is_utf8, altrimenti da decodificare */
    size_t path_length;
    int path_is_utf8;
    const char *link;       /* destinazione dei collegamenti, o NULL */
    int type;
    int has_size;
    int64_t size;
    int has_mtime;
    int64_t mtime;
    int mode;
    int encrypted;
} iz_entry;

iz_archive *iz_archive_open(const char *path, char *error, size_t error_length);
/* 1 = voce letta, 0 = fine, negativo = errore. I puntatori valgono fino alla chiamata successiva. */
int iz_archive_next(iz_archive *archive, iz_entry *entry);
/* Byte letti della voce corrente, 0 alla fine, negativo in caso di errore. */
long iz_archive_read(iz_archive *archive, uint8_t *buffer, size_t capacity);
const char *iz_archive_error(iz_archive *archive);
const char *iz_archive_format(iz_archive *archive);
void iz_archive_close(iz_archive *archive);

#ifdef __cplusplus
}
#endif

#endif
