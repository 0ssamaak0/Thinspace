#!/bin/bash

# Usage: ./scripts/create-dmg.sh [path/to/Thinspace.app] [output_dir]
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DEFAULT_DIR="$HOME/Downloads/Thinspace"
APP_PATH="${1:-$DEFAULT_DIR/Thinspace.app}"
OUTPUT_DIR="${2:-$DEFAULT_DIR}"

if [[ ! -x "$APP_PATH/Contents/MacOS/Thinspace" || ! -f "$APP_PATH/Contents/Resources/AppIcon.icns" ]]; then
    echo "Expected a built Thinspace.app at $APP_PATH" >&2
    exit 1
fi

# Write Finder metadata directly. Never drive the user's open Finder windows.
if command -v dmgbuild >/dev/null 2>&1; then
    packager=(dmgbuild)
elif command -v uvx >/dev/null 2>&1; then
    packager=(uvx dmgbuild@2.0.0)
else
    echo "Install dmgbuild 2.0.0 or uv to create the disk image. See build_instructions.md." >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
WORK="$(mktemp -d "$OUTPUT_DIR/.thinspace-dmg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

xcrun swift "$HERE/dmg/Render.swift" "$HERE/dmg/Valley.jpg" "$WORK"
tiffutil -cathidpicheck "$WORK/Install.png" "$WORK/Install@2x.png" -out "$WORK/Install.tiff"
"${packager[@]}" --no-hidpi -s "$HERE/dmg/layout.py" \
    -D "app=$(cd "$APP_PATH" && pwd)" -D "background=$WORK/Install.tiff" \
    Thinspace "$WORK/Thinspace.dmg"

# Keep the last working package until the new one has passed verification.
hdiutil verify -quiet "$WORK/Thinspace.dmg"
mv -f "$WORK/Thinspace.dmg" "$OUTPUT_DIR/Thinspace.dmg"
echo "Created $OUTPUT_DIR/Thinspace.dmg"
