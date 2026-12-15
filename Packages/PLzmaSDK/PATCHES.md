# PLzmaSDK in iZeta

Sources: PLzmaSDK 1.6.2 (commit `4dbac7ac03ffd7f69ea5b03ec149683a351c37a9`), MIT license (see
`LICENSE`), which includes Igor Pavlov's LZMA SDK.

Changes:

1. `Package.swift`: library and sources only; the tests and the static/dynamic variants are left out.
2. `src/CPP/7zip/Archive/7z/7zDecode.cpp` and `7zEncode.cpp`: the password is converted to UTF-16LE
   with surrogate pairs. On Apple systems `wchar_t` is 32-bit, and the original code kept only the
   low 16 bits of each character. Passwords with emoji or other characters above U+FFFF were
   therefore incompatible with 7-Zip, WinRAR and Keka.
