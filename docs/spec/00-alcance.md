# Alcance de la versión nativa (decidido el 2026-11-29)

Reescritura nativa (Swift, Apple Silicon) de la app Electron `v-music-frontend` (Salsamanía v1.7.3).
Los archivos 01–03 de esta carpeta son el inventario de la app original.

## Decisiones del usuario
- **Fuente única: YouTube Music / YouTube.** Fuera: Apple Music (gamdl, cookies), Deezer,
  columna "F", desplegable de fuente y todo lo relativo a "fuente". Las canciones ya
  importadas de Apple Music siguen sonando (son MP3 locales).
- **Fuera**: visualizador central, M3U. (Las letras quedaron fuera al principio y entraron el 2026-12-21: ver más abajo.)
- **Datos**: en el primer arranque se importa una COPIA de la base de datos y portadas de la
  app Electron. Se usa la misma carpeta de música (`~/Music/SalsamaniaLibrary`).
- **Diseño**: interfaz propia (decks lado a lado arriba, barra de mezcla, cola debajo, barra lateral
  de iconos a la izquierda y paneles superpuestos), en esquema oscuro o claro.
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

## Pruebas
- `xcodebuild test` ejecuta `SalsamaniaTests` (lógica sin audio ni datos reales).
- Ganchos de arranque (solo Debug): `-testDataDir <carpeta>` hace que la app use una copia de los
  datos; usarlo siempre junto a `-testPlay`, `-testQueue`, etc. para no tocar la biblioteca real.
- Sin panel de registro de cambios.
- Panel "Solución de problemas" (solo visible si hay canciones sin archivo de audio).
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

## Apariencia

- Hay una sola interfaz (la que antes se llamaba tema «Moderno»; el tema «Clásico» de la app original, con su logo y sus esquemas de color, se eliminó).
- **Esquema de color** (Ajustes → Apariencia): «Oscuro» (por defecto) o «Claro». Se guarda en `modernScheme`; ventana, paneles y diálogos usan el mismo.
- Los colores comunes salen de `Ink` (`Salsamania/UI/Ink.swift`). En los paneles los grises se escriben como en claro con `Ink.gray(_:)`, que los convierte cuando el panel es oscuro. Las vistas de la ventana principal están en `ModernViews.swift` y `ModernSidePanel.swift` (conservan el prefijo del antiguo tema).

## Añadido el 2026-12-21: letras sincronizadas

Panel «Letra» (⌘7) con la letra de la canción del deck activo, sincronizada con el audio real del archivo. Código en `Salsamania/Lyrics/`.

- **Cascada** (`LyricsEngine`): caché → LRCLIB → transcripción con WhisperKit → corrección lineal (Theil–Sen) → corrección por tramos → alineador externo → LRC sin corregir. Cada etapa solo corre si la anterior no pasa sus umbrales (`LyricsThresholds`).
- **Cuándo**: al cargar una canción en un deck (prioridad alta si suena) y para las dos siguientes de la cola. Una canción a la vez; se cancela si deja de interesar. El proceso de toda la biblioteca (Ajustes → Letras) solo avanza con el Mac enchufado y sin música sonando.
- **Caché**: `Lyrics/<hash>.json` en la carpeta de datos, con el hash del archivo como clave. El ajuste manual (⌘[ y ⌘], pasos de 0,5 s) va aparte en `Lyrics/offsets.json`.
- **Modelo**: `large-v3-turbo` comprimido (632 MB), se descarga la primera vez a `Lyrics/models`.
- **Opcionales, no incluidos en el bundle**: separación de voz (usa `demucs` si está instalado) y alineador `stable-ts` (`scripts/lyrics-aligner/`, se empaqueta con `build.sh` en `Vendor/bin/lyrics-aligner`). Sin ellos se transcribe la mezcla completa y, si la corrección no pasa, queda el LRC sin corregir con el aviso «Sincronización aproximada».
- **Diferencias con el spec**: la banda de ±30 s se centra en el desfase global más votado; las anclas fuera de orden se descartan quedándose con la secuencia creciente más larga; el error de la corrección por tramos es la mediana del error de cada ancla frente a sus vecinas; una letra sin tiempos y sin alineador recibe los tiempos de lo transcrito; el inicio de una línea descarta la primera palabra cuando el transcriptor la adelantó (pasa a menudo con Whisper sobre la mezcla); y el error de la recta deja fuera las anclas a más de 1 s, si son como mucho el 20 %.
- **Medido el 2026-12-21** con 10 canciones de la biblioteca (sin separación de voz): 9 corregidas, 1 sin corregir; 10–30 s por canción de 3–5 min. Falta comparar con tiempos marcados a mano.
- **Fuera (v1)**: karaoke palabra por palabra, traducción y edición de líneas.

## Añadido el 2026-12-30: grabar la sesión en video

- «Grabar video» en la barra de título y ⇧⌘R. Pide nombre y carpeta, lleva la ventana al mayor 16:9 que cabe, cuenta 3 segundos en silencio y graba. La canción vuelve a su comienzo al confirmar y arranca sola con el video, aunque estuviera sonando o en pausa; en plena mezcla se queda la que entra. Al terminar, la ventana vuelve a su tamaño.
- Sale la ventana tal como se ve, sin la barra de título, el cursor ni nada de la grabación. MP4 de 1920 × 1080, 30 cuadros por segundo, H.264 y AAC.
- El sonido se toma antes del volumen y del silencio de la app, y sin la pre-escucha.
- Para a mano (botón, atajo o barra de menús), con el apagado por tiempo, cuando se acaba la música, si el Mac entra en reposo o si queda poco disco. Al parar a mano se recorta el final y el audio baja en los últimos 3 segundos.
- Al guardar, deja junto al video «‹nombre› - capítulos.txt», para pegar en la descripción de YouTube, y «‹nombre›.srt», con las letras. El aviso del final tiene «Copiar capítulos».
- Un capítulo por canción, desde que entra en la mezcla. Los tramos de menos de 10 segundos se unen al vecino, y un salto o una pausa no crean otro. Con menos de tres canciones se avisa de que YouTube no los mostrará.
- El .srt usa las letras con tiempos ya guardadas y su ajuste manual. Las de «Sincronización aproximada» solo entran si se ajustaron a mano. En una mezcla, la letra cambia de canción a mitad del crossfade.
- Si la app se cierra de golpe, el archivo se puede ver hasta unos 15 segundos antes, y se avisa al volver a abrir.
- Desde macOS 14.4 no pide permisos: solo captura su propia ventana.
- El apagado por tiempo no tiene casilla: por defecto es ilimitado (∞), elegir un tiempo o una hora lo activa y ∞ lo desactiva. No se recuerda al cerrar la app.
