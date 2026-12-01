#!/bin/zsh
# Publica una versión para las actualizaciones automáticas (Sparkle).
#
#   scripts/release.sh 2.0.1            compila, empaqueta y firma en dist/ (no publica nada)
#   scripts/release.sh 2.0.1 --publish  además crea el release en GitHub con el zip y appcast.xml
#
# La clave privada de firma está en el llavero de este Mac (cuenta "salsamania"); sin ella no se
# pueden firmar actualizaciones. Guardar una copia: generate_keys --account salsamania -x archivo
set -euo pipefail

VERSION="${1:?Uso: scripts/release.sh <versión> [--publish]}"
PUBLISH="${2:-}"
REPO="rvizcaino80/vmusic"
# Rama de ese repositorio con el código nativo (la principal conserva la app Electron anterior).
BRANCH="native"
ROOT="${0:A:h:h}"
cd "$ROOT"

[[ -x Vendor/bin/yt-dlp-dist/yt-dlp_macos && -x Vendor/bin/ffmpeg ]] || { echo "Faltan los binarios en Vendor/bin (scripts/fetch-binaries.sh)"; exit 1; }

# El número de compilación es lo que compara Sparkle: siempre creciente.
BUILD=$(date +%Y%m%d%H%M)
sed -i '' -E "s/(MARKETING_VERSION: )\"[^\"]*\"/\1\"$VERSION\"/; s/(CURRENT_PROJECT_VERSION: )\"[^\"]*\"/\1\"$BUILD\"/" project.yml
xcodegen generate >/dev/null

xcodebuild -project Salsamania.xcodeproj -scheme Salsamania -configuration Release -derivedDataPath build build | grep -E "error:|BUILD"
APP="build/Build/Products/Release/Salsamania.app"
[[ -d "$APP" ]] || { echo "No se generó la app"; exit 1; }

BIN="build/SourcePackages/artifacts/sparkle/Sparkle/bin"
rm -rf dist && mkdir -p dist
ZIP="dist/Salsamania-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# Genera appcast.xml con la firma EdDSA del zip.
"$BIN/generate_appcast" --account salsamania \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" dist

echo "Listo: $ZIP y dist/appcast.xml (versión $VERSION, compilación $BUILD)"

if [[ "$PUBLISH" == "--publish" ]]; then
  # El release etiqueta la rama remota: lo que se publica tiene que estar subido.
  git fetch -q origin "$BRANCH" 2>/dev/null || true
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse "origin/$BRANCH" 2>/dev/null)" ]] || { echo "Sube primero los cambios a origin/$BRANCH"; exit 1; }
  gh release create "v$VERSION" "$ZIP" dist/appcast.xml --repo "$REPO" --target "$BRANCH" --latest --title "Salsamanía $VERSION" --notes "Versión $VERSION"
  echo "Publicado en https://github.com/$REPO/releases/tag/v$VERSION"
else
  echo "No se publicó nada. Para publicar: scripts/release.sh $VERSION --publish"
fi
