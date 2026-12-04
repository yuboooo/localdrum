#!/bin/zsh
# One-time download of a high-quality acoustic drum kit for localdrum's sound (charts, "my version"):
# Virtuosity Drums by Versilian Studios — multi-sampled (velocity layers, round robins, close + overhead + room
# mics), CC0 (public domain). About 1.2 GB.
#   scripts/install-drumkit.sh   → ~/.local/share/localdrum/kits/virtuosity-drums
set -e
DEST="${LOCALDRUM_KITS:-$HOME/.local/share/localdrum/kits}/virtuosity-drums"
if [[ -f "$DEST/Programs/01-basic-kit.sfz" ]]; then echo "already installed: $DEST"; exit 0; fi
mkdir -p "$(dirname "$DEST")"
TMP="$(mktemp -d)"
echo "Downloading Virtuosity Drums (CC0, about 1.2 GB)…"
curl -fL --progress-bar "https://codeload.github.com/sfzinstruments/virtuosity_drums/tar.gz/refs/heads/master" -o "$TMP/kit.tgz"
echo "Unpacking…"
tar xzf "$TMP/kit.tgz" -C "$TMP"
rm -rf "$DEST"
mv "$TMP"/virtuosity_drums-* "$DEST"
rm -rf "$TMP"
echo "ready: $DEST"
