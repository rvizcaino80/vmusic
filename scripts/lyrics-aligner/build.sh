#!/bin/bash
# Empaqueta el alineador de letras (stable-ts) como un ejecutable para el bundle: Vendor/bin/lyrics-aligner.
# Es opcional: sin él, la app usa las etapas en Swift y, si no bastan, la letra sin corregir.
# El ejecutable pesa varios cientos de MB (incluye PyTorch).
set -euo pipefail
cd "$(dirname "$0")"
python3 -m venv .venv
.venv/bin/pip install --upgrade pip
.venv/bin/pip install stable-ts pyinstaller
.venv/bin/pyinstaller --onefile --name lyrics-aligner --collect-all stable_whisper --collect-all whisper align.py
cp dist/lyrics-aligner ../../Vendor/bin/lyrics-aligner
echo "Listo: Vendor/bin/lyrics-aligner"
