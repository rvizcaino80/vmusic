# Inventario main process + backend — salsamania / vmusic v1.7.3

Rutas base: `M` = `/Users/rvizcaino/Work/Personal/v-music-frontend/src/main/index.js`, `S` = `.../src/main/backend/server.base.cjs`, `SV` = `.../src/main/backend/service.cjs`. Leí todos los archivos pedidos completos. Además consulté en solo lectura el sqlite real de userData para confirmar el esquema.

Hallazgo que condiciona todo lo demás: **no hay servidor HTTP en la app**. `SV:36-43` parchea `Module._load` y sustituye `express`, `cors` y `helmet` por mocks; `listen()` es no-op. Las rutas de `S` se registran en un array y se despachan por IPC (`backend:request`). El "puerto 3000" solo existe como URL ficticia que el renderer intercepta.

---

## 1. Base de datos y disco

### Ubicaciones en runtime
| Qué | Ruta | Ref |
|---|---|---|
| SQLite | `~/Library/Application Support/salsamania/vmusic.sqlite` (userData; override `VMUSIC_DB_PATH`) | `SV:93-137` |
| Seed inicial | Si no existe o pesa 0 bytes, copia desde `resourcesPath/db/vmusic.sqlite`, `cwd/src/main/backend/db/vmusic.sqlite` o `__dirname/db/vmusic.sqlite` | `SV:104-133` |
| Backups DB | `userData/db-backups/vmusic-YYYY-MM-DDTHH-MM-SS.sqlite` (hora local). Al arrancar, cada 30 min, en `before-quit` y por IPC `db:backup`. Conserva 10. Es `copyFileSync` simple | `SV:145-197`, `M:1973` |
| Música | `~/Music/SalsamaniaLibrary` (override `VMUSIC_MUSIC_DIR`) | `SV:74-83`, `S:140-143` |
| Audio de canción | `<music>/<folder>/<ytid>.mp3`, con `folder = 'm' + rand(0..99)` | `S:743-745`, `S:2126` |
| Versión con tempo | `<music>/<folder>/<ytid>_speed.mp3` + `<ytid>_speed.json` `{rate, updatedAt, lastUsedAt, useCount, sizeBytes}` | `S:747-833` |
| Descargas en tránsito | `<music>/<id>.<ext>` en la raíz (yt-dlp); gamdl puede dejarlo hasta 2 subcarpetas abajo | `S:1095-1138` |
| Portadas | `userData/covers/<cacheKey>.<jpg|png|webp|gif|avif>`; `cacheKey` saneado a `[a-zA-Z0-9_-]`. En la práctica la clave es el ytid (652 archivos) | `M:46-109` |
| Caché de letras | `userData/.lyrics_cache.json`, clave `artist|title` en minúsculas | `S:1845-1867` |
| Cookies Apple Music | `userData/cookies.txt` (formato Netscape; debe contener `media-user-token`) | `S:90-110` |
| Caché fade profile | `__dirname/.fade_profile_cache.json` | `S:326` |
| Caché audio features | `__dirname/.audio_feature_cache.json` | `S:325` |
| Temporales | `os.tmpdir()/salsamania-gamdl`, `vmusic-recognition-*.{webm,ogg,wav,m4a}`, `salsamania-update-*`, `salsamania-install-*.sh`, `salsamania-relocate-*.sh` | varios |

userData también contiene localStorage e IndexedDB de Chromium con estado del renderer; hay que migrarlo aparte.

### Esquema real (sqlite en producción)
Fechas guardadas como TEXT `YYYY-MM-DD HH:MM:SS.mmm +00:00` (formato Sequelize).

- **Songs**: `id` INTEGER PK AUTOINCREMENT; `ytid` VARCHAR(255); `folder` VARCHAR(255); `name` VARCHAR(255); `duration` INTEGER (segundos); `start` INTEGER; `end` INTEGER; `speed` INTEGER DEFAULT 0; `duration_original` VARCHAR(255) (`"MM:SS"`); `createdAt`/`updatedAt` DATETIME NOT NULL; `playCount` INTEGER NOT NULL DEFAULT 0; `cantante` VARCHAR(255) NULL; `compositor` VARCHAR(255) NULL.
  - Virtuales (no persistidos, `S:211-228`): `timestamp` = epoch ms de `createdAt`; `isAppleMusic` = `ytid` es numérico.
- **Artists**: `id`, `name` VARCHAR(255) sin UNIQUE (la unicidad se valida en el endpoint), timestamps.
- **Tags**: `id`, `name` VARCHAR(50) NOT NULL UNIQUE, timestamps.
- **SongTags**: `id`, `songId` → Songs, `tagId` → Tags (ambos CASCADE), timestamps. UNIQUE INDEX `song_tag_index (songId, tagId)`.
- **ArtistSong** (singular): `id`, `songId` → Songs, `artistId` → Artists (CASCADE), timestamps. UNIQUE INDEX `artist_song_index (artistId, songId)`.
- **Playlists**: `id`, `name` VARCHAR(255) NOT NULL UNIQUE, timestamps.
- **PlaylistSongs**: `id`, `playlistId` → Playlists CASCADE, `songId` → Songs CASCADE, `order` INTEGER NOT NULL, timestamps. INDEX `playlist_song_order_index (playlistId, order)`.
- **ComposerSong** (legacy, sigue existiendo en la DB real): PK compuesta `(composerId → Artists, songId → Songs)`, timestamps. No tiene modelo; difiere de su migración.
- **SequelizeMeta**: `name` PK.

Relaciones: Song N:M Tag; Song N:M Artist; Playlist 1:N PlaylistSong N:1 Song (`S:280-288`).

### Esquema creado fuera de las migraciones
- `runMigrations()` (`S:2603-2738`) corre en cada arranque: añade `playCount`, `cantante`, `compositor` si faltan. Al añadir `compositor` vuelca `ComposerSong` con `GROUP_CONCAT(a.name, ', ')` e intenta `dropTable`. Crea `Playlists` y `PlaylistSongs` con su índice si faltan.
- Después `sequelize.sync()` (`S:2744`) crea lo que falte.
- No existe migración de archivo para `compositor`. La migración de playlists en archivo tiene `order` sin comillas (SQL inválido); la buena es la de runtime.
- Tag mágico **id 9998 `agregado-reciente`**, creado bajo demanda (`S:1239-1243`). Los tags reales empiezan en 9999. Se excluye de ID3/género y de los scripts.
- Monkeypatch de `DATE._applyTimezone`: fechas nulas o inválidas se leen como "ahora" (`S:15-25`). Indica filas con fechas corruptas.
- Datos actuales: 935 canciones, 342 artistas, 24 tags, 2 playlists.

`db/models/*.js` y `db/config/config.json` son restos de sequelize-cli. `models/index.js` apunta a `cwd/src/main/backend/db/vmusic.sqlite`, no tiene Playlist, y solo lo usan los scripts CLI.

---

## 2. Endpoints e IPC

**Transporte**: el renderer usa axios/fetch contra `http://localhost:3000`, y un adaptador (`src/renderer/src/lib/ipc-http.js`) lo convierte en `electron2.backendRequest({method, path, query, body})`. `dispatchRequest` (`SV:381-460`) hace matching manual de rutas con `:param`, construye `req {method, path, params, query, body}` y `res {status, send, json}`. Timeout 5 min → 504. Devuelve `{status, data}`.

**Red**: nada escucha en el puerto 3000, no hay acceso LAN ni auth. Solo si se ejecuta `server.base.cjs` suelto escucharía en todas las interfaces con CORS abierto. No hay ninguna función remota en la app.

### Rutas (todas en `S`)
| Método y ruta | Entrada | Qué hace | Línea |
|---|---|---|---|
| GET `/search` | `search_query` | YouTube Data API `search.list` (snippet, video, 2d, región CO, 6 resultados) | 1013 |
| GET `/details` | `id` | `videos.list` con `contentDetails,player` | 1031 |
| GET `/tags` | — | Lista por nombre | 1141 |
| POST `/tags/save` | `{name}` | Crea; 400 si vacía o duplicada exacta | 1148 |
| POST `/tags/:id` | `{name}` | Renombra | 1171 |
| GET `/songs` | — | Todas con Artists, por nombre | 1187 |
| POST `/songs/by-id` | `{ids[]}` | Con Artists y Tags, en el orden de `ids` | 1195 |
| GET `/songs/:id` | — | Una con Artists y Tags | 1219 |
| POST `/songs/update-tags` | `{recentlyAddedTime}` (horas) | Asegura tag 9998, lo quita de todas y lo pone a las creadas en las últimas N horas. No espera las escrituras | 1238 |
| POST `/songs/update/:id` | `{name, cantante, compositor, tags[], artists[]}` | Actualiza (recorta a 255), borra y recrea SongTag/ArtistSong, reescribe ID3 | 1277 |
| POST `/songs/update-markers/:id` | `{start, end}` | Marcadores de inicio y fin | 1341 |
| POST `/songs/get-one-by-tag` | `{history[], tag}` | Una al azar con ese tag fuera de `history` | 1357 |
| POST `/songs/filter-by-artist` | `{artists[]}` | `{songs (include all), tags únicos}` | 1377 |
| POST `/songs/filter` | `{artists[], tags[]}` | Canciones con artista ∈ lista Y tag ∈ lista | 1416 |
| POST `/songs/count` | `{tags[]}` | Número de canciones con esos tags | 1463 |
| POST `/songs/save-speed` | `{id, speed}` | Guarda `speed` | 1479 |
| POST `/songs/increment-playcount/:id` | — | `playCount++` | 1494 |
| GET `/songs/speed-version/:id` | `?use=1` opcional | `{exists, rate}`; con `use=1` actualiza `lastUsedAt` y `useCount` | 1513 |
| GET `/songs/fade-profile/:id` | — | `{hasFade, fadeStartSec, confidence}` (sección 5) | 1539 |
| POST `/songs/touch-speed-version/:id` | — | Marca uso del archivo `_speed` | 1559 |
| POST `/songs/preprocess-speed` | `{id, rate}` | Genera `_speed.mp3` (sección 3). Respuestas: `skipped` si rate≈1, `reused` si ya existe con el mismo rate | 1582 |
| POST `/audio/recognize` | `{audioBase64, mimeType}` | Reconocimiento por similitud (sección 5): `{found, threshold, match, topMatches[5]}` | 1713 |
| POST `/songs/delete` | `{id}` | Borra el mp3 y la fila. No borra `_speed.*`, ni portada, ni cachés | 1802 |
| GET `/apple-music/check` | — | `status`: `missing` / `invalid` / `unknown` / `ready` según `cookies.txt` | 1827 |
| GET `/lyrics` | `artist, title` | Caché o LRCLIB; `{source, synced, lines:[{time,text}]}`. Cachea también los 404 | 1888 |
| POST `/download` | `{url}` | Descarga YouTube o Apple Music; devuelve el id. Rechaza Spotify y duplicados por `ytid` | 1941 |
| POST `/songs/save` | `{ytid, song, artists[ids], songTags[nombres], cantante, compositor}` | Convierte la descarga y crea la canción; crea los tags que no existan | 2125 |
| POST `/songs/import` | `{filePath, name, artists[], tags[ids], cantante, compositor}` | Importa MP3 local; `ytid = Date.now() + random base36` | 2282 |
| GET `/artists` | — | Con Songs, por nombre | 2385 |
| POST `/artists` | `{name}` | Crea; 400 si vacío o duplicado | 2398 |
| POST `/artists/:id` | `{name}` | Renombra | 2421 |
| POST `/artists/delete/:id` | — | Borra y devuelve la lista | 2436 |
| GET `/playlists` | — | Con `songCount` | 2454 |
| POST `/playlists` | `{name, songIds[]}` | Upsert por nombre sin distinguir mayúsculas: reemplaza todas las canciones, `order` = índice | 2475 |
| GET `/playlists/:id` | — | Con PlaylistSongs → Song → Artists | 2522 |
| PUT `/playlists/:id` | `{name}` | Renombra; 409 si ya existe | 2541 |
| DELETE `/playlists/:id` | — | Borra (cascade) | 2568 |
| POST `/playlists/:id/add-songs` | `{songIds[]}` | Añade al final | 2580 |

`/static/*` no es una ruta: `session.webRequest.onBeforeRequest` redirige `http://localhost:3000/static/<path>` a `file://<music>/<path>` (`M:1836-1847`).

### IPC y preload (`window.electron2`, `src/preload/index.js`)
| API preload | Canal | Comportamiento | Ref |
|---|---|---|---|
| `getClipboardText()` | `get-clipboard-text` | Lee texto del portapapeles | `M:1863` |
| `emptyClipboard()` | `empty-clipboard` | Lo vacía | `M:1869` |
| `getWindowDisplayMode()` | `get-window-display-mode` | `{isFullScreen, isMaximized}` | `M:1873` |
| `backendRequest(p)` | `backend:request` | Despacha a las rutas | `M:1885` |
| `getMediaUrl({folder, ytid})` | `backend:get-media-url` | `file://<music>/<folder>/<ytid>.mp3`. Para la variante speed el renderer pasa `ytid + '_speed'` | `SV:462-468` |
| `cacheCoverImage({url, cacheKey, forceRefresh})` | `covers:cache-image` | Descarga (UA `Salsamania/1.0`), guarda y devuelve `file://…?v=<mtimeMs>`. Si la URL no es http(s) la devuelve tal cual | `M:149-196` |
| `resolveSpotifyCover({searchUrl})` | `covers:resolve-spotify-cover` | URL de imagen o `{ok:false, error, …}` (sección 4) | `M:1081-1215` |
| `importCoverFile({cacheKey})` | `covers:import-file` | Diálogo "Seleccionar portada" (jpg, jpeg, png, webp, gif, avif), copia a covers | `M:1217` |
| `importMp3File()` | `mp3:import-file` | Diálogo "Seleccionar archivo MP3", devuelve la ruta | `M:1247` |
| `getCustomUpdaterState()`, `checkCustomUpdater()`, `checkAndPrepareCustomUpdater()`, `installCustomUpdaterNow()` | `custom-updater:get-state` / `:check` / `:check-and-prepare` / `:install-now` | Sección 6 | `M:1920-1927` |
| sin API en preload | `db:backup` | Backup manual; inaccesible desde el renderer | `M:1928` |
| sin API en preload | `ping` | Log "pong" | `M:1862` |

Eventos main → renderer:
- `custom-updater:state`: estado completo del updater.
- `window-display-mode-changed`: `{isFullScreen, isMaximized}` en enter/leave fullscreen, maximize, unmaximize, resized, did-finish-load y 800 ms tras mostrar.
- `system-power-event`: `{type}` con `lock-screen`, `suspend`, `resume`, `unlock-screen` (`M:1940-1951`).

---

## 3. Binarios externos

Incluidos en `resources/bin` y `build/bin`: `ffmpeg`, `yt-dlp`, `deno`, `gamdl`, `aacgain`. Resolución de rutas en `S:41-68` y `SV:45-72`, con chmod 755 y variables `VMUSIC_<NAME>_BIN`.

| Binario | Argumentos | Para qué | Ref |
|---|---|---|---|
| yt-dlp | `--no-playlist --js-runtimes deno:<DENO_BIN> --js-runtimes node -f bestaudio/best -o <music>/%(id)s.%(ext)s --rm-cache-dir -i --ffmpeg-location <dir ffmpeg> https://www.youtube.com/watch?v=<id>` | Descarga de audio. Antes limpia `list`, `start_radio`, `si` de la URL y añade el dir de deno al `PATH` | `S:1984-2051` |
| deno | No se invoca directo; es el runtime JS de yt-dlp | — | `S:1992` |
| gamdl | `--no-synced-lyrics --overwrite --temp-path <tmp>/salsamania-gamdl --multi-disc-file-template {title_id} --single-disc-file-template {title_id} --no-album-folder-template '' -o <music> [--cookies-path <cookies.txt>] <url>` | Apple Music. El id sale del parámetro `?i=` de la URL | `S:2053-2121` |
| ffmpeg | `-i <descarga> -b:a 192k -af areverse,atrim=start=0.2,silenceremove=start_periods=1:start_silence=0.1:start_threshold=0.02,areverse,atrim=start=0.2,silenceremove=start_periods=1:start_silence=0.1:start_threshold=0.02 <music>/mNN/<ytid>.mp3` | Conversión a MP3 192k. Recorta 0,2 s y el silencio (umbral 0,02) en ambos extremos. Luego borra el original | `S:2149-2157` |
| aacgain | `"<bin>" -r -k "<mp3>"` | Normalización de ganancia por pista sin clipping. Solo en `/songs/save`, lanzado sin esperar | `S:2192-2201` |
| ffmpeg | `-i <src> -b:a 192k <dst>` | Import de MP3 local: sin recorte ni aacgain. Sin ffmpeg, copia el archivo | `S:2310-2332` |
| ffmpeg | `-y -i <mp3> -vn -filter:a atempo=<rate 6 decimales> -f mp3 -b:a 192k <tmp>` y rename | Versión con tempo cambiado sin alterar el tono. Rate limitado a 0,5–1,8 | `S:755-779`, `S:1641-1653` |
| ffmpeg | `-hide_banner -loglevel error -i <f> -t <90|20> -ac 1 -ar 8000 -f s16le pipe:1` | PCM para reconocimiento | `S:467-508` |
| ffmpeg | `-hide_banner -loglevel error -ss <tailStart> -i <f> -t <≤10> -ac 1 -ar 11025 -f s16le pipe:1` | PCM de la cola para fade profile | `S:510-552` |
| `ffmpeg` (del PATH, no el incluido) | `-y -i <mp3> -map 0:a:0 -map_metadata -1 -map_chapters -1 -c copy -id3v2_version 3 -write_id3v1 1 -metadata k=v… <tmp>` y rename | Escritura de ID3 | `scripts/mp3Tagger.js:88-109` |
| ditto, open, pgrep, bash | `ditto -x -k <zip> <dir>`; scripts de instalación y reubicación | Updater | `M:1413-1419`, `M:1637`, `M:1678-1690` |
| curl (solo CLI) | `-sS --http1.1 --connect-timeout 60 --max-time 600 -X POST -F … <host>/uploadfile` | Subida a pCloud | `scripts/pcloud-upload.js:316-333` |
| yt-dlp (solo CLI) | `--js-runtimes … --skip-download --print %(title)s --print %(duration)s <url>` | `scripts/restore-missing-songs.cjs:18-19` | — |

**ID3** (`mp3Tagger.js:13-54`):
- `title` = nombre.
- `artist` y `album_artist` = artistas unidos por `", "` más `" con <cantante>"` si hay cantante.
- `composer` = compositor.
- `genre` = primer tag por `SongTag.createdAt`, excluyendo `agregado-reciente`.
- `track` = id de la canción; `date` = año UTC de `createdAt`.
- `comment` = `vmusic_song_id=…; ytid=…; folder=…; cantante=…; tags=a|b|c`.

No hay waveform ni BPM en backend: la duración se lee con `music-metadata` (`S:290-294`) y el waveform se hace en el renderer con wavesurfer.

---

## 4. Servicios externos

| Servicio | Uso | Endpoint y auth | Ref |
|---|---|---|---|
| YouTube Data API v3 | Búsqueda y detalles | `googleapis`, con una API key escrita en el código (`S:35`). Conviene rotarla y sacarla del fuente | `S:1013-1043` |
| YouTube / YouTube Music | Descarga con yt-dlp | Sin auth | `S:1984` |
| Apple Music | Descarga con gamdl; validación con GET `https://music.apple.com/co/browse` enviando las cookies y comprobando que no aparezca `sign-in` | `cookies.txt` del usuario | `S:112-139` |
| LRCLIB | Letras: `https://lrclib.net/api/get?artist_name=&track_name=`. Usa `syncedLyrics` o `plainLyrics` | Sin auth; UA `Salsamania/1.0 (…)`. Las letras planas no pasan el regex LRC y quedan con `lines: []` | `S:1869-1939` |
| Spotify (scraping) | Solo portadas | Ver abajo | `M:476-626`, `M:1081-1215` |
| GitHub Releases | Updates en macOS: `https://api.github.com/repos/rvizcaino80/vmusic/releases/latest` | Sin auth; UA `Salsamania-Updater` | `M:1568` |
| update.electronjs.org | Auto-update solo en Windows (`update-electron-app`, cada 30 min) | — | `M:1290-1314` |
| pCloud (solo CLI) | `getapiserver`, `createfolderifnotexists`, `listfolder`, `stat`, `uploadfile`; destino `<base>/<género>/<ytid>.mp3`; caché `.pcloud_upload_cache.json` | `PCLOUD_ACCESS_TOKEN` o `PCLOUD_AUTH_TOKEN` | `scripts/pcloud-upload.js` |

**Flujo de portada Spotify** (`resolveSpotifyCoverFromSearchUrl`):
1. Extrae el término de `https://open.spotify.com/search/<term>`.
2. Abre un `BrowserWindow` oculto con esa URL y, vía Chrome DevTools Protocol, captura la respuesta de `open.spotify.com/api/token` (token anónimo del web player). Esperas: 12 s de carga, 10 s de token.
3. Llama a `https://api-partner.spotify.com/pathfinder/v1/query` con `operationName=searchDesktop`, variables `{searchTerm, offset:0, limit:10, numberOfTopResults:5}` y un `sha256Hash` de persisted query fijo (`M:456`), con `Authorization: Bearer`.
4. Recorre el JSON hasta profundidad 5 buscando el primer `spotify:track:<id>`.
5. Si falla, hace fetch del HTML de búsqueda y aplica regex de `/track/`.
6. Descarga el HTML del track y extrae `og:image` o `twitter:image`; si no aparece, abre otra ventana oculta y lee el DOM.

En Swift equivale a un `WKWebView` oculto interceptando la petición del token. Es frágil: el hash puede caducar.

**cheerio**: está en dependencias pero no se usa en main ni backend. `VMUSIC_GH_REPO` solo afecta al updater de Windows.

**.env**: solo define `VMUSIC_MUSIC_DIR`. Otras variables que lee el código: `VMUSIC_DB_PATH`, `VMUSIC_{FFMPEG,YT_DLP,DENO,AACGAIN,GAMDL}_BIN`, `VMUSIC_SPEED_CACHE_TTL_DAYS`, `VMUSIC_SPEED_CACHE_MAX_GB`, `VMUSIC_SPEED_CACHE_MAX_PERCENT`, `VMUSIC_GH_REPO`, `PCLOUD_ACCESS_TOKEN`, `PCLOUD_AUTH_TOKEN`, `PCLOUD_BASE_PATH`, `NODE_ENV`, `ELECTRON_RENDERER_URL`.

---

## 5. Algoritmos de audio en JS

### Fade profile (`S:611-741`, versión `v11`)
1. Cola: `tailDuration = min(10, max(1, duration))`, `tailStart = duration − tailDuration`. PCM mono 11025 Hz s16le.
2. RMS en ventanas de 0,2 s sin solape (`windowSize = max(256, floor(sr × 0,2))`). Menos de 16 ventanas → sin fade.
3. Suavizado: media móvil de 3 puntos.
4. `baseline = max(suavizado)`, `threshold = 0,5 × baseline`.
5. Cruce: primer índice `i` con valor ≤ threshold tal que los siguientes `max(4, floor(1/0,2)) = 5` frames se mantienen ≤ `threshold × 1,05`.
6. Se descarta si:
   - el último valor es > `threshold × 0,9`;
   - `preLevel − endValue < 0,15 × baseline`, con `preLevel` = media de los 6 frames (1,2 s) anteriores al cruce;
   - hay más de 1 frame tras el cruce con valor > `threshold × 1,02`;
   - la duración del fade (`duration − fadeStartSec`) es ≤ 1,05 s.
7. Resultado: `fadeStartSec = tailStart + i × 0,2` (3 decimales); `confidence = clamp((baseline − valor[i]) / baseline)`.
8. Caché por id de canción con huella `v11:<folder>/<ytid>.mp3:<size>:<mtimeMs>:<duration>`.

### Reconocimiento de audio (`S:319-465`, `S:972-996`, `S:1713-1800`)
No es un fingerprint real, sino similitud de coseno entre vectores de timbre.
1. PCM mono 8 kHz: 90 s por canción de la biblioteca, 20 s de la muestra. Menos de 4096 bytes → null.
2. Frames de 1024 con hop 512 y ventana Hann.
3. Por frame, potencia Goertzel en 22 frecuencias: `[82,110,146,196,261,329,440,523,659,783,987,1174,100,150,230,350,530,800,1200,1800,2600,3400]` Hz. Se normaliza para que el frame sume 1.
4. Se acumulan media y desviación estándar por banda, y el flux medio (suma de deltas positivos entre frames consecutivos).
5. Vector de 45 dimensiones `[22 medias, 22 std, flux]`, normalizado L2.
6. Score = producto punto contra cada canción. Top 5. `found` si el mejor ≥ 0,72.
7. Caché por id con huella `<folder>/<ytid>.mp3:<size>:<mtimeMs>`. La primera ejecución analiza toda la biblioteca en serie.

### Caché de versiones speed (`S:835-970`)
Limpieza al arrancar y cada 24 h:
1. TTL: borra las no usadas en 30 días (`lastUsedAt`, o `updatedAt`, o mtime).
2. Límite: `min(20 GB, 25 % del tamaño de los mp3 originales)`. Si se excede, borra por LRU.

Solo hay un `_speed.mp3` por canción; un rate nuevo lo sobreescribe.

### Otros
- Parser LRC: regex `[mm:ss.xx|xxx]texto`; descarta líneas vacías (`S:1869-1886`).
- `convertTime`: `MM:SS` con minutos UTC, así que da la vuelta a partir de 60 min (`S:311-317`).
- `YouTubeGetID`: split por `vi/`, `v=`, `/v/`, `youtu.be/`, `/embed/` (`S:1045-1055`).
- No hay BPM, ni detección de silencio en JS (la hace ffmpeg), ni medición de loudness (la hace aacgain).

---

## 6. Ventanas, sistema, updates, export

- **Ventana**: una sola (`M:1730-1807`). 1920×1080, se maximiza al mostrarse, título fijo `Salsamanía v<versión>`, `autoHideMenuBar`. Los `window.open` van al navegador externo. Las únicas otras ventanas son las ocultas del scraping de Spotify. No hay ventana de público en main.
- **Web**: `webSecurity: false`, `webviewTag: true`, y se elimina `X-Frame-Options` de todas las respuestas (`M:1849-1857`) para poder incrustar sitios externos (YouTube).
- **No existen en main**: menús propios, Tray (los iconos están en `resources/` pero no hay código), atajos globales, protocol handlers, media keys, drag & drop, single-instance lock. Los atajos están en el renderer.
- **Atajos de ventana**: `optimizer.watchWindowShortcuts` → F12 abre DevTools en dev; Cmd/Ctrl+R se ignora en producción.
- **Energía**: `powerSaveBlocker` con `prevent-app-suspension` y `prevent-display-sleep` durante toda la vida de la app (`M:144-147`). Equivale a `IOPMAssertion`.
- **Ciclo de vida**: sale al cerrar la última ventana, también en macOS.
- **Reubicación en macOS** (`M:1400-1431`): si no corre desde `/Applications` o `~/Applications`, se copia con ditto a `~/Applications/Salsamania.app`, abre la copia y sale.
- **Updater macOS** (`M:1557-1728`):
  - Comprobación silenciosa al arrancar y cada 10 min.
  - Compara semver de `tag_name` con la versión actual.
  - Elige el asset `.zip` que contenga `mac` y `arm64`, lo descarga a tmp y lo extrae con ditto.
  - Estados: `idle`, `checking`, `up-to-date`, `available`, `downloading`, `downloaded`, `installing`, `error`.
  - En `before-quit` (o con "instalar ahora") lanza un script bash separado: espera hasta 60 s a que muera `Salsamania`, borra el destino, copia la app nueva y la abre.
  - Sin verificación de firma; `notarize: false`.
- **Diálogos**: solo los de portada y MP3 (sección 2).
- **Build** (`electron-builder.yml`): appId `com.rvizcaino80.salsamania`; dmg y zip arm64; hardened runtime con entitlements JIT, unsigned-exec-memory, dyld-env y disable-library-validation; descripciones de uso de cámara, micrófono, Documents y Downloads; `asarUnpack: resources/**`; `changelog.json` como recurso extra; `afterSign` limpia el flag de icono personalizado.
- **Release** (`scripts/release.js`): sube versión, genera `src/renderer/src/assets/changelog.json` desde commits `[user-facing]`, commit `vX.Y.Z` y tag, build, `electron-builder --mac --arm64 --publish always`, y verifica con `gh` los assets `salsamania-<v>.dmg`, `Salsamania-<v>-arm64-mac.zip` y `latest-mac.yml` con 2 reintentos.
- **Export**:
  - M3U está en el renderer (`src/renderer/src/composables/useM3U.js`), fuera de este alcance.
  - "On the go" (`scripts/onthego.js --genre <tag>`): solo CLI; copia los mp3 con ese tag a `src/main/backend/onthego/`, sin sobreescribir.
  - pCloud y `tag-mp3.js --all | --song-id N`: solo CLI.
  - Estos scripts usan la DB de desarrollo y el symlink `_music`; no están conectados a la app.
- **`restore-missing-songs.cjs`**: lee `/tmp/missing_ytids.txt`, busca el mp3 en disco, obtiene título y duración con yt-dlp, limpia el título con regex y crea la canción con artista y tag `revisar`.

---

## 7. Rarezas a preservar o decidir, y código muerto

### Comportamientos a tener en cuenta
1. **ID3 depende del PATH**: `mp3Tagger` llama a `ffmpeg` sin ruta. En la app empaquetada solo funcionaría después de una descarga de YouTube, que añade al PATH el directorio de binarios. Los fallos se ignoran con un warning; no lo ejecuté para confirmarlo.
2. **Carrera en `/songs/save`**: aacgain modifica el mp3 en segundo plano mientras se lee la duración y el etiquetador reescribe y renombra el archivo. La ganancia puede perderse o no según el orden (`S:2192-2256`).
3. **Cachés de fade y audio features**: se escriben en `__dirname`, que en la app empaquetada está dentro del asar. Probablemente la escritura falla y solo viven en memoria por sesión; no lo comprobé en un build.
4. **`/songs/delete`** deja huérfanos `_speed.mp3`, `_speed.json`, la portada y las entradas de caché.
5. **Carpetas `mNN` aleatorias** y `ytid` como nombre de archivo y clave de portada; hay que respetarlo para reutilizar la biblioteca. En `~/Music/SalsamaniaLibrary` hay además carpetas con nombre de artista, restos de gamdl.
6. **`isAppleMusic`** se deduce de que `ytid` sea numérico. Los ids de import empiezan por dígitos pero llevan sufijo base36, así que no cuentan.
7. **Duplicados**: canciones por `ytid` exacto; artistas y tags por nombre exacto con trim; playlists sin distinguir mayúsculas. `POST /playlists` con un nombre existente sobreescribe su contenido.
8. **`/songs/update-tags`** responde antes de terminar las escrituras.
9. **`add-songs`**: `max('order') || -1` trata el 0 como vacío, así que la segunda canción añadida repite `order` 0.
10. **`order` en GET de playlists** va dentro del include y Sequelize lo ignora; el orden real lo impone el renderer.
11. **`speed`** es INTEGER en DB; conviene revisar en el renderer qué unidad guarda.
12. **App name**: en dev es `Salsamania-DEV`, con otro userData. `setAppUserModelId('com.electron')`.

### Código muerto o sin uso
- `fetchSpotifySearchFromBrowser` (`M:628-1030`) y sus auxiliares `seedSpotifySearchInput`, `activateSpotifySearchView`, `dismissSpotifyCookieBanner`, `waitForSpotifyValue`: nunca se llaman. Además asigna `trackHref` antes de declararlo (`M:954` vs `M:979`).
- `fetchSpotifySearchDesktop`, `getSpotifyAccessToken`, `getSpotifyCookieHeader` (`M:328-439`): sin uso.
- `dispatchViaLocalHttp` (`SV:342-379`): fallback inalcanzable.
- Middleware helmet/CSP, cors y `express.static` en `S`: anulados por los mocks.
- Evento `window-fullscreen-changed`: el preload lo expone y main nunca lo emite.
- `electron2.checkForUpdates`: el renderer lo consulta y no existe en el preload.
- `importMp3File` falta en la rama sin context isolation del preload.
- IPC `db:backup` y `ping`: sin API en el preload.
- `configureAutoUpdates` (Windows), icono de Linux, targets nsis/linux: irrelevantes para macOS.
- `db/models/{artist,song,songtag,tag,artistsong}.js`, `config.json`, la carpeta de migraciones como mecanismo, y la tabla `ComposerSong`.
- `simplifySong.folder`, `getMediaPath` exportado, `stdout` importado, `binApiHost` en pCloud, `process.env.GAMDL` (se asigna en `SV` y `S` lo borra).
- Dependencias sin uso en main/backend: `cheerio`, `entities`, `duration-fns`, `@sindresorhus/slugify` (no revisé si el renderer usa alguna). `dotenv` se requiere pero no está en `package.json`.
- Iconos de tray en `resources/`: sin código que los use.
