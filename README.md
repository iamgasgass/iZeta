<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="Icona di iZeta">

# iZeta

**Gestore di archivi e file per iPhone e iPad, con interfaccia Liquid Glass nativa.**

Apri ed estrai ZIP, RAR, 7Z, TAR, ZST, CAB, ISO, PKG e molti altri formati, anche protetti da password.
Crea, modifica e converti archivi, crea pacchetti `.deb`, collegati ai tuoi server e gestisci i file come nell'app File di iOS.

[![Platform](https://img.shields.io/badge/platform-iOS%20%7C%20iPadOS-6654E8?logo=apple&logoColor=white)](#requisiti)
[![iOS](https://img.shields.io/badge/iOS-17.0%2B-6654E8?logo=apple&logoColor=white)](#requisiti)
[![Swift](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)](https://www.swift.org)
[![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF?logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![Liquid Glass](https://img.shields.io/badge/design-Liquid%20Glass-8C7CFF)](#interfaccia)
[![Xcode](https://img.shields.io/badge/Xcode-27.2-147EFB?logo=xcode&logoColor=white)](#build)
[![XcodeGen](https://img.shields.io/badge/project-XcodeGen-555555)](https://github.com/yonaskolb/XcodeGen)

[![Build iOS App](https://github.com/iamgasgass/iZeta/actions/workflows/build.yml/badge.svg)](https://github.com/iamgasgass/iZeta/actions/workflows/build.yml)
[![Engine Tests](https://github.com/iamgasgass/iZeta/actions/workflows/engine-tests.yml/badge.svg)](https://github.com/iamgasgass/iZeta/actions/workflows/engine-tests.yml)
[![UI Check](https://github.com/iamgasgass/iZeta/actions/workflows/ui-check.yml/badge.svg)](https://github.com/iamgasgass/iZeta/actions/workflows/ui-check.yml)

</div>

---

## Indice

- [Schermate](#schermate)
- [Funzioni](#funzioni)
- [Formati supportati](#formati-supportati)
- [Interfaccia](#interfaccia)
- [Requisiti](#requisiti)
- [Installazione](#installazione)
- [Build](#build)
- [Test](#test)
- [Struttura del progetto](#struttura-del-progetto)
- [Privacy e permessi](#privacy-e-permessi)
- [Dipendenze e licenze](#dipendenze-e-licenze)

## Schermate

<div align="center">
<img src="docs/screenshots/file.jpg" width="240" alt="File e cartelle colorate">
&nbsp;&nbsp;
<img src="docs/screenshots/archivio.jpg" width="240" alt="Contenuto di un archivio">
&nbsp;&nbsp;
<img src="docs/screenshots/editor.jpg" width="240" alt="Editor di codice">
<br><br>
<img src="docs/screenshots/pacchetto-deb.jpg" width="240" alt="Creazione di un pacchetto DEB">
&nbsp;&nbsp;
<img src="docs/screenshots/strumenti.jpg" width="240" alt="Strumenti">
&nbsp;&nbsp;
<img src="docs/screenshots/impostazioni.jpg" width="240" alt="Impostazioni">
</div>

<p align="center"><sub>Simulatore iOS 27.2, tema chiaro e scuro.</sub></p>

## Funzioni

### Archivi
- **Apertura senza estrarre**: si naviga nell'archivio a cartelle, con anteprima dei singoli file e apertura degli archivi annidati.
- **Estrazione** completa o solo degli elementi selezionati, in una nuova cartella o in quella corrente.
- **Password**: ZIP con **AES-128/192/256** (WinZip AE-1/AE-2) e **ZipCrypto**, RAR (anche con elenco dei file cifrato), 7Z **AES-256** (anche con elenco dei file cifrato).
- **Creazione** di ZIP, 7Z, TAR, TAR.GZ, TAR.BZ2, TAR.XZ, TAR.ZST, TAR.LZ4 e Apple Archive:
  - password AES-256 per ZIP e 7Z, con generatore di password;
  - tre livelli di compressione;
  - un solo archivio o uno per ogni elemento;
  - divisione in parti (`.001`, `.002`…).
- **Modifica degli ZIP** senza estrarli né ricomprimerli: aggiungi file e cartelle, rinomina, elimina, cambia il commento. L'originale viene sostituito solo quando il nuovo archivio è completo.
- **Conversione** da qualsiasi formato leggibile a uno di quelli creabili, anche per aggiungere, cambiare o togliere la password.
- **Archivi divisi**: `.001`, `.z01`…`.zip` e RAR multivolume si aprono direttamente. Qualsiasi file si può dividere, e le parti `.001` si riuniscono.
- **Password ricordate** (facoltativo): vengono provate in automatico anche sugli altri archivi.
- **Verifica dell'integrità** (CRC e HMAC) e protezione da **zip slip**: nessun file può finire fuori dalla cartella di destinazione.
- **Nomi dei file** in UTF-8 o in altre codifiche (CP437, Shift-JIS, GBK, Big5, cirillico…), anche a scelta manuale.
- **Pacchetti `.deb`** creati da una cartella con `DEBIAN/control`, oppure da una cartella qualsiasi compilando i dati del pacchetto: script, percorso di installazione, `md5sums`, permessi corretti e compressione GZip, XZ o Zstandard. I pacchetti esistenti si possono leggere e scomporre per modificarli.
- File di sistema esclusi in automatico durante la compressione (`.DS_Store`, `__MACOSX`…).

### Gestione file
- Vista a **griglia** o a **elenco** come nell'app File, ordinamento, ricerca anche nelle sottocartelle e selezione multipla.
- Rinomina, duplica, sposta, copia/taglia/incolla, **preferiti**, **recenti** e **Cestino** con recupero per 30 giorni.
- **Schede**, **barra dei comandi** personalizzabile e **Appunti** con elenco, incolla e svuota.
- Copia e spostamento con scelta per i nomi già presenti (sostituisci, unisci, mantieni entrambi, salta), anche con **«Applica a tutti»**.
- **Rinomina multipla**, **permessi** (anche ricorsivi), **collegamenti simbolici** e **ricerca** per nome, contenuto, dimensione e tipo.
- **Cartelle dell'app File** aperte sul posto, senza copiarle, e **link diretti** ai file (`izeta://view/…`).
- **Spazio occupato**: cartelle e file più grandi.
- **Informazioni** sul file, con impronte CRC-32, MD5, SHA-1, SHA-256 e SHA-512 e confronto con quella pubblicata da chi distribuisce il file.
- **Importazione** dall'app File (iCloud Drive, Google Drive, Dropbox, OneDrive, chiavette USB…), da Foto nei formati originali e dagli appunti, oltre a trascinamento e "Apri con iZeta".
- **Esportazione** verso File e condivisione.
- I documenti di iZeta compaiono anche nell'app File, in *Sul mio iPhone › iZeta*.

### Visualizzatori
- **Editor di testo e codice** con numeri di riga, sintassi colorata, trova e sostituisci, vai alla riga e scelta della codifica.
- **Property list e JSON** ad albero, con modifica di nomi, tipi e valori; anche `.mobileprovision` in sola lettura.
- **Database SQLite**: tabelle, filtri, modifica delle righe, comandi SQL ed esportazione CSV.
- **Esadecimale** con ricerca, modifica dei byte e testi contenuti nel file.
- **Eseguibili Mach-O** (architetture, librerie, firma, diritti) e **cataloghi `Assets.car`**.
- **Galleria** delle immagini con zoom, GIF animate e dati dello scatto.
- **Lettore audio e video** con coda, ripetizione, velocità, Picture in Picture e controlli nella schermata di blocco.
- **Pagine web**, SVG e archivi web (JavaScript spento, si attiva a richiesta), **Markdown** e **CSV/TSV**.
- **Quick Look** per PDF, Office, iWork, modelli 3D/AR e font.

### Rete
- **Client** SMB 2/3, SFTP (password o chiave Ed25519/RSA), FTP, FTPS e WebDAV: sfoglia, apri, scarica, carica, rinomina ed elimina.
- **Trasferimento Wi-Fi** dal browser del computer o come disco **WebDAV**, con password e sola lettura facoltative.
- **Scaricamenti** da un indirizzo web, con pausa e ripresa.

### Strumenti
- **Comandi Rapidi**: azioni *Estrai archivio* e *Crea archivio*, anche con password.
- **Scanner di documenti** in PDF e unione di **foto in PDF**.
- **Compressione di foto e video** dalla libreria Foto in un archivio ZIP.
- **Blocco** con Face ID, Touch ID o codice; password degli archivi salvate nel **portachiavi** (facoltativo).

## Formati supportati

| Formato | Estensioni | Apri ed estrai | Crea | Password |
|---|---|:---:|:---:|:---:|
| ZIP e derivati | `.zip` `.zipx` `.ipa` `.apk` `.jar` `.epub` `.cbz` `.xpi`, documenti Office e iWork | ✅ | ✅ | AES-128/192/256, ZipCrypto |
| Archivi divisi | `.001`, `.z01`…`.zip` | ✅ | ✅ (`.001`) | come l'archivio |
| RAR 1.5–5 | `.rar`, anche multivolume | ✅ | — | ✅ |
| 7-Zip | `.7z` | ✅ | ✅ | AES-256, anche nomi cifrati |
| TAR | `.tar` (ustar, GNU, PAX) | ✅ | ✅ | — |
| GZip | `.gz` `.tgz` | ✅ | ✅ | — |
| BZip2 | `.bz2` `.tbz` `.tbz2` | ✅ | ✅ | — |
| XZ | `.xz` `.txz` | ✅ | ✅ | — |
| Zstandard | `.zst` `.tzst` | ✅ | ✅ | — |
| LZ4 | `.lz4` | ✅ | ✅ | — |
| LZFSE | `.lzfse` | ✅ | ✅ (file singoli) | — |
| LZMA, LZIP, Zlib, Brotli, Unix compress | `.lzma` `.lz` `.zz` `.br` `.Z` | ✅ | — | — |
| Apple Archive | `.aar` `.yaa` | ✅ | ✅ | — |
| ISO 9660 (Joliet, Rock Ridge) | `.iso` | ✅ | — | — |
| CPIO | `.cpio` `.cpgz` | ✅ | — | — |
| Cabinet | `.cab` `.msu` (MSZIP, LZX) | ✅ | — | — |
| LHA | `.lha` `.lzh` | ✅ | — | — |
| Pacchetti macOS | `.pkg` `.xip` `.xar`, Payload PBZX | ✅ | — | — |
| RPM | `.rpm` | ✅ | — | — |
| WARC | `.warc` | ✅ | — | — |
| Autoestraenti | `.exe` `.run` con ZIP, 7Z, RAR o CAB | ✅ | — | come l'archivio |
| Pacchetti Debian | `.deb` `.udeb` `.ipk` | ✅ | ✅ (`.deb`) | — |
| AR | `.a` `.ar` | ✅ | — | — |

**Dettagli dei metodi di compressione:**
- **ZIP:** Store, Deflate, Deflate64, BZip2, LZMA, Zstandard, XZ e PPMd, con Zip64 e commenti.
- **7Z:** LZMA, LZMA2, PPMd, BZip2 e Deflate, con filtri BCJ, BCJ2, ARM64 e Delta e archivi solidi.
- **Flussi compressi:** si riconosce in automatico l'eventuale TAR o CPIO contenuto.

**Limiti:** i CAB divisi in più dischi e le voci cifrate dentro CAB e LHA non sono supportati.

> La licenza UnRAR consente di estrarre gli archivi RAR, non di crearli.

## Interfaccia

- **Liquid Glass nativo** con `glassEffect` su iOS 26 e successivi; su iOS 17–25 un materiale traslucido equivalente fa da ripiego. Il sistema di componenti è in `Views/GlassUI.swift`.
- **Tema** Sistema, Chiaro o Scuro, con colore d'accento viola preso dalla cartella dell'icona.
- **Icone dei file** come nell'app File:
  - anteprime vere del contenuto;
  - icone di sistema di iOS per ogni tipo;
  - per i tipi senza icona propria, la pagina ZIP di iOS con l'estensione (per esempio IPA) o con il punto interrogativo;
  - cartelle con la forma della cartella dell'icona, con un foglio bianco che sporge quando contengono qualcosa.
- **Colore delle cartelle** come i tag dell'app File (rosso, arancione, giallo, verde, blu, viola, grigio), più l'azzurro predefinito, la cartella scura e il viola dell'icona di iZeta, in versione chiara e scura:
  - colore predefinito in *Impostazioni › Cartelle* o nel menu "…" della sezione File;
  - colore di una singola cartella tenendo premuta la cartella (*Colore cartella*) o dal menu "…" quando la cartella è aperta. Il colore segue la cartella se la rinomini, la sposti o la copi.
- Interfaccia **in italiano**, per **iPhone e iPad**, in verticale e orizzontale.

## Requisiti

| | |
|---|---|
| Dispositivi | iPhone e iPad |
| Sistema | iOS / iPadOS **17.0** o successivo (Liquid Glass completo da iOS 26) |
| Per compilare | macOS con **Xcode 27.2** e [XcodeGen](https://github.com/yonaskolb/XcodeGen) |
| Bundle ID | `com.iamgasgass.izeta` |
| Versione | 1.0.0 |

## Installazione

1. Apri l'ultima esecuzione riuscita del workflow [**Build iOS App**](https://github.com/iamgasgass/iZeta/actions/workflows/build.yml).
2. Scarica l'artifact **`iZeta-unsigned-ipa`**.
3. Installa l'IPA con **AltStore**, **SideStore**, **Sideloadly** o **TrollStore**.

## Build

### Con GitHub Actions

Il workflow [`build.yml`](.github/workflows/build.yml) gira sul runner `xcode-27`. Ecco cosa fa:

1. Seleziona l'Xcode più recente installato: la stabile in automatico, oppure anche beta e RC se scegli `beta` all'avvio manuale.
2. Genera il progetto con XcodeGen e risolve i pacchetti Swift.
3. Produce l'**IPA non firmato**.

Si avvia a ogni push su `main`, a ogni pull request, a ogni tag `v*` e manualmente; all'avvio manuale puoi scegliere la configurazione `Release` o `Debug`.

L'IPA firmato e la Release sono facoltativi. Servono questi secrets del repository e un tag `v*`:

| Secret | Contenuto |
|---|---|
| `BUILD_CERTIFICATE_BASE64` | certificato `.p12` in Base64 |
| `P12_PASSWORD` | password del certificato |
| `BUILD_PROVISION_PROFILE_BASE64` | profilo di provisioning in Base64 |

### In locale

```bash
brew install xcodegen
git clone https://github.com/iamgasgass/iZeta.git
cd iZeta
xcodegen generate
open iZeta.xcodeproj
```

Il file `iZeta.xcodeproj` e l'`Info.plist` sono generati da `project.yml` e non sono nel repository.

## Test

| Workflow | Cosa verifica |
|---|---|
| [**Engine Tests**](.github/workflows/engine-tests.yml) | motore archivi e icone, su macOS (dettagli sotto) |
| [**UI Check**](.github/workflows/ui-check.yml) | avvia l'app nel simulatore con file di esempio e salva le schermate di elenco, griglia, tema scuro, contenuto di un archivio, foglio Comprimi, Strumenti e Impostazioni |

**Engine Tests** compila in un pacchetto Swift i sorgenti di `Sources/iZeta/Archive` e `Sources/iZeta/Core`, più il riconoscimento e la composizione delle icone, ed esegue:
- **7z cifrati** creati sia da iZeta sia da 7-Zip (`7zz`): password mancante o errata, password Unicode ed emoji, estrazione byte per byte, test di integrità e archivi danneggiati;
- **ZIP** creati da Finder, Info-ZIP, Python e 7-Zip (anche AES), con struttura delle cartelle e protezione zip slip;
- **altri formati:** CAB, LHA, RPM, WARC, XAR, PBZX, ZST, LZIP, Zip64 e tutti i metodi ZIP su archivi prodotti da altri programmi, anche con dati danneggiati;
- **creazione e modifica:** livelli di compressione, parti, conversione e modifica di ZIP creati da iZeta, dal Finder e da Info-ZIP, ricontrollati con `unzip`;
- **pacchetti `.deb`** ricontrollati con `dpkg-deb`;
- **rete:** client provati contro server veri (Samba, OpenSSH, pyftpdlib) e server WebDAV provato con `curl`;
- **strumenti sui file:** plist, SQLite, esadecimale, Mach-O, permessi, rinomina, ricerca;
- **icone:** confronto con le icone reali dell'app File di iPhone.

In locale, su macOS con Xcode:

```bash
brew install sevenzip      # serve per creare gli archivi di prova
Tests/Engine/run.sh
```

## Struttura del progetto

```
iZeta/
├── project.yml                 configurazione XcodeGen (target, pacchetti, Info.plist)
├── Sources/iZeta/
│   ├── App/                    avvio, schede, stato condiviso, impostazioni
│   ├── Archive/                motore archivi: ZIP (lettura, scrittura, modifica, AES), TAR, creazione, parti, conversione
│   │   ├── Readers/            RAR, 7Z, ISO, CPIO, AR, XAR, Apple Archive, TAR, flussi singoli, libarchive
│   │   └── Compression/        codec in streaming, LZW (.Z)
│   ├── Core/                   strumenti senza interfaccia: plist, SQLite, esadecimale, Mach-O, client e server di rete
│   ├── Files/                  percorsi, operazioni sui file, tipi e icone dei file
│   ├── Services/               server Wi-Fi, server salvati, scaricamenti
│   ├── Views/                  interfaccia SwiftUI Liquid Glass
│   └── Resources/              Assets (icona dell'app, cartella, colori)
├── Packages/
│   ├── PLzmaSDK/               PLzmaSDK 1.6.2 incluso, con correzione per le password Unicode
│   └── ArchiveCodecs/          libarchive, liblzma, Zstandard e Deflate64
├── Tests/Engine/               test del motore archivi e delle icone (Swift Package)
├── docs/                       icona e schermate del README
├── tools/icon/                 script che generano l'icona e la cartella (Pillow)
└── .github/workflows/          build, test del motore, controllo dell'interfaccia
```

## Privacy e permessi

iZeta lavora sui file del dispositivo e usa la rete solo quando lo chiedi tu: trasferimento Wi-Fi, server che aggiungi e file che scarichi. Password e chiavi dei server restano nel portachiavi del dispositivo. Il traffico HTTP non cifrato è consentito perché alcuni server domestici non offrono altro; iZeta lo segnala. Permessi richiesti:

| Permesso | Uso |
|---|---|
| Face ID | blocco dell'app |
| Rete locale | trasferimento via Wi-Fi e server SMB, SFTP, FTP e WebDAV |
| Aggiunta alla libreria Foto | salvataggio di immagini e video estratti |

## Dipendenze e licenze

| Pacchetto | Versione | Uso | Licenza |
|---|---|---|---|
| [SWCompression](https://github.com/tsolomko/SWCompression) | 4.9.1 | LZ4, Zlib e metodi 7Z | MIT |
| [UnrarKit](https://github.com/abbeycode/UnrarKit) | 2.11.0-beta2 | archivi RAR (include il codice UnRAR) | BSD 2-Clause + licenza UnRAR |
| [PLzmaSDK](https://github.com/OlehKulykov/PLzmaSDK) | 1.6.2 (incluso, con correzioni) | archivi 7Z e AES-256 (LZMA SDK di Igor Pavlov) | MIT; LZMA SDK di pubblico dominio |
| [SMBClient](https://github.com/kishikawakatsumi/SMBClient) | 0.3.1 | client SMB 2/3 | MIT |
| [Citadel](https://github.com/orlandos-nl/Citadel) | 0.12.0 | client SFTP, con SwiftNIO, SwiftNIO SSH e Swift Crypto (Apache 2.0) e BigInt (MIT) | MIT |
| [libarchive](https://github.com/libarchive/libarchive) | 3.8.12 (inclusa, solo lettura) | CAB, LHA, RPM, WARC, PPMd negli ZIP | BSD 2-Clause |
| [XZ Utils](https://github.com/tukaani-project/xz) | 5.8.5 (inclusa, liblzma) | XZ, LZMA, LZIP | 0BSD |
| [Zstandard](https://github.com/facebook/zstd) | 1.6.0 (inclusa) | ZST | BSD 3-Clause |
| [zlib](https://github.com/madler/zlib) `infback9` | 1.4 (inclusa) | Deflate64 | zlib |

Le modifiche ai sorgenti inclusi sono descritte in [`Packages/PLzmaSDK/PATCHES.md`](Packages/PLzmaSDK/PATCHES.md) e [`Packages/ArchiveCodecs/README.md`](Packages/ArchiveCodecs/README.md).
