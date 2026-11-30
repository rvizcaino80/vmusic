# Inventario del shell principal (Electron + Vue) para reescritura nativa

Rutas base: `R = /Users/rvizcaino/Work/Personal/v-music-frontend/src/renderer/src`. `A:n` = `R/App.vue` línea n.

**Aviso previo importante:** el commit `a7767dc` extrajo lógica de App.vue a stores/composables y dejó varias regresiones (atajos de flechas, filtro de fuente, búsqueda sin acentos, M3U, eventos de energía). Donde aplica indico "actual" vs "intención original" (verificada con `git show a7767dc^:src/renderer/src/App.vue`). Hay que decidir con el usuario cuál replicar; yo replicaría la intención original.

---

## 1. Layout general

Ventana única, sin router real: `R/router/index.js` define rutas en memoria (`/library`, `/download`, `/add-mp3`, `/history`, `/playlists`, `/artists`, `/tags`, `/settings`, `/edit/:id`, `/wave/:id`, `/changelog`) pero App.vue no tiene `<router-view>`; la navegación real es `uiStore.currentSelectedOption` (`R/stores/ui.js:7-19`: library=1, download=2, add_mp3=3, history=4, playlists=5, artists=6, tags=7, changelog=8, settings=9, edit=10, wave=11). El router solo es código muerto (título `Salsamania - X` nunca se aplica).

Tres columnas (`A:881-1431`), alto 100vh, sin scroll:

| Región | Contenido |
|---|---|
| Izquierda (flex 5, padding 24, gap 16) | Deck A arriba (`Player position="top"`), escenario central, Deck B abajo (`position="bottom"`). Cada deck al 40 % de opacidad si no está en estado Reproduciendo (transición 300 ms) (`A:883-987`). |
| Centro del lado izquierdo | Logo SVG "Salsamanía por Rogers Vizcaino" (máx 720×320), con animación "jello" de 0.9 s cada 10 s (`A:2212-2220`). Los gradientes del logo se recolorean con el tema (`A:5433-5439`). Alternativas: panel de letras (3 líneas: anterior/actual/siguiente) y visualizador RMS de 8 barras; **ambos inactivos** (ver §9). |
| Derecha (flex 5, padding 16) | Barra de transporte + cola de reproducción + pie de cola (`A:990-1301`). |
| Barra lateral (extremo derecho, ~40 px, fondo negro 10 %) | Iconos sin texto. Arriba: Biblioteca, Descargar (con badge rojo con n.º de descargas activas), Agregar MP3, Historial, Playlists. Abajo: Artistas, Tags, [Actualización: solo visible si estado `error`, con punto rojo], Changelog, Ajustes (`A:1303-1430`). Icono activo: fondo claro e icono negro; inactivos blancos al 60 %. Biblioteca también se marca activa cuando está abierto el editor de onda. |

**Panel secundario (overlay)** (`A:53-756`): al elegir una opción aparece un backdrop a pantalla completa (z-50) y un panel fijo a `right: 40px`, alto completo, fondo claro, padding 24. Ancho 11/12 de la ventana para Biblioteca, Historial y Onda; 2/5 para el resto. No es redimensionable ni tiene animación. Se cierra haciendo clic en el backdrop (fuera del panel) (`hideMenu`, `A:2932`), lo que además detiene el preview y limpia búsqueda/selección/canciones. Esc **no** cierra paneles. Clic en otro icono del sidebar cambia de panel.
- Contenido por opción: Edit (Info de canción), Download, Settings, Changelog, Artists, Tags, AddMp3, Wave, Biblioteca (inline), Historial (inline). `Playlists` se renderiza fuera del panel pero dentro del backdrop (`A:752-755`), con el panel de 2/5 vacío detrás.
- `setOption()` (`A:2857`): siempre detiene preview y hace `reset()`; para Biblioteca recarga todo (ver §2); Download recarga tags/artistas; Historial recarga desde localStorage; Tags recarga tags.
- **Arranque**: se abre Biblioteca automáticamente salvo que el updater esté en `checking/downloading/available` (`A:2262-2279`).

**Estados de deck** (`A:1600-1609`): Sin Carga 10, Cargando 20, Listo 30, Reproduciendo 40, Pausado 50, Cambiando 60 (crossfade), Detenido 70, Nivelando 90.

**Barra de transporte** (`A:991-1128`):
- Play/Pausa grande: muestra Pausa si algún deck está Reproduciendo/Cambiando/Nivelando (deshabilitado durante Cambiando); si no, Play (habilitado si hay un deck Listo/Pausado).
- Siguiente (skip): habilitado si un deck suena y el otro está listo, y no hay preprocesado de velocidad pendiente (`A:2041`).
- Checkbox "Autopausa": visible solo si algún deck está Reproduciendo.
- Si la cola tiene elementos: Mover al inicio (con Alt el icono se voltea y mueve al final), Subir, Bajar, Quitar (operan sobre `selectedRows[0]`), y botones "⬇ A" / "⬇ B" para cargar la fila seleccionada en un deck (deshabilitados si ese deck está Reproduciendo o Cambiando).

---

## 2. Tabla de biblioteca (`A:125-613`)

**Carga** (`A:2862-2918`, `filterSongs` `A:3007`): al abrir: `POST /songs/update-tags {recentlyAddedTime}` (recalcula el tag "reciente"), `GET /tags`, `GET /artists`, `POST /songs/filter {artists: todos, tags: todos}` (se pide **todo**; el filtrado es en cliente). Cada canción se enriquece con `artistsJoined` ("A, B con Cantante"), `composersJoined`, `nameNorm`/`artistsNorm` (minúsculas sin acentos), `coverUrl`, `hasCover`, `playCount`.

**Zona de filtros** (alto 200 px, dos listas lado a lado): Artistas y Tags, cada una con:
- Botones "Todos" / "Ninguno", contador `seleccionados/total`.
- Solo con "Funciones Avanzadas": switch Unión/Intersección y campo "Filtrar artistas"/"Filtrar tags" (filtra la lista, sin acentos).
- Lista virtualizada de checkboxes (fila 26 px), orden alfabético (`R/components/Multiselect.vue`). Con Alt pulsado aparece "SOLO" al pasar el ratón y el clic deja seleccionado solo ese ítem.
- "Todos" de Tags excluye los tags de `excludeTags`; Alt+clic los incluye (`A:4660`).
- Regla de filtrado (`applyCombinedFilters` `A:3109`): si no hay ningún artista o ningún tag seleccionado → lista vacía. Si están todos seleccionados → sin filtro. Si no, modo `any` (alguno coincide) o `all` (la canción tiene todos los seleccionados). Artistas AND Tags.
- El tag con id `9998` es el tag automático "reciente": se oculta en Edit/Download/Tags/AddMp3 (`A:75`), pero aparece en la lista de filtros.

**Barra de acciones** (`A:251-453`):
- Cola vacía: "Agregar" (acción 0, antepone) y "Aleatorio" (acción 3). Cola con elementos: "Al comienzo" (1) y "Al final" (2). Alt+clic en Agregar/Al comienzo/Al final = ignorar marcas (`entry.start = null`, suena desde el segundo 0) (`A:1824-1836`).
- "Aleatorio": si no hay selección usa **todas** las canciones filtradas; requiere ≥2 candidatas. Deshabilitados durante un crossfade.
- "Info" (exactamente 1 seleccionada) → panel Edit. "Eliminar" (rojo, exactamente 1) → borra **sin confirmación** (`POST /songs/delete`), la quita de la lista.
- Derecha: campo "Filtrar por título o artista" (300 px, con botón limpiar, debounce 160 ms) y desplegable de fuente: "Cualquier fuente / Apple Music / Youtube".

**Columnas** (`A:1851-1916`):
1. Checkbox de selección (cabecera = seleccionar todo).
2. Preview: botón audífonos (mantener pulsado = escuchar; se pinta primario mientras suena, spinner al cargar) + botón onda (abre editor de onda para esa canción).
3. "Título" (ordenable, `localeCompare`): nombre truncado (máx 70 %), icono de documento con tooltip si la canción tiene nota, badge amarillo "Reciente" si tiene tag 9998. Clic derecho aquí abre el menú contextual.
4. "Artista" (ordenable por `artistsJoined`): cada artista es un enlace (subrayado al hover, title "Ver canciones de este artista") → filtro rápido; después "con {cantante}" al 70 % de opacidad.
5. "Duración" (alineada a la derecha; muestra `duration_original`, ordena por `duration` numérico).
6. "R" (contador de reproducciones, centrado, ordenable).
7. "F" (fuente): icono Apple si `isAppleMusic`, si no icono YouTube. No ordenable.
8. Decks: botones "⬇ A" y "⬇ B" (deshabilitados si el deck está Reproduciendo/Cambiando).

**Comportamiento**:
- **No virtualizada: paginada.** Tamaño de página automático según el alto del contenedor: `max(5, floor((alto − 28 − 34) / 28))` filas de 28 px (`A:1777-1810`); se recalcula al redimensionar y al cambiar pantalla completa. Pie: "N seleccionadas / T canciones". Sin selector de tamaño.
- Selección solo por checkbox. "Seleccionar todo" selecciona **todas las filtradas de todas las páginas**; desmarcar limpia todo (`A:2110`).
- Sin edición inline, sin drag & drop.
- Filas alternas con color de raya; hover y seleccionada con tinte del color primario; cabecera blanca; eliminada = tachado.
- Orden y página se guardan en `vmusic_library_state`. Cambiar artistas/tags/modo/fuente vuelve a página 1. Si la página guardada excede el total, se va a la última.
- **Búsqueda (actual)** (`R/stores/library.js:40-80`): coincide si el texto está contenido en título o en artistas (+cantante), **o** si la distancia Levenshtein entre la consulta y la cadena completa es ≤ 2. La consulta se pasa a minúsculas pero **no se le quitan acentos**, así que escribir "corazón" no encuentra "corazon" normalizado salvo por el margen difuso. **Original**: solo `includes` con consulta sin acentos.
- **Desplegable de fuente (actual)**: no filtra la tabla (solo afectaba al export M3U, que está oculto). **Original**: filtraba la tabla por Apple/YouTube. Regresión.
- Filtro rápido por artista (`A:4588`): selecciona solo ese artista, **todos** los tags (incluidos excluidos), limpia búsqueda y fuente. Nota: no actualiza visualmente los checkboxes del Multiselect de tags si ya tenía selección (el watch de `selectedDefault` sí lo hace cuando el array nuevo no está vacío).
- Clic en artista dentro de un deck → abre Biblioteca con ese filtro (`A:4680`). Clic en título dentro de un deck → abre Info/Edit de esa canción (`A:4722`).

**Menú contextual** (clic derecho en celda de título; `A:12-36`, `A:3189-3227`): cabecera "Agregar a playlist"; una fila por playlist guardada "`nombre (songCount)`" → `POST /playlists/:id/add-songs {songIds:[id]}` + toast "Canción agregada a la playlist"; al final "+ Crear nueva playlist..." → modal "Crear nueva playlist" con nombre por defecto `Playlist YYYY-MM-DD HH:mm` → `POST /playlists {name, songs:[id]}` + toast "Playlist creada". Las playlists se recargan (`GET /playlists`) cada vez que se abre el menú.

**Historial** (`A:615-749`): tabla sin paginación con Título, Artista, Fuente, Decks (A/B); selección por checkbox; mismos botones Agregar/Aleatorio/Al comienzo/Al final (Alt = ignorar marcas); texto "N canciones recientes"; orden por más reciente. Vacío: "No hay canciones en historial."

---

## 3. Cola, aleatorio, auto-mix, playlists

**Modelo**: `playlistDetails` = array de canciones completas con `entryId` único y `played:false` (`A:1822-1836`); `playlist` = array paralelo de ids. La misma canción puede estar varias veces. **La cola no se persiste**: se pierde al cerrar.

**Regla clave: las canciones salen de la cola al cargarse en un deck** (`getFirstUnplayedSong` `A:3651` hace `shift`). La cola muestra solo lo pendiente.

**Agregar** (`addSongsToPlaylist` `A:3440`): pide detalle con `POST /songs/by-id {ids}`, respeta el orden de selección; acciones 0/1 anteponen, 2 añade al final, 3 (Aleatorio) baraja y luego **ordena por `playCount` ascendente** (menos reproducidas primero; empates en orden aleatorio) y añade al final. Al terminar llama `loadPlayers()` y limpia la selección de la biblioteca.

**Auto-carga de decks** (`loadPlayers` `A:3521`, `checkPlayers` `A:3709`): cada vez que un deck emite `loaded` o `stopped`, o se agregan canciones, todo deck en Sin Carga/Detenido recibe la primera canción de la cola. Si ambos están vacíos: A primero y B 1000 ms después.

**Auto-mix** (`songFading` `A:3694`): cuando el deck activo entra en crossfade emite `fading`; si el otro deck está Listo/Pausado y Autopausa está apagada, arranca. Al detenerse el deck saliente se recarga con la siguiente de la cola. Respaldo: si en el `stopped` hay un deck listo y Autopausa apagada, se le da play (`A:3565-3577`).
- **Autopausa**: al activarla, el deck que no suena pasa a Pausado y no arrancará al terminar la canción actual (`A:2343`). Pulsar Play la desactiva (`A:3666`).
- **Play manual** (`A:2008`, `A:3664`): prefiere el último deck activo si está listo; en el primer play de la sesión solo el deck A; si no, A y luego B.
- **Siguiente** (`A:3989`): llama `next()` del deck que suena (provoca la transición al otro).
- **Anterior** (teclas multimedia): reinicia la canción actual en su marca de inicio (`A:4274`).
- Al terminar una canción (`finished`) se registra en el historial (`A:4736`).

**Cargar en un deck ocupado**:
- Desde biblioteca/historial (`loadLibrarySongToDeck` `A:3618`): si el deck está Listo/Pausado, la canción que tenía se envía **al inicio de la cola** y se carga la nueva; si está vacío/detenido se carga directo; si está Reproduciendo/Cambiando el botón está deshabilitado. La canción **no** pasa por la cola.
- Desde la cola (`loadDeck` `A:3580`): la fila seleccionada sale de la cola; si el deck estaba Listo/Pausado, su canción ocupa **la misma posición** que tenía la fila (intercambio).

**Lista de la cola** (`A:1130-1194`): virtualizada (fila 26 px, overscan 14), scrollbar oculta, fondo transparente. Columnas: n.º (gris 40 %, derecha, 56 px), título, artistas (blanco 50 %), icono (32 px): audífonos si se está previsualizando esa fila, o triángulo amarillo "Artista se reprodujo recientemente" si comparte algún artista con **la fila inmediatamente anterior** (`R/stores/playlist.js:72-87`). Fila seleccionada: tinte del color A al 58 % + barra izquierda de 3 px; hover al 29 %.

**Pie de cola** (visible si hay elementos, `A:1196-1300`): "N canciones" / "1 canción restante" + hora estimada de fin: suma duraciones de la cola + tiempo restante de ambos decks → "Hoy a las 3:45 P.M." / "Mañana a las…" / "Pasado mañana a las…" / "Aproximadamente en N días" (`A:2437-2476`). Con más de 3 elementos: buscador "Buscar en lista" (sin acentos, por título+artistas) con contador `i/n` y flechas ←/→ circulares; selecciona y hace scroll a la coincidencia. Botones: "Revolver" (Fisher-Yates; Alt+clic con fila seleccionada baraja solo lo que está después de ella, `A:3260`), "Guardar", "Vaciar" (sin confirmación).

**Playlists guardadas**: "Guardar" abre modal "Guardar playlist" con nombre por defecto `Playlist YYYY-MM-DD HH:mm` → `POST /playlists {name, songs:[ids]}`; toast "Playlist guardada" o error en rojo en el modal (`A:3291-3308`). Cargar (desde `R/components/Playlists.vue`, evento `load-playlist`): modos "Reemplazar playlist actual" / "Agregar al final de la actual"; omite canciones inexistentes; toast `Playlist "X" cargada (N canciones)` (`A:3310`). Al cargar una playlist no se dispara `loadPlayers` directamente.

**M3U**: botones "Cargar" (cola) y "Exportar" (biblioteca) están ocultos con `v-if="false"` (`A:409`, `A:1246-1263`). El composable actual (`R/composables/useM3U.js`) está roto respecto al original: import no añade nada a la cola y usa otra forma de entry; export usa `song.artists` (minúscula). Original: `#EXTINF:dur,Artistas - Título - Géneros` + ruta `/media/{folder}/{ytid}.mp3`, descarga `biblioteca.m3u`, emparejamiento por `folder/ytid`. Función no visible para el usuario hoy.

---

## 4. Atajos de teclado y gestos

| Entrada | Efecto | Ref |
|---|---|---|
| Esc (con Biblioteca abierta) | Limpia la búsqueda. Doble Esc en <1 s: restablece todo (todos los artistas, todos los tags no excluidos, fuente "cualquiera", página 1). Funciona aunque el foco esté en un input | `A:4600-4650` |
| ← / → | Buscar −5 s / +5 s en el deck activo (no en inputs, sin Ctrl/Alt, sin autorepetición) | `A:4445-4502` |
| ↑ / ↓ | Velocidad +1 / −1 | idem |
| ⌘Z / ⌘⇧Z | Velocidad −1 / +1 | `A:4464` |
| ⌘+⌥+⇧+Z (modificadores **izquierdos**) | Restablecer velocidad a 0 | `A:4453` |
| Teclas multimedia (Play/Pause, Play, Pause, Stop, Next, Previous) + Media Session (centro de control macOS) | play/pausa/siguiente/reiniciar canción. Metadatos: título, artistas, álbum "Salsamanía" | `A:4289-4380` |
| ⌘/Ctrl+⇧+U (solo dev) | Panel de previsualización de estados del updater | `A:2056` |
| Alt mantenido | Icono "mover al inicio" se voltea → mueve al final; "SOLO" en listas de filtros | `A:1062`, `A:2794` |
| Alt+clic | Agregar/Al comienzo/Al final: ignorar marcas. "Todos" (tags): incluye excluidos. "Revolver": solo tras la fila seleccionada | §2, §3 |
| Mantener botón audífonos (tabla) | Preview mientras se mantiene; la posición X del clic dentro del botón define el punto de inicio (proporción de la duración); si no, desde la marca `start`. Soltar o salir del botón lo detiene | `A:513-517`, `A:2663-2741` |
| Mantener pulsada una fila de la cola 500 ms | Preview en audífonos mientras se mantiene | `A:3750-3775` |
| Clic en fila de la cola | Selecciona; ⌘+clic añade a la selección (no deselecciona). Las acciones solo usan la primera seleccionada | `A:3739` |
| Clic derecho en título (tabla) | Menú contextual de playlists | §2 |
| Mantener botón preview dentro de un deck | Preview de la canción cargada, solo si ese deck no está sonando | `A:4730` |

**Estado real de flechas/⌘Z**: hoy **no hacen nada**. `R/composables/useKeyboardShortcuts.js:24-45` llama `player.seekTo/setPlaybackSpeed/getCurrentTime`, que el Player no expone (expone `seekBy` y `setSpeed`), y usa `playerStore.activePlayer` que compara estados con `'playing'` (son numéricos). La tabla describe la intención original (objetivo = deck que suena, o último activo con canción; `seekBy(±5)`, `setSpeed(±1)`, reset = `setSpeed(-speed_added)`).

---

## 5. Ajustes

Persistidos en `localStorage['vmusic_settings']` (JSON). El formulario vive en `R/components/Settings.vue`; el store en `R/stores/settings.js`.

| Clave | Etiqueta UI | Rango | Default | Efecto |
|---|---|---|---|---|
| `crossfaderTime` | Tiempo de Crossfader | 0–10 | ver nota | Duración del crossfade entre decks |
| `recentlyAddedTime` | Agregados Recientes (Horas) | 1–500 | ver nota | Ventana para el tag "Reciente" (enviado a `/songs/update-tags`) |
| `historyLimit` | Historial reciente | 1–200 | ver nota | Máximo de canciones en el historial |
| `baseSpeed` | Velocidad base | −20…20 | 0 | Velocidad base aplicada a ambos decks (`refreshBaseSpeed`) |
| `deckSinkId` | Dispositivo Principal | lista | resuelto | Salida de los decks |
| `previewSinkId` | Dispositivo Secundario ("Predeterminada / Audífonos") | lista | resuelto | Salida del preview |
| `excludeTags` | Excluir etiquetas | multiselección | [] | Tags excluidos de la selección por defecto, de "Todos" y del doble Esc |
| `colorSchema` | Esquema de color | 11 valores | `sunset` | Tema |
| `showAdvancedFunctions` | Funciones Avanzadas | bool | false | Muestra switch Unión/Intersección y buscadores de artistas/tags (al apagar, limpia esos buscadores, `A:1763`) |
| `autoUpdateCovers` | Actualizar portadas automáticamente | bool | ver nota | Al guardar, intenta resolver portadas faltantes en ambos decks |
| (sección) Actualizaciones | botón buscar actualización | — | — | Lanza comprobación |

Además: `localStorage['vmusic_device_aliases']` (alias de dispositivos de audio, campo "Alias opcional").

**Nota sobre defaults (inconsistencia)**: hay tres juegos distintos. Store (`R/stores/settings.js:14-25`): crossfader 8, recientes 7, historial 100, autoUpdateCovers true. App.vue (`A:2087-2100`) y Settings.vue (`Settings.vue:196-204`): crossfader 1, recientes 24, historial 15, autoUpdateCovers false. En una instalación nueva gana el store, porque `settingsStore.persist()` (`A:1678`) escribe antes de que App.vue compruebe si existe la clave. Además el store normaliza con `Number(x) || default`, así que **crossfader 0 se convierte en 8** al reiniciar. Definir defaults explícitos en la reescritura.

**Al guardar ajustes** (`settingsSaved` `A:3859`): reaplica tema, salidas de audio, velocidad base, recorta el historial al nuevo límite, quita de la selección actual los tags excluidos y **cierra el panel**.

**Dispositivos de salida** (`A:2478-2588`): se enumeran las salidas de audio (pide permiso de micrófono si no hay etiquetas). Resolución: el id recordado si sigue existiendo; si no, el dispositivo cuyo nombre contiene "built-in"; si no, el primero. El resultado se escribe de vuelta en `vmusic_settings`. Si el dispositivo de preview desaparece, se vuelve al predeterminado sin alerta.

---

## 6. Temas y detalles visuales

- Fuente: familia "Helixa" que en realidad carga **Inter** Regular (400) e Inter SemiBold (como 700) (`R/assets/main.css:18-30`, `tailwind.config.js`).
- 11 esquemas vía `html[data-color-schema]` (`main.css:40-393`): `monochrome, sunset (default), aurora, orquidea, tormenta_cobre, bosque, linen, coral, nocturno, ocean, oceano`. Alias heredados: `default`→`sunset`, `graphite`→`aurora` (`R/composables/useTheme.js:21`). No hay modo claro/oscuro: cada esquema define ~26 variables. Las relevantes: `--vm-ant-primary` (acento de botones/selección), `--vm-player-wave-a` / `--vm-player-wave-b` (colores de deck A/B), `--vm-bg-body`, cursor, región, etc.

| Esquema | primary | wave A | wave B | body |
|---|---|---|---|---|
| sunset | #ea580c | #f59e0b | #f43f5e | #2f1723 |
| monochrome | #3b82f6 | #3b82f6 | #ef4444 | #171717 |
| aurora | #00bbff | #ff00ae | #00bbff | #101820 |
| orquidea | #9333ea | #c084fc | #7e22ce | #1a1024 |
| tormenta_cobre | #a05a2c | #d1925b | #7a4a2a | #201710 |
| bosque | #2f855a | #65a30d | #0ea5a4 | #13251c |
| linen | #fdbb2d | #fdbb2d | #22c1c3 | #211d18 |
| coral | #dc2626 | #ef4444 | #be123c | #2a1115 |
| nocturno | #006fff | #deb900 | #006fff | #010014 |
| ocean | #14b8a6 | #2dd4bf | #22d3ee | #082025 |
| oceano | #0284c7 | #38bdf8 | #0369a1 | #03111a |

- Cambio de tema: transición de 1000 ms en colores de toda la UI (`main.css:404-410`); se emite el evento `vmusic-color-schema-changed` para que decks y editor de onda redibujen.
- Fondo de la app (`A:5554-5564`): gradiente vertical de `wave-a 35 % + negro` a `wave-b 35 % + negro`, más un oscurecido horizontal (negro 42 % a la izquierda → transparente al 52 %).
- Panel secundario: superficie casi blanca cálida (`#f1efed` con 3 % de wave-a), filas `#fbfaf8`/`#faf8f6`, seleccionada = primary 14 % sobre blanco, hover = primary 9 % (`A:5510-5529`). Texto de tabla `#0f172a`.
- Badges de deck "A"/"B" con fondo wave-a / wave-b. Botones de transporte: círculos negro 30 % con iconos blancos. Texto de ETA en `#cbd5e1`.
- Badge "Reciente": píldora amarilla clara. Badge de descargas: círculo rojo 16 px.

---

## 7. Updater, changelog, notas, modales

**Updater** (`R/composables/useCustomUpdater.js`, plantilla `A:758-879`): overlay a pantalla completa (z máximo, fondo oscuro con gradientes radiales de los colores de deck) con tarjeta de 560 px: píldora de estado, spinner (salvo listo/error), título, mensaje, "Version X", barra de progreso con valores **fijos por estado** (checking 12 %, available 28 %, downloading 68 %, resto 100 %; no hay progreso real), tarjeta "Estado" y botones.
- Estados: `idle`, `up-to-date`, `checking`, `available`, `downloading`, `downloaded`, `installing`, `error`. El overlay se muestra automáticamente en todos menos idle/up-to-date.
- Títulos: "Buscando actualizaciones", "Actualización disponible", "Descargando actualización", "Actualización lista", "Instalando actualización", "Error de actualización". Píldoras: Buscando / Descargar / Descargando / Instalar / Instalando / Error.
- Botones: "Descargar actualización" (available), "Instalar ahora" (downloaded), "Reintentar" (error), "Cerrar" (todos menos installing). Clic fuera de la tarjeta también cierra.
- El flujo es automático (descarga e instalación sin intervención desde v1.6.21); el icono del sidebar solo aparece en `error`.
- IPC: `custom-updater:get-state`, `custom-updater:check`, `custom-updater:check-and-prepare`, `custom-updater:install-now`, evento `custom-updater:state`.
- Dev: panel flotante "Update preview" con 6 presets.

**Changelog** (`R/components/Changelog.vue`, datos en `R/assets/changelog.json`, empaquetado): título "Registro de cambios", acordeón por versión (`vX.Y.Z` + fecha en español largo), todos colapsados; categorías: ✨ Nuevas funciones, 🐛 Correcciones, 🚀 Mejoras de rendimiento, ♻️ Refactorización, 📝 Otros cambios; "Sin cambios destacados" si vacío; pie "Powered by Salsamanía".

**Notas por canción** (`R/composables/useSongNotes.js`): mapa `ytid → texto` en `localStorage['vmusic_song_notes']`; se editan en Edit/Download; en la tabla se muestra icono con tooltip (máx 260 px, respeta saltos de línea). Se recargan con el evento `vmusic-song-notes-changed`. Las notas son solo locales (no van al backend).

**Modales/overlays en App.vue**: Crear nueva playlist, Guardar playlist, menú contextual, overlay del updater, panel secundario. Toasts de Ant (`message.success/error`). Alertas nativas: "No se pudo reproducir la previsualización en los audífonos.", "No se pudo cambiar la salida de previsualización."

**Badge de descargas** (`A:2223-2257`): lee `vmusic_download_tasks`; cuenta tareas que no están `done`/`error` y con actividad en los últimos 5 min; purga las caducadas; se refresca con `vmusic-download-tasks-changed`.

---

## 8. Estado persistido y llamadas al backend

**localStorage**:
| Clave | Contenido |
|---|---|
| `vmusic_settings` | Ajustes (§5) |
| `vmusic_library_state` | `{artists[], tags[], artistMode, tagMode, page, search, sort:{column, order}}` (`A:2822-2855`) |
| `vmusic_song_history` | Array de canciones completas + `historyId`, `playedAt`, `playedAtText` (YYYY-MM-DD HH:mm:ss), recortado a `historyLimit` |
| `vmusic_song_notes` | Mapa ytid → nota |
| `vmusic_download_tasks` | Tareas de descarga (propiedad de Download.vue) |
| `vmusic_cover_map`, `vmusic_cover_zoom` | Portadas y zoom por canción (Player/Edit/Download) |
| `vmusic_device_aliases` | Alias de dispositivos (Settings) |
| `vmusic_center_visualizer` | '1'/'0' (función desactivada) |

No persistido: cola, selección, decks cargados, Autopausa, `isFirstPlay`, último deck activo.

**Transporte**: todo `fetch`/axios a `http://localhost:3000` se intercepta y se envía por IPC `backend:request {method, path, query, body}` → `{status, data}` (`R/lib/ipc-http.js`). Timeout 30 s. Los 404 de `/songs/fade-profile/:id` y `/songs/touch-speed-version/:id` se silencian. `R/lib/query-cache.js` (caché con TTL) no se usa en estos archivos.

**Endpoints usados desde App.vue / stores / composables**:
| Llamada | Propósito |
|---|---|
| `POST /songs/update-tags {recentlyAddedTime}` | Recalcular tag "reciente" al abrir Biblioteca |
| `GET /tags`, `GET /artists` | Listas (se ordenan por nombre en cliente) |
| `POST /songs/filter {artists, tags}` | Traer toda la biblioteca |
| `POST /songs/by-id {ids}` | Detalle al agregar a la cola |
| `GET /songs/:id` | Refrescar canción tras editar/cambiar portada |
| `POST /songs/delete {id}` | Eliminar (respuesta: `[id]`) |
| `POST /songs/update-markers/:id {start,end}` | Guardar marcas del editor de onda; luego vuelve a Biblioteca |
| `POST /songs/save-speed {id, speed}` | Guardar velocidad por canción cuando el deck emite `speed` |
| `GET /playlists`, `POST /playlists {name, songs}`, `POST /playlists/:id/add-songs {songIds}` | Playlists guardadas |

Definidos en `R/lib/api-client.js` pero usados por otros componentes: `/songs/update/:id`, `/songs/increment-playcount/:id`, `/songs/speed-version/:id[?use=1]`, `/songs/fade-profile/:id`, `/songs/preprocess-speed`, `/songs/save`, `/songs/import`, `/artists` (POST, `/artists/:id`, `/artists/delete/:id`), `/tags/save`, `/tags/:id`, `GET/PUT/DELETE /playlists/:id`, `/apple-music/check`, `/download`, `GET /lyrics?artist=&title=`. En `api-config.js` además: `/songs/get-one-by-tag`, `/songs/count`, `/audio/recognize`, `/search`, `/details`.

**IPC directo** (`src/preload/index.js`): `backend:get-media-url {folder, ytid}` (URL de audio para preview), `get-window-display-mode`, `system-power-event`, `custom-updater:*`, `covers:*`, `mp3:import-file`, portapapeles.

**Formas del payload**: el backend a veces devuelve arrays como objetos indexados (`{"0":…,"1":…}`) o envueltos en `{data:[…]}`; `toArrayPayload` (`A:2940`) lo normaliza. Los campos de canción usan mayúscula: `Artists`, `Tags`; otros: `id, name, ytid, folder, duration, duration_original, start, end, playCount, isAppleMusic, cantante, compositor`.

---

## 9. Comportamientos sutiles y cosas rotas o sin terminar

**A preservar**:
- Ducking: si preview y decks comparten dispositivo de salida, los decks bajan a 0.2× mientras hay preview (tabla, cola o editor de onda) (`A:1739-1761`).
- Preview: un solo reproductor; arrancar otro corta el anterior; errores de aborto se ignoran; al terminar o fallar se resetea.
- Abrir/cerrar cualquier panel detiene el preview y limpia selección y búsqueda en memoria (la búsqueda guardada se restaura al reabrir Biblioteca).
- Tras guardar en Edit: recarga biblioteca, actualiza metadatos en decks que tengan esa canción y cierra el panel (`A:3909`). Tras guardar marcas de onda: los decks inactivos con esa canción reciben las nuevas marcas; vuelve a Biblioteca.
- Tras importar MP3: vuelve a Biblioteca. Tras descargar: el panel de descargas se queda abierto.
- `isFirstPlay`: el primer play de la sesión solo puede arrancar el deck A.
- Segundo deck se carga 1 s después del primero cuando ambos están vacíos.
- Rechazos de promesa tipo `AbortError` se silencian globalmente (`R/main.js:11`).

**Roto o inconsistente (decidir si replicar la intención)**:
1. Flechas y ⌘Z no funcionan (§4).
2. Desplegable de fuente no filtra la tabla (§2).
3. Búsqueda: no quita acentos a la consulta y añade coincidencia difusa que antes no existía (§2).
4. Eventos de suspensión/bloqueo (`A:4398-4443`): la intención es recordar qué decks sonaban y reanudarlos 900 ms después de despertar/desbloquear, reaplicando la salida de audio. Hoy lanza ReferenceError porque `playbackStateBeforePowerInterruption` no está en el ámbito de App.vue.
5. Botón "Reintentar" del updater llama `window.electron2.checkForUpdates`, que no existe (el preload expone `checkCustomUpdater`) (`useCustomUpdater.js:198`).
6. Menú contextual: no se cierra al hacer clic fuera (el overlay depende de `showMenu`, que nunca se pone en true); solo se cierra al elegir una opción. No reposiciona si se sale de la pantalla.
7. Letras sincronizadas: la UI existe pero nunca se llama a `fetchLyricsForPlayer` → nunca se muestran. Visualizador central: desactivado con `false &&` (`A:4038`).
8. M3U import/export: oculto y con el composable roto (§3).
9. `recentSongHistory` usa el `historyLimit` leído al arrancar (`A:1948`), no el actual, hasta reiniciar.
10. Notas: `getSongNote` exige `ytid`; si la canción no tiene, no se muestra aunque exista por id.
11. Eliminar canción y Vaciar cola no piden confirmación. `deleteSong` ignora errores en silencio.
12. Aleatorio: el array de ids (`playlist`) queda en orden barajado y `playlistDetails` en orden por playCount; se desincronizan (solo afecta al `history` interno de ids, sin efecto visible).
13. `checkPlayers(player1)` pasa el objeto player como parámetro `play` (siempre verdadero); funciona por casualidad porque `loaded` se emite antes de que el estado sea Listo.
14. Los stores `player.js` y `playlist.js` contienen métodos con otro modelo de datos (`entry.song`, estados `'playing'`) que App.vue no usa; `playlistStore.updatePlaylistSearch` referencia una variable `results` inexistente. Tratar como código muerto: la lógica real está en App.vue. Excepción usada: `playlistStore.addSongToTop` y `repeatedArtistWarningSet`.
15. `HEADPHONE_REGEX`, `calcularPorcentaje`, `tagHistory`, `currentMode`, `uiStore.showMenu`, `query-cache.js` y el router: sin uso efectivo.
16. Logs de depuración `[vmusic][getTags]` etc. en cada carga.

**Archivos clave**: `R/App.vue`, `R/stores/{library,player,playlist,settings,ui}.js`, `R/composables/{useKeyboardShortcuts,useM3U,useTheme,useCustomUpdater,useSongEditing,useSongNotes}.js`, `R/lib/{api-client,api-config,ipc-http,query-cache,spotify-cover}.js`, `R/assets/main.css`, `R/assets/changelog.json`, `R/components/Multiselect.vue`, `/Users/rvizcaino/Work/Personal/v-music-frontend/src/preload/index.js`. Copia de App.vue previa al refactor (referencia de intención original) en `/private/tmp/claude-501/-Users-rvizcaino--claude-spares-spare-fwXl3t/06c18607-c0ac-4b51-8ab0-fb2ea7f0190d/scratchpad/App_prev.vue` (temporal; se regenera con `git show a7767dc^:src/renderer/src/App.vue`).

No leí en detalle Player.vue, Edit.vue, Download.vue, Settings.vue, Wave.vue, Playlists.vue, Artists.vue, Tags.vue, AddMp3.vue ni useLyrics/useCoverArt/useAudioOutput (solo comprobaciones puntuales); necesitan su propio inventario.
