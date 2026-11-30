#!/bin/bash
# Copia yt-dlp, ffmpeg, aacgain y deno desde el proyecto Electron a Vendor/bin.
set -euo pipefail
SRC="${1:-$HOME/Work/Personal/v-music-frontend/resources/bin}"
DST="$(cd "$(dirname "$0")/.." && pwd)/Vendor/bin"
mkdir -p "$DST"
for b in yt-dlp ffmpeg aacgain deno; do
  cp -f "$SRC/$b" "$DST/$b"; chmod 755 "$DST/$b"
done
ls -lh "$DST"
