# iZeta

App iOS (SwiftUI, iOS 17+) per **aprire, creare ed esplorare archivi** e gestire i file sul dispositivo,
con interfaccia **Liquid Glass** nativa (`glassEffect` su iOS 26, materiale come ripiego su iOS 17–25),
lo stesso sistema di GetMoreRam (`Views/GlassUI.swift`). Aspetto Sistema / Chiaro / Scuro.

Bundle ID: `com.iamgasgass.izeta`.

## Funzioni

**Archivi: apertura ed estrazione**
- ZIP e derivati (IPA, APK, JAR, EPUB, CBZ, XPI, Office/iWork…): Deflate, Store, BZip2, LZMA; Zip64;
  password **AES-128/192/256** (WinZip AE-1/AE-2) e **ZipCrypto**; nomi in UTF-8 o in altre codifiche
  (CP437, Shift-JIS, GBK, Big5, Cirillico…, scelta manuale); commenti; archivi autoestraenti.
- **RAR** 1.5–5 (anche multivolume, con password e con elenco file cifrato) tramite UnrarKit.
- **7Z** (LZMA, LZMA2, PPMd, BZip2, Deflate, filtri BCJ/BCJ2/ARM64/Delta, archivi solidi), anche **cifrati AES-256** e con **elenco dei file cifrato**, tramite PLzmaSDK (LZMA SDK) con SWCompression come riserva per BZip2/Deflate.
- **Creazione 7Z** (LZMA2, livello veloce/normale/massimo) con password AES-256 e, a scelta, nomi dei file cifrati.
- **TAR** (ustar, GNU, PAX) e flussi **GZ/TGZ, BZ2, XZ, LZMA, LZ4, Z, Zlib, Brotli, LZFSE**
  (riconoscimento automatico di TAR/CPIO all'interno).
- **ISO 9660** con Joliet e Rock Ridge, **CPIO**, **AR/DEB/IPK**, **Apple Archive**.
- Esplorazione a cartelle senza estrarre, anteprima dei singoli file, archivi annidati,
  estrazione completa o della selezione, verifica dell'integrità (CRC/HMAC), protezione "zip slip".

**Archivi: creazione**
- ZIP (Deflate o Store, password AES-256 o ZipCrypto, commento), TAR, TAR.GZ, TAR.BZ2, TAR.XZ, TAR.LZ4,
  Apple Archive; GZ/BZ2/XZ/LZ4/LZFSE per file singoli. Esclusione automatica di `.DS_Store`, `__MACOSX`…

**Gestione file**
- Cartelle, griglia/elenco, ordinamento, ricerca anche nelle sottocartelle, selezione multipla,
  rinomina, duplica, sposta, copia/taglia/incolla, preferiti, recenti, Cestino (30 giorni),
  informazioni con impronte MD5/SHA-1/SHA-256.
- Importazione da app File (iCloud Drive, Google Drive, Dropbox, OneDrive, USB…), da Foto (formati originali),
  da appunti, trascinamento, "Apri con iZeta"; esportazione verso File e condivisione.
- I file sono visibili anche nell'app File ("Sul mio iPhone › iZeta").

**Visualizzatori**
- Quick Look per PDF (con annotazioni), Office, iWork, immagini (galleria), video, audio, 3D/AR, font.
- Editor di testo e codice, JSON/plist formattati (anche `.mobileprovision`), Markdown, tabelle CSV/TSV,
  vista esadecimale per qualsiasi file.

**Strumenti**
- Trasferimento **Wi-Fi** dal browser del computer (caricamento con trascinamento, download, cartelle come ZIP).
- Scanner di documenti in PDF, foto in PDF, foto e video in ZIP.
- Blocco con Face ID / Touch ID / codice, password degli archivi nel portachiavi (facoltativo).

## Build (GitHub Actions)

Il workflow `.github/workflows/build.yml` gira sul runner `xcode-27` (macOS 27, Xcode 27.0–27.2) e seleziona l'**Xcode più recente** installato sul runner
(stabile per impostazione predefinita; "beta" dall'avvio manuale per includere beta e RC), genera il progetto con XcodeGen, risolve i pacchetti
Swift e produce l'**IPA non firmato** (artifact `iZeta-unsigned-ipa`), installabile con AltStore, SideStore,
Sideloadly o TrollStore. IPA firmato e Release opzionali con i secrets `BUILD_CERTIFICATE_BASE64`,
`P12_PASSWORD`, `BUILD_PROVISION_PROFILE_BASE64` e un tag `v*`.

In locale su un Mac:

```bash
brew install xcodegen
xcodegen generate
open iZeta.xcodeproj
```

## Struttura

```
Sources/iZeta/
  App/        avvio, schede, stato condiviso, impostazioni
  Archive/    motore: ZIP (lettura/scrittura, AES, ZipCrypto), TAR, flussi, creazione
    Readers/  RAR, 7Z, ISO, CPIO, AR, Apple Archive, TAR, flusso singolo
    Compression/ GZip/XZ/LZFSE/Brotli in streaming, LZW (.Z)
  Files/      percorsi, operazioni sui file, tipi di file
  Services/   server Wi-Fi
  Views/      interfaccia Liquid Glass
```

## Licenze di terze parti

- [SWCompression](https://github.com/tsolomko/SWCompression) — MIT
- [UnrarKit](https://github.com/abbeycode/UnrarKit) — BSD 2-Clause, include il codice UnRAR
- [PLzmaSDK](https://github.com/OlehKulykov/PLzmaSDK) — MIT, include l'LZMA SDK di Igor Pavlov (pubblico dominio)
  (licenza UnRAR: consente l'estrazione, non la creazione di archivi RAR)

## Test del motore archivi

`Tests/Engine/run.sh` (macOS con Xcode) compila i sorgenti di `Sources/iZeta/Archive` in un pacchetto Swift e verifica i 7z cifrati creati sia da iZeta sia da 7-Zip (`7zz`): password mancante o errata, estrazione byte per byte, test di integrità, annullamento. Gira in CI nel workflow *Engine Tests*.
