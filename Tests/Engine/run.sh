#!/bin/bash
# Uso: Tests/Engine/run.sh   (da qualsiasi cartella, su macOS con Xcode)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
rm -rf "$here/Sources"
mkdir -p "$here/Sources/Engine"
cp -R "$root/Sources/iZeta/Archive/." "$here/Sources/Engine/"
cp -R "$root/Sources/iZeta/Core/." "$here/Sources/Engine/"
cp "$here/Support/"*.swift "$here/Sources/Engine/"
cp "$root/Sources/iZeta/Files/IconAnalysis.swift" "$root/Sources/iZeta/Files/DocumentIconComposer.swift" "$here/Sources/Engine/"
cd "$here"
swift test "$@"
