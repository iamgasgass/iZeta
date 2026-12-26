# ArchiveCodecs

Librerie C incluse in iZeta per i formati che i framework di iOS non gestiscono. Il codice Swift
vede solo `IZCodecs/include/izcodecs.h`.

| Cartella | Origine | Contenuto | Licenza |
|---|---|---|---|
| `CArchive` | [libarchive](https://github.com/libarchive/libarchive) 3.8.12 | solo lettura: CAB, LHA/LZH, RPM, WARC, CPIO, TAR, ISO, ZIP (PPMd) | BSD 2-Clause |
| `CLzma` | [XZ Utils](https://github.com/tukaani-project/xz) 5.8.5 | liblzma: XZ, LZMA, LZIP | 0BSD |
| `CZstd` | [Zstandard](https://github.com/facebook/zstd) 1.6.0 | file unico generato con `create_single_file_library.sh` | BSD 3-Clause |
| `CInflate64` | [zlib](https://github.com/madler/zlib) 1.4, `contrib/infback9` | Deflate64 | zlib |
| `IZCodecs` | iZeta | interfaccia ridotta verso Swift | — |

I testi delle licenze sono in `LICENSES/`.

## Modifiche ai sorgenti originali

- `config.h` di libarchive e liblzma scritti a mano per iOS e macOS.
- libarchive: solo i file necessari alla lettura. `iz_archive_stubs.c` sostituisce i filtri che
  avviano programmi esterni, non consentiti su iOS.
- `infback9.h` include `zlib.h`; `infback9.c`: funzioni di allocazione locali al posto di `zcalloc`/`zcfree`, che la zlib di
  sistema non esporta.
