#!/bin/bash
# Regenerate the app icon: ./scripts/render-icon.sh
# Draws every icon variant with scripts/make-icon.py into a temporary folder, renders the shipped one
# (e-l45-c70) to Resources/icon-1024.png, then cleans up. Run make-app.sh afterwards to package.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -O scripts/svg2png.swift -o "$TMP/svg2png"
python3 scripts/make-icon.py "$TMP/icons"
"$TMP/svg2png" "$TMP/icons/e-l45-c70.svg" Resources/icon-1024.png 1024
echo "Updated Resources/icon-1024.png"
