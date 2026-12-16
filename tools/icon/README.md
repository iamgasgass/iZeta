# Generazione dell'icona

Script Python (Pillow) che disegnano l'icona di iZeta in vettoriale a 4096 px e la riducono a 1024 px.

```bash
pip install pillow
cd tools/icon
python3 make-app.py ../../Sources/iZeta/Resources/Assets.xcassets/AppIcon.appiconset   # chiara, scura, monocromatica
python3 make-folder.py ../../Sources/iZeta/Resources/Assets.xcassets/FolderIcon.imageset
python3 make-folder.py ../../Sources/iZeta/Resources/Assets.xcassets/FolderIconFilled.imageset filled
```

- `geom.py`: geometria comune; cartella con linguetta in un solo tracciato con angoli raccordati.
- `make-app.py`: icona dell'app con la Z a cerniera. Le estremità della diagonale sono calcolate in modo che i bordi combacino con le barre.
- `make-folder.py`: cartella azzurra usata nelle liste dei file; con `filled` la versione con il foglio bianco, per le cartelle che contengono qualcosa.

Dopo aver rigenerato l'icona, copia `AppIcon.png` e `AppIcon-Dark.png` anche in `AppMark.imageset` (`AppMark.png`, `AppMark-Dark.png`) e aggiorna `docs/icon.png`.
