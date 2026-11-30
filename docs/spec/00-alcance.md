# Alcance de la versión nativa (decidido el 2026-11-29)

Reescritura nativa (Swift, Apple Silicon) de la app Electron `v-music-frontend` (Salsamanía v1.7.3).
Los archivos 01–03 de esta carpeta son el inventario de la app original.

## Decisiones del usuario
- **Fuente única: YouTube Music / YouTube.** Fuera: Apple Music (gamdl, cookies), Deezer,
  columna "F", desplegable de fuente y todo lo relativo a "fuente". Las canciones ya
  importadas de Apple Music siguen sonando (son MP3 locales).
- **Fuera**: letras, visualizador central, M3U.
- **Datos**: en el primer arranque se importa una COPIA de la base de datos y portadas de la
  app Electron. Se usa la misma carpeta de música (`~/Music/SalsamaniaLibrary`).
- **Diseño**: mismo layout (decks a la izquierda, cola a la derecha, barra lateral de iconos,
  panel superpuesto, 11 temas), con controles estándar de macOS.
- **Ubicación**: este repositorio, independiente del proyecto Electron.

## Supuestos (no confirmados explícitamente)
- Lo que estaba roto por regresión se implementa como se diseñó: atajos ←/→ ↑/↓ ⌘Z,
  búsqueda sin acentos, reanudar tras suspensión.
- El tempo se aplica en tiempo real (AVAudioUnitTimePitch); no se generan `_speed.mp3`.
- Notas y zoom de portada pasan a la base de datos (antes en localStorage).

## Cambios pedidos el 2026-11-29 (segunda ronda)
- Tipografía GitLab Sans (incluida en el bundle) e icono propio (`scripts/make-icon.swift`).
- Sin alias de dispositivos de audio.
- yt-dlp se mantiene dentro de la app (no se actualiza por fuera del bundle).
- La portada de YouTube sale de `https://music.youtube.com/watch?v=<id>&list=RDAMVM<id>` (carátula
  cuadrada); la miniatura del vídeo solo es el último recurso.
- Los ajustes se aplican al momento (sin botón Guardar).
- Eliminar una canción manda el MP3 a la Papelera.
- La cola se guarda y se recupera al abrir; las operaciones destructivas tienen "Deshacer".
- El logo usa los colores del tema y ocupa el alto libre entre los decks.

## Pruebas
- `xcodebuild test` ejecuta `SalsamaniaTests` (lógica sin audio ni datos reales).
- Ganchos de arranque (solo Debug): `-testDataDir <carpeta>` hace que la app use una copia de los
  datos; usarlo siempre junto a `-testPlay`, `-testQueue`, etc. para no tocar la biblioteca real.
- Sin panel de registro de cambios.
- Panel "Solución de problemas" (solo visible si hay canciones sin archivo de audio).
- El texto del logo se puede cambiar en Ajustes; con otro texto se dibuja con la fuente Lobster (OFL).
- Iconos de la barra lateral tomados de Iconify (akar-icons, ant-design, uix-solid, material-symbols, at-icons, clarity).

## Añadido el 2026-11-29 (tercera ronda)
- Tempo (BPM) y tonalidad estimados por canción (`Audio/TrackAnalysis.swift`), analizados en segundo plano.
- Mezcla con tempo igualado (ajuste, hasta ±8 %), aviso de salto de tempo en la cola.
- Armado de sets por bloques de etiqueta y duración (`Mix/SetBuilder.swift`), dentro del panel de playlists.
- Efectos de ambiente (`Audio/SoundBoard.swift`): sonidos generados por código, con archivo propio opcional.
- Edición en lote de etiquetas y artistas; descarga de playlists enteras con revisión previa.
- Diálogos propios (sin alertas del sistema), actualizaciones con Sparkle, panel de solución de problemas.
- El disco gira con Core Animation, no con la interfaz.
- El tempo y la tonalidad no se muestran en biblioteca, cola ni deck: solo como etiquetas en la información de la canción.
- Efectos de ambiente: panel propio; cada efecto tiene nombre, emoji y archivo MP3 o WAV. Los diez primeros se lanzan con las teclas 1–9 y 0. No hay nada de efectos en la ventana principal.
- La lista de canciones de la biblioteca es propia (no `Table`), por rendimiento.

## Temas de la interfaz

- **Tema** (Ajustes → Apariencia): «Clásico» o «Moderno». Se guarda en `uiTheme`.
- **Clásico**: la interfaz original. Su esquema de color es uno de los de `ColorScheme11.all` (`colorSchemeID`). Paneles siempre claros.
- **Moderno**: decks lado a lado como tarjetas, barra de mezcla y cola debajo, barra lateral a la izquierda, sin logo. Esquema «Oscuro» (por defecto) o «Claro» (`modernScheme`); paneles y diálogos usan el mismo esquema.
- Los colores comunes salen de `Ink` (`Salsamania/UI/Ink.swift`). En los paneles los grises se escriben como en claro con `Ink.gray(_:)`, que los convierte cuando el panel es oscuro. Las vistas propias de Moderno están en `ModernViews.swift`.
