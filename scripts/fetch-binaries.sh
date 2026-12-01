#!/bin/bash
# Prepara Vendor/bin con las herramientas que van dentro de la app.
#
#   - ffmpeg, aacgain y deno se copian del proyecto Electron.
#   - yt-dlp se baja de sus publicaciones oficiales en su versión ya descomprimida (yt-dlp_macos.zip),
#     se comprueba su suma y se deja en Vendor/bin/yt-dlp-dist. Arranca en décimas de segundo; la de un
#     solo archivo se descomprime en cada uso y tarda unos 6 s.
#
#   scripts/fetch-binaries.sh [carpeta-del-proyecto-electron/resources/bin] [versión-de-yt-dlp]
set -euo pipefail
SRC="${1:-$HOME/Work/Personal/v-music-frontend/resources/bin}"
YTDLP_VERSION="${2:-2026.11.23}"
DST="$(cd "$(dirname "$0")/.." && pwd)/Vendor/bin"
mkdir -p "$DST"
for b in ffmpeg aacgain deno; do
  cp -f "$SRC/$b" "$DST/$b"; chmod 755 "$DST/$b"
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
gh release download "$YTDLP_VERSION" --repo yt-dlp/yt-dlp --pattern "yt-dlp_macos.zip" --pattern "SHA2-256SUMS" --dir "$WORK"
EXPECTED="$(grep ' yt-dlp_macos.zip$' "$WORK/SHA2-256SUMS" | cut -d' ' -f1)"
ACTUAL="$(shasum -a 256 "$WORK/yt-dlp_macos.zip" | cut -d' ' -f1)"
[[ -n "$EXPECTED" && "$EXPECTED" == "$ACTUAL" ]] || { echo "La suma de yt-dlp_macos.zip no coincide con la publicada"; exit 1; }
rm -rf "$DST/yt-dlp-dist" "$DST/yt-dlp"
mkdir -p "$DST/yt-dlp-dist"
unzip -q "$WORK/yt-dlp_macos.zip" -d "$DST/yt-dlp-dist"
[[ -x "$DST/yt-dlp-dist/yt-dlp_macos" ]] || { echo "No se encontró yt-dlp_macos en el zip"; exit 1; }
ls -lh "$DST"
"$DST/yt-dlp-dist/yt-dlp_macos" --version
