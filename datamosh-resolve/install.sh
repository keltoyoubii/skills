#!/bin/bash
# Installe le panneau Datamosh dans DaVinci Resolve Studio (macOS).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$HOME/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Edit"
ENGINE_DIR="$HOME/Library/Application Support/Datamosh"

command -v brew >/dev/null || { echo "Homebrew manquant : https://brew.sh"; exit 1; }
for pkg in ffmpeg python; do brew list "$pkg" >/dev/null 2>&1 || brew install "$pkg"; done

mkdir -p "$SCRIPTS" "$ENGINE_DIR"
cp "$HERE/Datamosh.lua" "$SCRIPTS/Datamosh.lua"
cp "$HERE/mosh_engine.py" "$ENGINE_DIR/mosh_engine.py"
echo "OK. Redémarre Resolve, puis : Workspace > Scripts > Edit > Datamosh"
