#!/usr/bin/env bash
set -euo pipefail

PROJ="$(cd "$(dirname "$0")" && pwd)"
OUT_ZIP="$PROJ/dist/Xixi-AIAutoMove.zip"
mkdir -p "$PROJ/dist"

cd "$PROJ"
rm -f "$OUT_ZIP"
zip -r -q "$OUT_ZIP" mods-unpacked/Xixi-AIAutoMove \
  -x "*.DS_Store" "*Thumbs.db" "*~" "*.swp" "*.pyc"

echo "Built release package: $OUT_ZIP"
ls -lh "$OUT_ZIP"
