# Inventario Player/Audio + paneles secundarios (v-music-frontend)

Alcance leído completo: `Player.vue`, `Wave.vue`, `Download.vue`, `Edit.vue`, `AddMp3.vue`, `Settings.vue`, `Playlists.vue`, `Artists.vue`, `Tags.vue`, `Multiselect.vue`, `Changelog.vue`, `ContextMenu.vue`, `Versions.vue`, `useAudioOutput.js`, `useCoverArt.js`, `useLyrics.js`, `stores/player.js`, `types/*.d.ts`.
Leído parcialmente (solo lo que orquesta al player): `App.vue` (5604 líneas), `main/index.js`, `main/backend/server.base.cjs`, `stores/settings.js`, `useKeyboardShortcuts.js`, `useSongEditing.js`, `lib/api-client.js`. No se ejecutó la app: todo sale de lectura de código.

Rutas base: `/Users/rvizcaino/Work/Personal/v-music-frontend/src/renderer/src/` (abreviado `R/`), `/Users/rvizcaino/Work/Personal/v-music-frontend/src/main/` (abreviado `M/`).

Aviso general: gran parte de la lógica "de player" NO está en `Player.vue` sino en `R/App.vue` (automix, preview, ducking, atajos, media keys, energía). Además hay un refactor a stores/composables a medio hacer: varios composables están desconectados o rotos (ver sección 8).

---

## 1. Arquitectura del player

### Decks y motor
- **2 decks** fijos: `player1` (position `top`, deck A) y `player2` (position `bottom`, deck B) — `R/App.vue:883-902` y `968-987`. Un tercer reproductor independiente para **preview** (`new Audio()`), `R/App.vue:2590-2603`.
- Cada deck = **WaveSurfer.js con backend `MediaElement`** sobre un `<audio>` creado a mano (`preload=auto`, `crossOrigin=anonymous`, `preservesPitch=true`) — `R/components/Player.vue:391-423`. **No hay grafo WebAudio** en la ruta de audio: volumen = `HTMLMediaElement.volume`, tempo = `playbackRate`.
- El audio se carga desde URL `file://` devuelta por IPC `backend:get-media-url` → `<MUSIC_ROOT>/<folder>/<ytid>.mp3` (`M/backend/service.cjs:462-468`). Todo es MP3 192k.
- El deck se **destruye y recrea** (`destroyCurrentPlayer()` + `init()`) al terminar/expulsar/saltar cada canción (`Player.vue:536-563`, `581-609`, `1179-1216`).

### Máquina de estados (numérica) — `R/App.vue:1600-1609`
`Sin Carga=10, Cargando=20, Listo=30, Reproduciendo=40, Pausado=50, Cambiando=60 (crossfade saliente), Detenido=70 (nunca se asigna), Nivelando=90`. `Player.vue` referencia además `statuses.Placa`, que **no existe** (undefined).
- `load` → Cargando, interacción off, seek 0 (`Player.vue:455-467`)
- `ready` → Listo, aplica sink, portada, velocidad inicial, emite `loaded` (`469-512`)
- `play` → Reproduciendo, interacción on, incrementa playcount una vez por carga (`514-530`)
- `pause` → Pausado (`532-534`)

### Automix / crossfade (parámetros exactos)
Lógica en `calculateVolume(ct)` (`Player.vue:611-660`), llamada en cada `timeupdate` mientras el estado es Reproduciendo/Cambiando/Nivelando.
- `left = toPlaybackTime(end) - ct` (tiempo restante hasta el marcador de fin).
- **Disparo**: cuando `left <= crossfaderTime` **o** cuando el fade natural detectado por backend se alcanza.
- Al disparar (solo desde Reproduciendo): estado → `Cambiando`, interacción con la onda desactivada, cursor pasa a color crossfader (rojo `#FF0000` por defecto), emite `fading`.
- **Curva del deck saliente: lineal**, `vol = clamp(restante / max(0.1, crossfaderTime), 0, 1)` (`656-657`). Fuera de crossfade se fuerza `vol = 1.0` en cada tick (`644-647`).
- **Deck entrante: NO hace fade-in**. `songFading()` simplemente llama `play()` en el otro deck si está Listo/Pausado y `autopause` está apagado (`R/App.vue:3694-3707`); entra a volumen 1.0. Es un fade-out lineal + arranque en seco, no equal-power.
- **Fin del crossfade**: en estado Cambiando, cuando `ct > playbackEnd` (o `ct >= forcedFadeEndAt`) → emite `finished(song)`, resetea metadata, `stop`, destruye/recrea, estado `Sin Carga`, emite `stopped` (`623-641`).
- `crossfaderTime`: `Settings.vue` permite 0–10 (default del formulario 1; default del store 8 — `R/stores/settings.js:15`). `normalizeSettings` usa `Number(x) || 8`, así que **0 se convierte en 8** al pasar por el store.
- `Player.vue:271` lee `vmusic_settings` **una sola vez al montar** (`savedSettings`): cambiar el crossfader en Ajustes no surte efecto en los decks hasta reiniciar la app.

### Fade profile (detección de fade natural) — "modo final"
- Tres modos (`finalModeLabel`, `Player.vue:320-325`, calculado pero no se muestra en el template): **Manual** (hay marcador `end` explícito), **Automático** (backend detectó fade), **Exacto** (ninguno).
- Marcador manual = `end > 0` y `end < duration - 0.25` (`732-739`). Si hay marcador manual, **no** se consulta el fade profile (`757-766`).
- `GET /songs/fade-profile/:id` → `{hasFade, fadeStartSec, confidence}`. En cliente: si `ct >= min(fadeStartSec, end - max(0.1, crossfaderTime))` → se fija `forcedFadeEndAt = ct + max(0.1, crossfaderTime)` y arranca el crossfade ahí (`787-799`, `615-621`).
- Algoritmo backend (`M/backend/server.base.cjs:611-741`, versión `v11`): analiza los **últimos 10 s** a 11025 Hz, RMS en ventanas de **0.2 s**, suavizado media móvil de 3; umbral = **50 % del máximo**; cruce sostenido ≥ 1 s (5 frames, tolerancia ×1.05); valor final ≤ 0.9×umbral; caída ≥ 15 % del baseline respecto a 1.2 s previos; máximo 1 frame de rebote (>1.02×umbral); fade mínimo **1.05 s**. Cache en `.fade_profile_cache.json` con huella (versión + ruta + tamaño + mtime + duración).

### Tempo / pitch
- Offset por canción `speed_added` en puntos porcentuales, rango **−50…+50**, paso ±1 (`Player.vue:291-292`, `1255-1274`). Más `baseSpeed` global (Ajustes, −20…+20).
- `rate = clamp(1 + (speed_added + baseSpeed)/100, 0.5, 1.8)` (`713-718`).
- **Dos modos** con indicador:
  - Nativo: `playbackRate` + `preservesPitch` (icono onda cian).
  - Preprocesado: archivo `<ytid>_speed.mp3` generado con ffmpeg `atempo` a 192k (icono disco verde lima); en ese caso `playbackRate = 1` (`1276-1283`).
- Flujo: al cambiar velocidad → debounce **3200 ms** → `POST /songs/preprocess-speed {id, rate}`; al terminar, si el deck **no** está sonando, se cambia al archivo procesado con micro-fade (**90 ms** bajada a `clamp(vol×0.35, 0.08, 1)`, recarga, restaura posición, **140 ms** subida). Si está sonando, se difiere (queda en modo nativo) (`966-1094`, `911-957`).
- Al cargar canción con rate ≠ 1: consulta `GET /songs/speed-version/:id`; si existe y coincide el rate (±0.001) carga directamente la variante speed; si no, carga original y lanza preproceso inmediato (`1136-1160`). Mientras deck A preprocesa, `next` queda bloqueado (`R/App.vue:1975-1991`, `2041-2045`).
- Solo existe **una** variante speed por canción (se sobreescribe). Limpieza de cache: TTL 30 días / 20 GB máx (`server.base.cjs:148-154`).
- Conversión de tiempos fuente↔reproducción con `toPlaybackTime/toSourceTime` (dividir/multiplicar por el rate del archivo procesado) — marcadores start/end, fade y regiones dependen de esto (`741-755`).
- Cada cambio emite `speed` → `App.saveSpeed` → `POST /songs/save-speed {id, speed}` (persistente por canción) (`R/App.vue:3972-3987`).
- **No hay pitch independiente, ni BPM, ni sync, ni key.**

### Marcadores start/end (único tipo de "cue")
- `song.start` / `song.end` en segundos. Al decodificar, el deck hace `setTime(start)`; `end` por defecto = duración (`Player.vue:428-437`).
- **No hay hot cues, loops ni EQ/filtros.** Las "regiones" son solo sombreado visual de las zonas recortadas.

### Ganancia / normalización
- No hay normalización en reproducción. `normalize: true` de WaveSurfer es solo visual.
- En backend, al guardar descarga: recorte de silencios con ffmpeg (`areverse,atrim=start=0.2,silenceremove=start_periods=1:start_silence=0.1:start_threshold=0.02` aplicado a ambos extremos) y, **solo si existe `VMUSIC_AACGAIN_BIN`**, `aacgain -r -k` (`server.base.cjs:2149-2201`). Import de MP3 local no recorta ni normaliza.

### Volumen
- `applyVolume(target)` = `baseVolume × previewDuckMultiplier` (`810-823`). `animateVolumeTo` lineal por rAF con token de cancelación (`825-864`).
- **Ducking**: si preview (o el editor de onda) suena y **preview y decks comparten el mismo dispositivo**, ambos decks se multiplican por **0.2** (`R/App.vue:1664`, `1739-1761`; `Player.vue:1338-1341`).
- No hay control de volumen por deck en la UI (`setVolume` existe pero no se expone ni se usa).

### Preview / pre-escucha (audífonos)
- Un `Audio` global con `setSinkId(previewSinkId)` (`R/App.vue:2674-2741`).
- Es **mantener pulsado**: `mousedown/touchstart` inicia, `mouseup/mouseleave/touchend` detiene y vuelve a 0.
- Tres puntos de entrada:
  1. Botón audífonos en fila de biblioteca: **previsualiza desde la posición del click** → `startRatio = (clientX - rect.left)/rect.width` del botón; si `0 < ratio < 1` → `currentTime = ratio × duration`; si no, desde `song.start` (`R/App.vue:513`, `2663-2672`, `2703-2723`).
  2. Botón audífonos en el deck (solo si el deck no está Reproduciendo y hay canción): desde `song.start` (`Player.vue:110-122`, `R/App.vue:4730-4734`).
  3. Fila de la playlist: mantener pulsado **500 ms** inicia preview (icono audífonos en la fila) (`R/App.vue:1695`, `3750-3775`).
- Preview siempre usa el archivo original (sin velocidad). Al cambiar de panel se detiene (`setOption` → `stopPreview`).
- Errores: `AbortError` silencioso; otros → `alert('No se pudo reproducir la previsualización en los audífonos.')`. Dispositivo desaparecido (`NotFoundError`) → `previewSinkId = null`.

### Salidas de audio
- Principal (`deckSinkId`) para ambos decks, Secundaria (`previewSinkId`) para preview y editor de onda. `setSinkId` ignora `''`/`'default'` (`Player.vue:1343-1355`).
- Auto-resolución al arrancar (versión activa en `App.vue:2509-2588`): usa el recordado si existe; si no, el que contenga **"built-in"**; si no, el primero. Se persiste en `vmusic_settings`. (La versión de `useAudioOutput.js` con regex de audífonos `/(head(phone|set)|aud[ií]fono|auricular|earbud)/i` no es la que se ejecuta; de ese composable App solo usa `normalizeOutputDeviceId`.)
- Enumeración pide `getUserMedia({audio:true})` si no hay labels.

### Controles de transporte (en `App.vue`)
- **Play** (`3664-3675`): apaga autopausa, reproduce el deck listo preferido (último activo; en el primer play siempre deck A).
- **Pause** (`3677-3686`): pausa decks en Reproduciendo. Deshabilitado durante `Cambiando`.
- **Next** (`3989-3996` + `Player.next()` `581-609`): **corte seco** del deck activo (sin fade), emite `finished`+`stopped`+`fading` → arranca el otro deck. Requiere que el otro esté listo.
- **Autopausa** (checkbox, visible solo si algo suena): impide que el siguiente deck arranque al terminar el actual.
- **Carga automática** (`loadPlayers`, `3521-3578`): cuando un deck queda en `Sin Carga`, toma la primera canción de la playlist (la saca de la cola); deck B se carga **1000 ms** después del A si ambos están vacíos.
- **Cargar a deck A/B manual** (`loadDeck`, `loadLibrarySongToDeck`, `3580-3643`): si el deck tiene canción Lista/Pausada, se **intercambia** (la canción desplazada vuelve a la playlist); deshabilitado si el deck está Reproduciendo/Cambiando.
- **Expulsar disco**: click en el CD (si no está Reproduciendo/Cambiando/Nivelando/Cargando) → descarga el deck, y `checkPlayers` lo rellena con la siguiente (`Player.vue:282-290`, `1192-1216`).

### Fin de pista y errores
- `finish` de WaveSurfer (fin real del archivo): emite `finished`, resetea, recrea, `Sin Carga`, `stopped` (**no** emite `fading`) (`536-563`).
- Error de carga: solo `console.warn`; si estaba Cargando → `Sin Carga`. **No auto-salta** a la siguiente (comentario explícito, `443-453`). No se emite `stopped`, así que el deck queda vacío con la canción ya consumida de la playlist.
- `play()` protegido: solo en Listo/Pausado, traga `AbortError` (`347-370`).

### Integración sistema
- Media Session: play/pause/next/previous(=reinicia a `start`)/stop; metadata título, artistas, álbum "Salsamanía" (`R/App.vue:4274-4337`). Teclas multimedia hardware (`4339-4380`).
- Energía: en `suspend`/`lock-screen` guarda qué decks sonaban; en `resume`/`unlock-screen`, tras **900 ms**, reaplica sink y reanuda (`4398-4443`). Main mantiene `powerSaveBlocker` (app y pantalla).
- Historial: cada `finished` registra la canción en `vmusic_song_history` (límite `historyLimit`).
- Playcount: `POST /songs/increment-playcount/:id` en el primer `play` de cada carga.

---

## 2. Waveform

### En los decks
- WaveSurfer decodifica el MP3 completo en cliente en cada carga; **no hay cache de picos**.
- Opciones: `normalize:true`, `barHeight:1`, `height:'auto'`, `fillParent:true`, sin zoom ni scroll; alto fijo **132 px** (`Player.vue:399-410`, `2062-2068`).
- Colores por tema: deck A `--vm-player-wave-a` (fallback `#EAB308`), deck B `--vm-player-wave-b` (`#EC4899`); progreso = `color-mix(wave 72%, black 28%)`; cursor blanco, rojo en crossfade.
- Regiones no editables (`rgba(255,255,255,0.28)`): `inicio` [0, start] y `final` [end, duración] (`1543-1573`).
- **Interacción**: click en la onda = seek, habilitado solo tras `play` (deshabilitado en carga, Listo sin reproducir, y durante crossfade). Click sobre región no hace seek.
- La onda está oculta en `Sin Carga`. Deck A muestra la onda arriba y el encabezado abajo (layout invertido); deck B al revés.
- `refreshWaveform` / `forceWaveformRebuild` existen para re-render tras fullscreen pero **no se llaman** desde `App.vue`.

### Editor de onda (`Wave.vue`)
- Instancia propia (WebAudio por defecto), alto 600, `minPxPerSec` inicial **30**, autoscroll + autocenter, scrollbar visible.
- Dos marcadores arrastrables rojos (`rgba(255,0,0,0.85)`): "Inicio" en `start`, "Fin" dibujado en **`end − 0.3 s`** (`Wave.vue:110-133`).
- Clamps: start ∈ [0, end−0.01], end ∈ [start+0.01, duración].
- Zoom: slider 0–30 px/s, botones ±5.
- Play/pause; se pausa solo al llegar a `end`. Sale por el dispositivo secundario; activa ducking de decks.
- "Guardar" → emite `{start, end}` → `POST /songs/update-markers/:id` → actualiza decks que tengan esa canción y vuelve a la biblioteca (`R/App.vue:3955-3970`).

---

## 3. UI del deck (controles e indicadores)

`Player.vue` template (`1-185`):
- **CD giratorio**: marco circular `clamp(174px, 15.84vw, 242px)` con fondo `cd-bg.png`; portada circular al 94 % con opacidad 0.9 y zoom `scale(1 + coverZoom×0.05)` (zoom 0–10 por canción); centro `cd-center.png` al 28 % (opacidad 0.3, o 0.75 sin portada). Gira solo en Reproduciendo: **8 s por vuelta, lineal, antihorario** (`rotate(-360deg)`). Sin portada: disco del color del deck al 70 %.
- Hover sobre el CD expulsable: overlay con icono papelera; tooltip "Expulsar disco".
- **Artistas**: cada uno es botón → abre biblioteca filtrada por ese artista. "Sin artista" si no hay. Si hay `cantante`: icono micrófono + nombre.
- **Título**: botón → abre panel Editar. "Sin canción" si vacío. `(compositor)` en gris si hay artista y compositor.
- **Botón audífonos**: preview mantener-pulsado (oculto si el deck suena o está vacío).
- **Velocidad** (oculto en Sin Carga): flechas ◀ ▶ (±1), valor con signo (verde >0, rojo <0, blanco 0), "Base: ±N", icono de modo (nativo/preprocesado).
- El deck que no está en Reproduciendo se muestra con **opacidad 40 %** (transición 300 ms).
- **No se muestran** tiempos transcurrido/restante, estado, ni BPM en el deck. `visibleStatusLabel`, `finalModeLabel` están calculados sin usar.

Zona central entre decks (`R/App.vue:903-967`):
- Por defecto: **logo SVG** de Salsamanía con animación "jello" de 1 s cada 10 s.
- Visualizador RMS de 8 barras + tiempo `mm:ss / mm:ss`: código completo pero **desactivado** (`false &&` en `App.vue:4038`).
- Panel de letras (anterior / actual grande / siguiente): **nunca se muestra** (ver sección 6).

Panel de playlist (derecha):
- Play/Pause, Next, checkbox Autopausa; mover al inicio (con Alt: al final), subir, bajar, quitar; cargar a A / B.
- Texto de estado: "N canciones" + **hora estimada de fin** ("Hoy a las h:mm A.M.", "Mañana…", "Pasado mañana…", "Aproximadamente en N días") = suma de duraciones de la cola + `left` de ambos decks (`2437-2476`).
- Icono de alerta amarilla si el artista sonó recientemente.

**No existe vista de audiencia/público** en estos archivos (solo `syncWindowDisplayMode`/fullscreen).

---

## 4. Panel de descarga (`Download.vue`)

### Fuentes
- UI acepta: Apple Music (`music.apple`), YouTube, YouTube Music, `youtu.be`, **Deezer** (`deezer.com`, `deezer.page.link`) (`247-252`).
- Backend real (`server.base.cjs:1941-2123`): YouTube/YT Music vía **yt-dlp** (`-f bestaudio/best`, `--no-playlist`, runtime deno/node); todo lo demás se trata como Apple Music vía **gamdl** (ID = query `?i=`, requiere cookies). **Deezer no está implementado** → error "No se pudo identificar la canción en la URL". Spotify se rechaza explícitamente como fuente.
- Spotify y Shazam (`shazam.com/song/`) sirven solo como **URL de metadata**.

### Flujo
1. Al abrir (cuando llegan los artistas): lee el **portapapeles**; si es URL soportada la pega y dispara el autocompletado; si no, habilita el formulario (`582-599`). El formulario arranca deshabilitado.
2. `onURLChange` (`783-849`):
   - Apple: `fetch` de la página, parsea el primer `<script>` (JSON-LD): título = primera letra mayúscula + **resto en minúsculas**; portada `image` con `1200`→`200`; artista = `audio.byArtist[0].name`.
   - YouTube: extrae ID, llama `https://www.youtube.com/oembed?...&format=json`: título, `author_name`, `thumbnail_url` como portada.
   - Deezer: no autocompleta.
3. Campo "URL de metadata" visible solo si la fuente no es Apple; parsea `og:title`, `og:image`, artista (Spotify: `music:musician_description` / `og:description` antes de " · "; Shazam: "Track - Artist", JSON-LD `MusicRecording`, o regex "listen to X by Y") (`851-929`).
4. `fillSongAndArtist` (`931-980`): título con primera mayúscula (resto intacto); artista: **quita sufijo `- Topic`** (`/\s*-\s*Topic\s*$/i`), divide por `, ; / & + y and feat. featuring ft. x`, deduplica, y por cada candidato busca coincidencia → un selector por artista.
5. Matching de artistas (`283-451`): exacto (minúsculas, espacios) → "perfecto"; si no, difuso: normaliza (sin acentos, `&`/`+`/`and`/`x`→`y`, quita feat/ft), score 1 si igual, 0.92 si uno contiene al otro (≥4 chars), si no solapamiento de tokens + 0.08 si coincide el primero; penaliza −0.12 artistas de un solo token frente a nombre multi-token; umbrales **0.95** (nombre completo) y **0.8** (por fragmentos); desempate por especificidad.
6. Si no hay coincidencia exacta: alerta "No se encontró coincidencia exacta para (X)." con botón **Crear** → `POST /artists`.
7. **Género automático**: al elegir Artista 1 → `POST /songs/filter-by-artist {artists:[id]}`, cuenta etiquetas de sus canciones (ignora `agregado-reciente` y `reciente`) y selecciona la más frecuente (desempate alfabético) (`744-781`).
8. Enviar (`612-718`): vacía el portapapeles; valida etiquetas ≥1, artistas ≥1, URL y título → "La información está incompleta"; fuente inválida → mensaje propio. Crea tarea, **resetea el formulario de inmediato** (permite descargas concurrentes), `POST /download {url}` → devuelve `ytid` → guarda nota local → `POST /songs/save {ytid, song, cantante, compositor, artists, duration, durationOriginal, songTags}` → emite `downloaded`, notificación del sistema "Descarga completada", guarda portada en `vmusic_cover_map[ytid]`.

### Campos
URL, URL metadata, vista previa de portada (192 px), Título, Cantante (opcional), Compositor (opcional, texto libre), Artista 1..N (select con búsqueda sin acentos + "Agregar artista N"), Etiquetas (modo tags: permite crear nuevas por nombre), Nota (solo local). Botón Descargar deshabilitado sin etiquetas.

### Progreso y errores
- No hay porcentaje: solo estados "Descargando…" → "Guardando…" → "Completada". Lista "Descargas en curso" y "Errores recientes" (con Cerrar).
- Tareas persistidas en `localStorage.vmusic_download_tasks`; watchdog cada 5 s marca error tras **5 min** sin actualización ("La descarga excedió el tiempo límite"). Contador de descargas en la barra lateral vía evento `vmusic-download-tasks-changed`.
- Errores backend: "Esa canción ya está en la biblioteca" (ytid duplicado), binario faltante, stderr de yt-dlp/gamdl (últimos 400 chars), fallo ffmpeg, "No se pudo leer la duración del mp3".

---

## 5. Otros paneles

### Edit (`Edit.vue`)
- Carga `GET /songs/:id`, `GET /tags` (excluye id **9998**), `GET /artists`.
- Botón "Ver original en Apple Music / Youtube" (`https://music.apple.com/co/song/<ytid>` o `https://www.youtube.com/watch?v=<ytid>`).
- Campos: Artistas (N selects), Título, Cantante, Compositor, "URL de portada o metadata" (imagen directa, Spotify o Shazam → `og:image`), enlace "Seleccionar imagen" (diálogo nativo jpg/jpeg/png/webp/gif/avif), enlace "Buscar en Spotify" (`https://open.spotify.com/search/<artistas título>`), vista previa en CD de 140 px, **Zoom de portada 0–10** (se guarda al instante en `vmusic_cover_zoom[ytid]`), Etiquetas (checkboxes), Nota local.
- Guardar (deshabilitado sin etiquetas): resuelve y cachea portada (`covers:cache-image` con `forceRefresh`), guarda en `vmusic_cover_map`, `POST /songs/update/:id {name, cantante, compositor, artists, tags}`, guarda nota, emite `updated` → refresca biblioteca y decks cargados.
- No valida título vacío; errores del POST se tragan en silencio.

### AddMp3 (`AddMp3.vue`)
- Selección por diálogo nativo (`mp3:import-file`, solo `.mp3`). Campos: Artistas, Título, Cantante, Compositor, Etiquetas (checkboxes). Sin nota ni portada.
- Guardar requiere archivo y título (artistas y etiquetas **opcionales**, a diferencia de Descargar). `POST /songs/import {filePath, name, cantante, compositor, artists, tags}`; backend recodifica a 192k y genera `ytid` = timestamp+random. Al guardar vuelve a la biblioteca.

### Artists (`Artists.vue`)
- Alta por nombre (`POST /artists`), lista alfabética con edición en línea (Enter o blur → `POST /artists/:id`), "Eliminar" solo si el artista no tiene canciones (`POST /artists/delete/:id`).
- Errores se guardan en `artistError` pero **no se muestran**. Cada blur dispara un POST aunque no cambie nada.

### Tags (`Tags.vue`)
- Alta y renombrado con **slugify** del nombre (`POST /tags/save`, `POST /tags/:id`). Oculta la etiqueta id 9998. Sin borrado. Errores no se muestran.

### Playlists (`Playlists.vue`)
- Lista `GET /playlists` (nombre, nº canciones, fecha DD/MM/YYYY). Click o botón play → modal "Cargar playlist" con **Reemplazar** / **Agregar al final** → `GET /playlists/:id` → emite `{songs: PlaylistSongs, mode, name}`.
- Renombrar (`PUT /playlists/:id`; 409 → "Ya existe una playlist con ese nombre"). Eliminar con `confirm()` (`DELETE /playlists/:id`).

### Settings (`Settings.vue`)
- Tabla de **alias de dispositivos** de salida (guardado en `vmusic_device_aliases` por deviceId, label y groupId).
- Campos: Tiempo de Crossfader (0–10), Agregados Recientes en horas (1–500), Historial reciente (1–200), Velocidad base (−20…20), Dispositivo Principal, Dispositivo Secundario, Excluir etiquetas (multi), Esquema de color (11: Atardecer, Aurora, Bosque, Campo, Chicle, Cobre, Deportivo, Oceano, Orquidea, Playa, Rubí), Funciones Avanzadas, Actualizar portadas automáticamente, botón "Buscar actualización".
- Guardar → escribe `vmusic_settings` y emite `saved` → App reaplica sinks, velocidad base en decks, portadas faltantes, historial, filtros, y cierra el panel (`R/App.vue:3859-3897`).

### Changelog / ContextMenu / Versions / Multiselect
- Changelog: lee `assets/changelog.json` empaquetado; acordeón por versión (colapsado), secciones new/fix/perf/refactor/other con emoji; pie "Powered by Salsamanía".
- ContextMenu: menú flotante negro con nombre de canción y acciones; emite `{action, id}`.
- Versions: plantilla de Electron (versiones Electron/Chromium/Node), no relevante.
- Multiselect: lista virtual (fila 26 px) de checkboxes ordenada alfabéticamente, filtro sin acentos, **Alt+click = "SOLO"** (selecciona únicamente ese), métodos `selectAll/selectNone/setSelected`.

---

## 6. Letras y portadas

### Letras
- Backend: `GET /lyrics?artist=&title=` → **LRCLIB** (`https://lrclib.net/api/get`), parsea LRC `[mm:ss.xx]`, cache en `.lyrics_cache.json` por `artista|título` en minúsculas (también cachea "no encontrado") (`server.base.cjs:1845-1939`).
- Cliente (`useLyrics.js`): búsqueda binaria de la línea activa; muestra anterior/actual/siguiente solo si son sincronizadas.
- **Está desconectado**: `fetchLyricsForPlayer` nunca se llama y `@timeupdate` no está enlazado en `<Player>` (el deck sí emite `timeupdate` cada 200 ms). Además usa `song.artists` (minúscula) cuando el dato real es `song.Artists`. Funcionalidad a medio hacer; en la app actual no aparece letra.

### Portadas
- Almacén: `localStorage.vmusic_cover_map[ytid]` → URL (remota o `file://` versionada con `?v=mtime`). Zoom en `vmusic_cover_zoom[ytid]`.
- Orígenes: miniatura YouTube / Apple / Spotify / Shazam al descargar; URL o archivo en Editar; **auto-resolución Spotify** si `autoUpdateCovers` está activo y la canción no tiene portada: main abre una ventana oculta a la búsqueda de Spotify, toma la primera pista y extrae su `og:image` (`Player.vue:1442-1541`, `M/index.js:1081+`), luego cachea a disco y emite `cover-updated`.
- Cache en disco por IPC `covers:cache-image {cacheKey, url, forceRefresh}`; el deck cachea en segundo plano cualquier portada remota al cargar (`1384-1414`).
- Discrepancia: Settings y Player tratan `autoUpdateCovers` como **false** por defecto; el store lo trata como **true**.

---

## 7. Llamadas a backend desde estos archivos

HTTP (`http://localhost:3000`, en realidad puenteado por IPC `backend:request`):

| Endpoint | Origen | Propósito |
|---|---|---|
| `POST /songs/increment-playcount/:id` | Player.vue:524 | Contador de reproducciones |
| `GET /songs/fade-profile/:id` | Player.vue:771 | Fade natural |
| `GET /songs/speed-version/:id` (`?use=1`) | Player.vue:868, 879 | Existencia/rate de variante speed; marca uso |
| `POST /songs/preprocess-speed {id, rate}` | Player.vue:1005 | Genera `_speed.mp3` |
| `POST /songs/save-speed {id, speed}` | App.vue:3984 | Persistir offset de velocidad |
| `POST /songs/update-markers/:id {start,end}` | App.vue:3958 | Guardar marcadores |
| `GET /songs/:id` | Wave.vue:90, Edit.vue:242 | Detalle de canción |
| `POST /download {url}` | Download.vue:668 | Descarga (yt-dlp / gamdl) |
| `POST /songs/save` | Download.vue:675 | Convertir, recortar silencios, crear registro |
| `POST /songs/filter-by-artist {artists}` | Download.vue:749 | Inferir género |
| `POST /artists`, `GET /artists`, `POST /artists/:id`, `POST /artists/delete/:id` | Download, Edit, Artists | CRUD artistas |
| `GET /tags`, `POST /tags/save`, `POST /tags/:id` | Edit, Settings, Tags | Etiquetas |
| `POST /songs/update/:id` | Edit.vue:339 | Actualizar metadata |
| `POST /songs/import` | AddMp3.vue:247 | Importar MP3 local |
| `GET/PUT/DELETE /playlists[/:id]` | Playlists.vue | Playlists guardadas |
| `GET /lyrics?artist&title` | api-client.js:191 | Letras (sin uso real) |

Externas directas desde el renderer: `fetch` de la página de Apple Music, YouTube oEmbed, páginas de Spotify/Shazam.

IPC (`window.electron2`): `getMediaUrl`, `cacheCoverImage`, `resolveSpotifyCover`, `importCoverFile`, `importMp3File`, `getClipboardText`, `emptyClipboard`, `checkAndPrepareCustomUpdater`, `onSystemPowerEvent`. Nota: en la rama sin `contextIsolation` de `src/preload/index.js` falta `importMp3File`.

localStorage: `vmusic_settings`, `vmusic_cover_map`, `vmusic_cover_zoom`, `vmusic_song_notes`, `vmusic_download_tasks`, `vmusic_device_aliases`, `vmusic_song_history`, `vmusic_center_visualizer`.

---

## 8. Comportamientos sutiles a preservar y cosas rotas/incompletas

### A preservar
- Crossfade = fade-out lineal del saliente + entrada en seco del entrante a volumen 1; "Next" manual es corte seco.
- Prioridad de fin: marcador manual > fade detectado > fin exacto; el fade detectado nunca dispara más tarde que `end − crossfaderTime`.
- Carga escalonada de deck B (1 s) y regla "primer play siempre en deck A".
- Intercambio de canción al cargar manualmente sobre un deck ocupado (la desplazada vuelve a la cola).
- Preview solo mientras se mantiene pulsado; posición según X del click en la biblioteca; 500 ms de pulsación en la playlist; ducking ×0.2 solo si comparten dispositivo.
- Velocidad: nativo inmediato + preprocesado diferido (3.2 s), sin cambiar de archivo mientras suena; bloqueo de Next mientras el deck siguiente preprocesa.
- Seek solo permitido tras iniciar reproducción y nunca durante crossfade.
- Error de carga no salta de canción.
- Reanudación tras suspensión/bloqueo (900 ms) reaplicando dispositivo.
- Título de Apple Music se pasa a "Primera mayúscula, resto minúsculas"; el de YouTube/Spotify solo capitaliza la primera letra.
- Etiqueta id 9998 oculta en Editar/Etiquetas; `agregado-reciente`/`reciente` ignoradas al inferir género.
- Notas y portadas son **locales** (localStorage), no están en la base de datos.

### Roto, muerto o inconsistente
1. **Atajos de teclado de seek/velocidad no funcionan**: `App.vue:4445-4502` usa `seekActivePlayer/adjustActivePlayerSpeed/resetActivePlayerSpeed` de `useKeyboardShortcuts.js`, que llaman a `player.seekTo`/`setPlaybackSpeed` (no existen en el deck) y no devuelven valor. La intención original (constantes en App): ←/→ = ±5 s vía `Player.seekBy` (con guarda de 10 s antes del fin), ↑/↓ = ±1 de velocidad, Cmd+Z / Cmd+Shift+Z = −1/+1, Cmd+Alt+Shift (izquierdos)+Z = reset. Decidir si la reescritura los restaura.
2. `stores/player.js` compara `status === 'playing'` (strings) contra estados numéricos: `activePlayer`, `isPlayerPlaying`, etc. nunca aciertan. `types/player.d.ts` tampoco refleja los estados reales.
3. Letras: backend completo, UI lista, pero sin cablear (sección 6).
4. Visualizador central RMS: deshabilitado con `false &&`.
5. `tempFade`/`volToNormal`/estado `Nivelando`/`Placa` (bajar a 0.6 en pasos de 0.1 cada 100 ms, esperar 3 s, subir en pasos de 0.05): expuesto pero nunca invocado; `statuses.Placa` no existe. Parece una función de "cuña/locución" abandonada.
6. `Player.vue:271`: ajustes leídos una vez → cambio de crossfader requiere reinicio; `crossfaderTime = 0` se vuelve 8 al pasar por el store.
7. Deezer anunciado en la UI pero no soportado en backend.
8. `Download.vue:661-662`: `songDuration`/`songDurationOriginal` siempre 0/'' (backend recalcula). `Download.vue:999`: `artistError` no está definido → excepción si falla crear artista. En URL de Apple no hay `try/catch`: si el fetch/JSON falla, el formulario queda deshabilitado.
9. En `Download.vue` el deck entrante recibe la portada solo tras guardar; `coverUrl` se limpia al escribir la URL de metadata aunque falle.
10. `refreshWaveform`/`forceWaveformRebuild`, `setVolume`, `load(url)`, `finalModeLabel`, `visibleStatusLabel`: código muerto.
11. `watch(autopause)` escribe `Pausado` directamente en el estado del otro deck (`App.vue:2343-2351`) — efecto cosmético dudoso.
12. Tres implementaciones divergentes de selección de dispositivos (App, `useAudioOutput.js`, Settings) y dos de defaults de ajustes (Settings: crossfader 1, recientes 24 h, historial 15; store: 8, 7, 100).
13. Artistas/Etiquetas: errores no visibles, POST en cada blur.
14. `useCoverArt.js` busca por `ytid` o `id`; el resto del código solo usa `ytid`.
