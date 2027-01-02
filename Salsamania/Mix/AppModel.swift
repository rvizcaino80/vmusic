import AppKit
import QuartzCore
import MediaPlayer

enum Panel: Hashable {
    case library, download, addMP3, history, playlists, artists, tags, settings, problems, effects, automations, lyrics
    case edit(Int64)
    case wave(Int64)
    /// Edición de varias canciones a la vez.
    case batch([Int64])
    /// Revisión y descarga de una playlist de YouTube (identificador de la lista).
    case downloadPlaylist(String)
    /// Importar una lista de canciones desde un archivo JSON.
    case importList

    /// Paneles que se abren desde otro sitio para editar algo concreto.
    var isDetail: Bool {
        switch self {
        case .edit, .wave, .batch: return true
        default: return false
        }
    }

    /// Los paneles anchos ocupan casi toda la ventana.
    var isWide: Bool {
        switch self {
        case .library, .history, .wave, .downloadPlaylist, .importList: return true
        default: return false
        }
    }

    /// Parte del ancho libre de la ventana que ocupa el panel.
    var widthFraction: CGFloat {
        if isWide { return 11.0 / 12.0 }
        switch self {
        case .problems: return 0.62
        default: return 0.42
        }
    }
}

/// Diálogo propio de la app (confirmación, texto o elección), dibujado con el estilo del tema.
struct AppDialog: Identifiable {
    struct Action: Identifiable {
        let id = UUID()
        let title: String
        var primary = false
        var destructive = false
        let run: (String) -> Void
    }

    let id = UUID()
    let title: String
    var message: String?
    /// Con texto de ejemplo, el diálogo muestra un campo de texto.
    var placeholder: String?
    var initialText = ""
    /// El campo de texto se puede dejar vacío (por defecto hay que escribir algo para aceptar).
    var allowsEmpty = false
    /// Casilla opcional bajo el campo de texto; las acciones leen su valor al ejecutarse.
    var check: DialogCheck?
    var actions: [Action]
    var cancelTitle = "Cancelar"
}

/// Casilla de un diálogo. Es una clase para que la acción lea el valor elegido.
final class DialogCheck {
    let label: String
    /// Aviso que se muestra cuando la casilla está desmarcada.
    let offNote: String?
    var isOn: Bool

    init(label: String, offNote: String? = nil, isOn: Bool) {
        self.label = label
        self.offNote = offNote
        self.isOn = isOn
    }
}

/// Estado central de la app.
@Observable
final class AppModel {
    let settings: AppSettings
    let db: Database
    let audio: AudioCore
    let library: Library
    let mixer: Mixer
    let downloads: DownloadManager
    /// Playlist de YouTube Music cuyas canciones nuevas se descargan solas.
    let follower = PlaylistFollower()
    let analyzer = Analyzer()
    /// Letras sincronizadas con el audio de cada canción.
    let lyrics = LyricsStore()
    /// Grabación de la sesión en video.
    let recording = RecordingController()
    /// Página de control desde el teléfono, servida en la red local.
    let remote = RemoteControl()

    var panel: Panel? {
        didSet {
            guard panel != oldValue else { return }
            unsaved = nil
            // Al abrir un panel de detalle se recuerda desde dónde, para volver ahí al guardar o cancelar.
            if let panel, panel.isDetail, oldValue?.isDetail != true { panelBeforeDetail = oldValue }
            audio.preview.stop()
            streamPreview.stop()
            // Se suelta el foco del campo que lo tuviera: su contorno quedaba dibujado encima del panel.
            NSApp?.keyWindow?.makeFirstResponder(nil)
            // La biblioteca ya está al día en memoria: al abrir solo se revisa, sin bloquear la apertura,
            // si toca renovar la etiqueta de "agregado reciente".
            if panel == .library {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.library.refreshRecentIfDue() }
            }
            if panel == .history { reloadHistory() }
            if panel == .playlists { reloadPlaylists() }
            if panel == .problems { library.checkFiles() }
        }
    }

    private(set) var toast: String?
    private(set) var toastIsError = false
    private(set) var history: [HistoryEntry] = []
    /// Canción compartida que el panel Descargar debe cargar en su formulario (nil si no hay ninguna pendiente).
    var pendingShared: SharedSong?
    /// Tarjeta de canción que se está mostrando para copiarla (nil si no hay ninguna a la vista).
    var shareCard: ShareCard?
    /// Efectos compartidos cuyo sonido se está bajando ahora, para no bajarlos dos veces.
    var incomingEffects: Set<String> = []
    /// Canción cuya portada se muestra en grande (nil si no hay ninguna a la vista).
    var coverSong: Song? {
        didSet { if coverSong == nil { coverPreview = nil } }
    }
    /// Imagen aún sin guardar (panel de info) que se muestra en lugar de la portada guardada.
    var coverPreview: NSImage?
    /// Tecla V: portada de la canción seleccionada en la biblioteca o la cola; si no hay ninguna, la de la que suena.
    func showSelectedCover() {
        if panel == .library {
            NotificationCenter.default.post(name: LibraryPanel.showCover, object: nil)
            return
        }
        if panel == nil, let entry = mixer.queue.first(where: { mixer.selection.contains($0.id) }) {
            coverSong = entry.song
            return
        }
        showPlayingCover()
    }
    func showPlayingCover() {
        if let song = mixer.activeDeck?.song { coverSong = song }
    }
    /// Canción cuyo tempo se está marcando a golpes (pantalla «Marcar tempo»); nil si no está abierta.
    var tapTempoSongID: Int64?
    /// Canciones marcadas para eliminarse de la biblioteca en cuanto salgan de su deck
    /// (al terminar de sonar o al descargarse). No se guarda: al cerrar la app se olvida.
    private(set) var pendingDeletion: Set<Int64> = []
    @ObservationIgnored private var deletionCheckScheduled = false
    /// Nombre del evento o de la sesión («Cumple de Jane»). Vacío si no se le ha puesto.
    /// Se conserva al cerrar la app y se borra al empezar una sesión nueva.
    var sessionName: String = UserDefaults.standard.string(forKey: "session.name") ?? "" {
        didSet { UserDefaults.standard.set(sessionName, forKey: "session.name") }
    }
    /// Biblioteca fijada: agregar canciones a la cola o a un deck no la cierra; solo se cierra a mano
    /// (clic fuera, Esc o la barra lateral). Por defecto no está fijada. Se conserva al cerrar la app.
    var libraryPinned: Bool = UserDefaults.standard.bool(forKey: "library.pinned") {
        didSet { UserDefaults.standard.set(libraryPinned, forKey: "library.pinned") }
    }

    /// La biblioteca debe poner el foco en su buscador en cuanto esté a la vista (atajo B).
    var pendingLibrarySearchFocus = false

    /// Atajo B: abre la biblioteca con todo marcado y el buscador listo para escribir.
    func openGlobalSearch() {
        library.showEverything()
        panel = .library
        pendingLibrarySearchFocus = true
    }

    /// Cierra el panel tras agregar música (a la cola o a un deck), salvo que sea la biblioteca fijada.
    func closePanelAfterAdding() {
        if panel == .library && libraryPinned { return }
        panel = nil
    }

    /// Estilo de los títulos (mayúscula inicial y nombres propios) y canciones que no lo siguen.
    let titleStyle = TitleStyle()
    /// Canciones repetidas en la biblioteca (Solución de problemas).
    let duplicates = Duplicates()
    @ObservationIgnored private var titleRefreshScheduled = false
    /// Escucha de resultados de búsqueda sin descargarlos (panel de importar lista).
    let streamPreview = StreamPreview()
    /// Lista que se está importando (nil si no hay ninguna abierta). Sigue viva con el panel cerrado.
    var listImport: ListImportSession?
    /// Lista que se arma con IA a partir de un texto (Automatizaciones). Sigue con el panel cerrado.
    let research = SongResearch()
    /// Cambio de las canciones de Apple Music por su versión de YouTube Music (Solución de problemas).
    let appleMusic = AppleMusicReplacer()
    /// Canción que la biblioteca debe seleccionar y dejar a la vista al abrirse (nil si no hay ninguna pendiente).
    var libraryReveal: Int64?
    /// Apagado de la música continua por tiempo.
    let autoStop = AutoStop()
    /// Música continua: ajustes y tanda en curso.
    let continuous = ContinuousPlay()
    /// Fechas en las que la música automática puede elegir ciertas canciones.
    let calendar: SongCalendar
    /// Canciones a las que el calendario debe ponerles fechas (nil si no se ha pedido desde la biblioteca o la cola).
    var calendarSongs: [Int64]?
    @ObservationIgnored private var calendarTimer: Timer?
    @ObservationIgnored private var refillScheduled = false
    /// Canciones que ya sonaron desde que se abrió la app, en orden (la más reciente al final).
    private(set) var sessionPlays: [SessionPlay] = []
    /// Momento en que empezó a sonar la primera canción de la sesión.
    private(set) var sessionStart: Date?
    private(set) var playlists: [Playlist] = []
    var isOptionDown = false
    @ObservationIgnored private var panelBeforeDetail: Panel?

    /// Cierra un panel de detalle (info, marcas, edición en lote) y vuelve a lo que había antes:
    /// la biblioteca si se abrió desde ella, o la ventana principal si se abrió desde un deck.
    /// Un panel estrecho pide el ancho de los anchos mientras muestra algo que lo necesita
    /// (el recorte de un efecto, que es un editor de onda).
    var panelExpanded = false

    func closeDetail() {
        panel = panelBeforeDetail
        panelBeforeDetail = nil
    }

    /// Lo que se perdería al cerrar el panel que está a la vista (nil si no hay nada sin guardar).
    /// Lo mantiene al día el propio panel con `.unsavedChanges`.
    @ObservationIgnored var unsaved: (owner: UUID, message: String)?

    /// Cierre o cambio de panel pedido por el usuario (Esc, clic fuera, barra lateral, menú):
    /// si hay cambios sin guardar, pregunta antes de perderlos.
    func requestPanel(_ target: Panel?) {
        guard target != panel else { return }
        guard let unsaved else {
            panel = target
            return
        }
        dialog = AppDialog(title: "¿Descartar los cambios?", message: unsaved.message,
                           actions: [.init(title: "Descartar", destructive: true) { [weak self] _ in
                               self?.unsaved = nil
                               self?.panel = target
                           }])
    }
    /// Diálogo visible sobre toda la ventana (nil si no hay ninguno).
    var dialog: AppDialog?
    /// Archivos de audio soltados desde Finder, pendientes de importar en "Agregar MP3".
    var pendingImports: [URL] = []

    /// Con argumentos -test… la app no guarda ni recupera la cola (pruebas automáticas).
    static let isTestRun = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-test") }

    @ObservationIgnored private var toastToken = 0
    @ObservationIgnored private var decksBeforeSleep: [Deck] = []
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var backupTimer: Timer?

    init() throws {
        settings = AppSettings()
        db = try Database()
        audio = AudioCore(settings: settings)
        library = Library(db: db, settings: settings)
        calendar = SongCalendar(db: db.db)
        mixer = Mixer(audio: audio)
        downloads = DownloadManager()
        downloads.model = self
        analyzer.model = self
        follower.model = self
        lyrics.model = self
        appleMusic.model = self
        remote.model = self
        recording.model = self
        audio.onTick = { [recording] in recording.trackDecks() }
        mixer.shouldMatchTempo = { [settings] in settings.matchTempo }

        mixer.onFinished = { [weak self] song in
            self?.recordHistory(song)
            self?.recording.songEnded()
            self?.schedulePendingDeletions()
        }
        mixer.onFirstPlay = { [weak self] song in
            guard let self else { return }
            if self.sessionStart == nil { self.sessionStart = Date() }
            do {
                try self.db.incrementPlayCount(id: song.id)
                self.library.patch(song.id) { $0.playCount += 1 }
            } catch {
                self.report(error)
            }
        }
        mixer.onSpeedChanged = { [weak self] song, speed in
            guard let self else { return }
            do {
                try self.db.saveSpeed(id: song.id, speed: speed)
                self.library.patch(song.id) { $0.speed = speed }
            } catch {
                self.report(error)
            }
        }
        mixer.onLoadFailed = { [weak self] song in
            self?.showToast("No se pudo cargar \"\(song.name)\": falta el archivo o está dañado", error: true)
            self?.library.checkFiles()
        }
        mixer.onAudioError = { [weak self] in
            self?.showToast("No hay salida de audio disponible. Revisa el dispositivo en Ajustes.", error: true)
        }
        library.onError = { [weak self] error in self?.report(error) }
        calendar.onError = { [weak self] error in self?.report(error) }
        calendar.onChange = { [weak self] in self?.applyCalendar() }
        mixer.allowsAuto = { [calendar] id, date in calendar.allows(id, at: date) }
        // En pausa la hora prevista de cada canción se va corriendo sin que nada avise.
        let calendarCheck = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.applyCalendar() }
        RunLoop.main.add(calendarCheck, forMode: .common)
        calendarTimer = calendarCheck
        settings.onChange = { [weak self] in self?.applySettings() }
        mixer.onNowPlayingChanged = { [weak self] in
            self?.updateNowPlaying()
            self?.autoStop.musicChanged()
            self?.scheduleRefill()
            self?.schedulePendingDeletions()
            self?.lyrics.refresh()
        }
        mixer.onQueueChanged = { [weak self] in
            self?.scheduleRefill()
            self?.schedulePendingDeletions()
            self?.lyrics.refresh()
        }
        library.onReload = { [weak self] in
            guard let self else { return }
            self.calendar.reload()
            self.scheduleTitleRefresh()
            self.remote.libraryChanged()
            // Lo que está en la cola y en los decks son copias: se ponen al día con cada recarga.
            self.mixer.refreshSongs { self.library.song($0) }
        }
        scheduleTitleRefresh()
        streamPreview.outputDeviceUID = { [settings] in settings.previewDeviceUID }
        streamPreview.onError = { [weak self] message in self?.showToast(message, error: true) }
        continuous.onChange = { [weak self] in
            guard let self else { return }
            self.autoStop.continuousChanged(enabled: self.continuous.enabled)
            // Al apagarla se van las automáticas que aún no han sonado; al encenderla, se rellena.
            if self.continuous.enabled { self.scheduleRefill() } else { self.mixer.removeAuto() }
        }
        autoStop.isSounding = { [mixer] in mixer.isAnySounding }
        autoStop.onExpire = { [mixer, continuous] in
            let finishing = mixer.finishWithCurrent()
            continuous.enabled = false
            return finishing
        }
        autoStop.onResume = { [mixer, continuous] in
            mixer.cancelFinish()
            continuous.enabled = true
        }
        autoStop.onFinished = { [recording] in recording.autoStopFinished() }
        autoStop.onCancelFinish = { [mixer] in mixer.cancelFinish() }
        mixer.onFinalSongEnded = { [autoStop] in autoStop.lastSongEnded() }
        mixer.onFinalSongDropped = { [autoStop] in autoStop.choose(nil) }
        continuous.onAmbienceChange = { [weak self] in
            // Las automáticas pendientes eran del ambiente anterior: se cambian por las del nuevo.
            self?.mixer.removeAuto()
            self?.scheduleRefill()
        }
        mixer.onDeckLoaded = { [weak self] deck in
            self?.scheduleRefill()
            self?.schedulePendingDeletions()
            self?.resolveMissingCover(for: deck)
            if let song = deck.song, !AppModel.isTestRun { self?.analyzer.analyze(song) }
            self?.lyrics.refresh()
        }

        // La app no deja dormir el equipo ni la pantalla mientras está abierta.
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled], reason: "Reproducción de música")
        setupRemoteCommands()
        observePower()

        db.backup()
        let timer = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in self?.db.backup() }
        RunLoop.main.add(timer, forMode: .common)
        backupTimer = timer

        library.reload(refreshRecent: true)
        if db.importedLegacy { showToast("Biblioteca importada: \(library.songs.count) canciones") }
        // Si faltan archivos, aparece el botón de "Solución de problemas" en la barra lateral.
        library.checkFiles()
        if !Self.isTestRun {
            remote.startIfEnabled()
            follower.start()
            // El análisis de tempo y tonalidad arranca solo, un poco después de abrir.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.analyzer.analyzeMissing() }
            let restored = mixer.restoreSaved { [library] in library.song($0) }
            if restored > 0, !db.importedLegacy { showToast("Cola recuperada: \(restored) canciones") }
        }
        // La app abre en la ventana principal, sin ningún panel desplegado.
        #if DEBUG
        runTestHooks()
        #endif
    }

    #if DEBUG
    /// Ganchos de prueba por argumentos de lanzamiento (solo en compilaciones Debug):
    /// -testMute YES · -testPanel nombre · -testQueue N · -testPlay YES · -testNearEnd segundos · -testLog ruta
    private func runTestHooks() {
        let args = UserDefaults.standard
        if args.bool(forKey: "testMute") { audio.setMuted(true) }
        // -testFollow YES: revisa la playlist seguida nada más abrir.
        if args.bool(forKey: "testFollow") { follower.check() }
        if let name = args.string(forKey: "testPanel") {
            let first = library.songs.first?.id ?? 0
            let map: [String: Panel?] = ["none": nil, "library": .library, "download": .download, "addMP3": .addMP3, "history": .history,
                                         "playlists": .playlists, "artists": .artists, "tags": .tags,
                                         "settings": .settings, "problems": .problems, "effects": .effects, "automations": .automations, "lyrics": .lyrics,
                                         "batch": .batch(Array(library.songs.prefix(6).map(\.id))), "edit": .edit(first), "wave": .wave(first)]
            if let value = map[name] { panel = value }
        }
        // -testDialog confirm|prompt|choose: abre un diálogo de ejemplo (capturas).
        switch args.string(forKey: "testDialog") {
        case "confirm": confirm(title: "¿Vaciar la cola de reproducción?", message: "Se quitan todas las canciones de la cola. Puedes deshacerlo justo después.", confirm: "Vaciar", destructive: true) {}
        case "prompt": prompt(title: "Guardar playlist", message: "Si ya existe una playlist con ese nombre, se reemplaza su contenido.", placeholder: "Nombre", initial: "Playlist de prueba", confirm: "Guardar") { _ in }
        case "choose": choose(title: "Cargar «Fiesta»", message: "24 canciones", options: [("Reemplazar la cola actual", {}), ("Agregar al final de la cola", {})])
        default: break
        }
        // -testEffects YES: dispara todos los efectos de ambiente uno tras otro.
        if args.bool(forKey: "testEffects") {
            for index in 0..<10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2 + Double(index) * 0.7) { [weak self] in self?.audio.effects.trigger(index: index) }
            }
        }
        // -testHitch ruta: mide cuánto se bloquea la interfaz. Cada segundo anota el mayor hueco (ms) entre dos
        // pasadas de un temporizador de 60 Hz, y marca los pasos de la prueba.
        if let hitchPath = args.string(forKey: "testHitch") {
            FileManager.default.createFile(atPath: hitchPath, contents: nil)
            func note(_ text: String) {
                guard let handle = FileHandle(forWritingAtPath: hitchPath) else { return }
                handle.seekToEndOfFile()
                handle.write((text + "\n").data(using: .utf8)!)
                handle.closeFile()
            }
            var last = CACurrentMediaTime(), worst = 0.0, second = 0
            let meter = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
                let now = CACurrentMediaTime()
                worst = max(worst, now - last)
                last = now
            }
            RunLoop.main.add(meter, forMode: .common)
            let report = Timer(timeInterval: 1, repeats: true) { _ in
                second += 1
                note(String(format: "t=%02d  peor hueco %4.0f ms", second, worst * 1000))
                worst = 0
            }
            RunLoop.main.add(report, forMode: .common)
            func step(_ at: Double, _ name: String, _ work: @escaping () -> Void) {
                DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                    let started = CACurrentMediaTime()
                    work()
                    note(String(format: "   >> %@ (la llamada tardó %.0f ms)", name, (CACurrentMediaTime() - started) * 1000))
                }
            }
            step(4, "abrir biblioteca") { [weak self] in self?.panel = .library }
            step(7, "artistas: Ninguno") { [weak self] in self?.library.selectNoArtists() }
            step(9, "artistas: Todos") { [weak self] in self?.library.selectAllArtists() }
            step(11, "etiquetas: Ninguno") { [weak self] in self?.library.selectNoTags() }
            step(13, "etiquetas: Todos") { [weak self] in self?.library.selectAllTags(includeExcluded: true) }
            step(15, "cerrar panel") { [weak self] in self?.panel = nil }
            step(17, "abrir biblioteca") { [weak self] in self?.panel = .library }
            step(19, "abrir ajustes") { [weak self] in self?.panel = .settings }
            step(21, "cerrar panel") { [weak self] in self?.panel = nil }
        }
        // -testTip "texto": muestra la ayuda emergente a los 3 s (capturas).
        if let tip = args.string(forKey: "testTip") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { TooltipWindow.shared.show(tip, owner: UUID()) }
        }
        // -testTipStress YES: muestra y oculta la ayuda emergente sin parar, con textos de distinto tamaño.
        if args.bool(forKey: "testTipStress") {
            var n = 0
            let stress = Timer(timeInterval: 0.05, repeats: true) { _ in
                n += 1
                if n % 3 == 0 { TooltipWindow.shared.hide() } else {
                    TooltipWindow.shared.show(String(repeating: "Texto de ayuda de prueba ", count: 1 + n % 6), owner: UUID())
                }
            }
            RunLoop.main.add(stress, forMode: .common)
        }
        // -testAnalyze N -testLog ruta: analiza N canciones al azar y escribe tempo, tonalidad y tiempo empleado.
        let analyzeCount = args.integer(forKey: "testAnalyze")
        if analyzeCount > 0, let path = args.string(forKey: "testLog") {
            let songs = Array(library.songs.shuffled().prefix(analyzeCount))
            DispatchQueue.global(qos: .userInitiated).async {
                var lines = ""
                for song in songs {
                    let started = Date()
                    let result = TrackAnalysis.analyze(url: song.fileURL)
                    lines += String(format: "%.2fs  %@  %@  | %@ - %@\n", Date().timeIntervalSince(started),
                                    result.map { String(format: "%.1f", $0.bpm) } ?? "sin-bpm", result?.key ?? "-", song.name, song.artistNames)
                }
                try? lines.write(toFile: path + ".analisis", atomically: true, encoding: .utf8)
            }
        }
        // -testPair "idA,idB": pone en cola esas dos canciones, en ese orden (pruebas del tempo igualado).
        if let pair = args.string(forKey: "testPair") {
            let songs = pair.split(separator: ",").compactMap { Int64($0) }.compactMap { library.song($0) }
            mixer.add(songs, mode: .append)
        }
        let count = args.integer(forKey: "testQueue")
        if count > 0 {
            var songs = Array(library.songs.shuffled().prefix(count))
            // -testMissing YES: la segunda canción apunta a un archivo que no existe.
            if args.bool(forKey: "testMissing"), songs.count > 1 { songs[1].folder = "carpeta-inexistente" }
            mixer.add(songs, mode: .append)
        }
        if args.bool(forKey: "testFilters") {
            // Simula los botones Ninguno / Todos de los filtros de la biblioteca.
            let steps: [(Double, () -> Void)] = [
                (3, { [weak self] in self?.library.selectNoTags() }),
                (5, { [weak self] in self?.library.selectAllTags(includeExcluded: false) }),
                (7, { [weak self] in self?.library.selectNoArtists() }),
                (9, { [weak self] in self?.library.selectAllArtists() }),
            ]
            for (delay, step) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: step) }
        }
        // -testMute YES: sin sonido por los altavoces.
        // -testRestore YES: recupera la cola guardada en las preferencias.
        // -testRecord ruta: graba en ese archivo. Con -testRecordSeconds N para «a mano»; con -testAutoStop N, por el apagado
        // a los N minutos; sin ninguno, cuando se acabe la música. Al terminar anota el resultado y cierra la app.
        if args.bool(forKey: "testMute") { audio.isMuted = true }
        if args.bool(forKey: "testRestore") { _ = mixer.restoreSaved { [library] in library.song($0) } }
        // -testBefore sonando|pausa|mezcla: cómo está la música al empezar a grabar.
        let before = args.string(forKey: "testBefore")
        if before != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [mixer] in mixer.play() }
            if before == "pausa" { DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [mixer] in mixer.pause() } }
            // Con un efecto de ambiente sonando.
            if args.bool(forKey: "testEffect") { DispatchQueue.main.asyncAfter(deadline: .now() + 11.6) { [audio] in audio.effects.trigger(index: 0) } }
            if before == "mezcla" { DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [mixer] in mixer.mixNow() } }
        }
        if let path = args.string(forKey: "testRecord") {
            DispatchQueue.main.asyncAfter(deadline: .now() + (before == nil ? 4 : 12)) { [weak self] in
                guard let self else { return }
                let minutes = args.integer(forKey: "testAutoStop"), seconds = args.double(forKey: "testRecordSeconds")
                if minutes > 0 { self.autoStop.choose(.minutes(minutes)) }
                // -testLook YES: además, fotos de la ventana en cada paso. -testQuit N: cierra la app a los N segundos, grabando.
                if args.bool(forKey: "testLook") { self.recording.testLook(String(path.dropLast(4))) } else { self.recording.start(file: URL(fileURLWithPath: path)) }
                let quit = args.double(forKey: "testQuit")
                if quit > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + quit) { NSApp.terminate(nil) } }
                if seconds > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { self.recording.toggle() } }
                // -testScript "20 velocidad 10;30 salto 60;45 pausa;49 sigue;60 mezcla;90 corte": acciones a los N segundos.
                for step in (args.string(forKey: "testScript") ?? "").split(separator: ";") {
                    let parts = step.split(separator: " "), value = parts.count > 2 ? Double(parts[2]) ?? 0 : 0
                    guard parts.count > 1, let at = Double(parts[0]) else { continue }
                    DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                        let deck = self.mixer.activeDeck
                        switch parts[1] {
                        case "velocidad": deck?.changeSpeed(by: Int(value))
                        case "salto": deck?.seek(to: value)
                        case "pausa": self.mixer.pause()
                        case "sigue": self.mixer.play()
                        case "mezcla": self.mixer.mixNow()
                        case "corte": self.mixer.next()
                        default: break
                        }
                    }
                }
                let watch = Timer(timeInterval: 1, repeats: true) { _ in
                    guard !self.recording.isBusy, let dialog = self.dialog, dialog.placeholder == nil else { return }
                    AudioLog.write("Prueba de grabación: \(dialog.title) · \(dialog.message ?? "")")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }
                }
                RunLoop.main.add(watch, forMode: .common)
            }
        }
        // -testAutoStopLook base: fotos del apagado por tiempo, ilimitado y en marcha, en oscuro, claro y ventana estrecha.
        if let base = args.string(forKey: "testAutoStopLook") {
            let steps: [(String, () -> Void)] = [
                ("oscuro-ilimitado", { self.settings.modernScheme = "dark" }),
                ("oscuro-esperando", { self.autoStop.choose(.minutes(60)) }),
                ("oscuro-contando", { self.mixer.play() }),
                ("claro-contando", { self.settings.modernScheme = "light" }),
                ("claro-ilimitado", { self.autoStop.choose(nil) }),
                ("claro-sin-continua", { self.continuous.enabled = false }),
                ("claro-ancha", {
                    self.continuous.enabled = true
                    self.recording.testResize(width: 1728)
                }),
                ("estrecha-ilimitado", {
                    self.continuous.enabled = true
                    self.recording.testResize(width: 1000)
                }),
                ("estrecha-contando", { self.autoStop.choose(.minutes(90)) }),
            ]
            for (n, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4 + Double(n) * 3.5) {
                    step.1()
                    self.recording.shoot("\(base)-\(n)-\(step.0).png", after: 1.5)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5 + Double(steps.count) * 3.5) { NSApp.terminate(nil) }
        }
        guard let logPath = args.string(forKey: "testLog") else { return }
        FileManager.default.createFile(atPath: logPath, contents: nil)
        let started = Date()
        var didPlay = false, didSeek = false, didSpeed = false, didNext = false, didPause = false, didResume = false
        let speed = args.integer(forKey: "testSpeed")
        let nearEnd = args.double(forKey: "testNearEnd")
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = Date().timeIntervalSince(started)
            if args.bool(forKey: "testPlay"), !didPlay, t > 3 {
                didPlay = true
                self.mixer.play()
            }
            if nearEnd > 0, !didSeek, t > 6, let deck = self.mixer.soundingDeck {
                didSeek = true
                deck.seek(to: deck.endMark - nearEnd)
            }
            if speed != 0, !didSpeed, t > 5 { didSpeed = true; self.mixer.activeDeck?.changeSpeed(by: speed) }
            if args.bool(forKey: "testNext"), !didNext, t > 9 { didNext = true; self.mixer.next() }
            if args.bool(forKey: "testPause"), !didPause, t > 12 { didPause = true; self.mixer.pause() }
            if args.bool(forKey: "testPause"), !didResume, t > 15 { didResume = true; self.mixer.play() }
            let line = self.audio.decks.map { d in
                String(format: "%@ st=%d pos=%.1f/%.1f rem=%.1f vel=%.3f sync=%.3f %@", d.name, d.status.rawValue, d.position, d.endMark, d.remaining, d.rate, d.syncFactor, d.song?.name ?? "-")
            }.joined(separator: " | ")
            if let handle = FileHandle(forWritingAtPath: logPath) {
                handle.seekToEndOfFile()
                handle.write(String(format: "%5.1f q=%d %@\n", t, self.mixer.queue.count, line).data(using: .utf8)!)
                handle.closeFile()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
    #endif

    var theme: ColorScheme11 { settings.theme }

    // MARK: - Avisos

    /// ⌘[ y ⌘]: mueve la letra de la canción activa respecto al audio.
    func nudgeLyrics(by delta: Double) {
        guard let song = mixer.activeDeck?.song else { return }
        lyrics.nudge(song, by: delta)
    }

    func showToast(_ text: String, error: Bool = false) {
        toast = text
        toastIsError = error
        toastToken += 1
        let token = toastToken
        DispatchQueue.main.asyncAfter(deadline: .now() + (error ? 5 : 2.5)) { [weak self] in
            guard let self, self.toastToken == token else { return }
            self.toast = nil
        }
    }

    func report(_ error: Error) { showToast(error.localizedDescription, error: true) }

    // MARK: - Diálogos

    func confirm(title: String, message: String? = nil, confirm: String, destructive: Bool = false, action: @escaping () -> Void) {
        dialog = AppDialog(title: title, message: message,
                           actions: [.init(title: confirm, primary: !destructive, destructive: destructive) { _ in action() }])
    }

    func prompt(title: String, message: String? = nil, placeholder: String, initial: String = "", confirm: String, allowEmpty: Bool = false,
                action: @escaping (String) -> Void) {
        dialog = AppDialog(title: title, message: message, placeholder: placeholder, initialText: initial, allowsEmpty: allowEmpty,
                           actions: [.init(title: confirm, primary: true) { text in action(text) }])
    }

    func choose(title: String, message: String? = nil, options: [(String, () -> Void)]) {
        dialog = AppDialog(title: title, message: message,
                           actions: options.enumerated().map { index, option in .init(title: option.0, primary: index == 0) { _ in option.1() } })
    }

    // MARK: - Canciones

    func songChanged(_ id: Int64) {
        library.reload()
        if let song = library.song(id) { mixer.songUpdated(song) }
    }

    /// Con `keptID`, sus playlists, etiquetas, reproducciones e historial pasan antes a esa otra canción.
    /// Devuelve false si no se eliminó.
    @discardableResult
    func deleteSong(_ song: Song, mergingInto keptID: Int64? = nil) -> Bool {
        // Una canción cargada en un deck se saca antes; si está sonando no se puede eliminar.
        if let deck = mixer.deck(holding: song.id) {
            guard deck.canEject else {
                showToast("No se puede eliminar una canción que está sonando", error: true)
                return false
            }
            deck.eject()
        }
        do {
            if let keptID { try db.mergeSong(id: song.id, into: keptID) } else { try db.deleteSong(id: song.id) }
            // Otra canción puede usar el mismo vídeo: entonces el audio, la onda o la portada siguen haciendo falta.
            let sameVideo = library.songs.filter { $0.id != song.id && $0.ytid == song.ytid }
            // El audio va a la Papelera: la carpeta de música se comparte con la app anterior.
            if !sameVideo.contains(where: { $0.fileURL == song.fileURL }), FileManager.default.fileExists(atPath: song.fileURL.path) {
                do {
                    try FileManager.default.trashItem(at: song.fileURL, resultingItemURL: nil)
                } catch {
                    showToast("La canción se quitó de la biblioteca, pero su archivo no se pudo mover a la Papelera", error: true)
                }
            }
            if sameVideo.isEmpty {
                try? FileManager.default.removeItem(at: Paths.peaks.appendingPathComponent("\(song.ytid).bin"))
                CoverStore.shared.remove(ytid: song.ytid)
            }
            mixer.songDeleted(song.id)
            library.reload()
            return true
        } catch {
            report(error)
            return false
        }
    }

    // MARK: - Canciones repetidas

    /// Grupos de repetidas que siguen en la biblioteca (la búsqueda va un momento por detrás de los cambios).
    var duplicateGroups: [[Song]] {
        duplicates.groups.map { $0.compactMap { library.song($0) } }.filter { $0.count > 1 }
    }

    /// Se queda con una canción y elimina sus repetidas.
    func keepSong(_ kept: Song, removing others: [Song]) {
        if others.contains(where: { song in mixer.deck(holding: song.id).map { !$0.canEject } ?? false }) {
            showToast("No se puede eliminar una canción que está sonando", error: true)
            return
        }
        for song in others { guard deleteSong(song, mergingInto: kept.id) else { return } }
        showToast(others.count == 1 ? "Repetida eliminada" : "\(others.count) repetidas eliminadas")
    }

    // MARK: - Eliminar al salir del deck

    /// Marca o desmarca la canción de un deck para eliminarla de la biblioteca cuando salga de él.
    func toggleDeleteAfterDeck(_ song: Song) {
        if pendingDeletion.contains(song.id) {
            pendingDeletion.remove(song.id)
            showToast("«\(song.name)» ya no se eliminará")
        } else {
            pendingDeletion.insert(song.id)
            showToast("«\(song.name)» se eliminará cuando salga del deck")
        }
    }

    /// Los avisos del mezclador llegan mientras el deck todavía está cambiando: la comprobación se hace
    /// en la siguiente vuelta del hilo principal, cuando la canción ya salió.
    private func schedulePendingDeletions() {
        guard !pendingDeletion.isEmpty, !deletionCheckScheduled else { return }
        deletionCheckScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.deletionCheckScheduled = false
            for id in self.pendingDeletion where self.mixer.deck(holding: id) == nil {
                self.pendingDeletion.remove(id)
                guard let song = self.library.song(id) else { continue }
                self.deleteSong(song)
                if self.library.song(id) == nil { self.showToast("«\(song.name)» eliminada de la biblioteca") }
            }
        }
    }

    func saveMarkers(songID: Int64, start: Double?, end: Double?) {
        do {
            try db.updateMarkers(id: songID, start: start, end: end)
            songChanged(songID)
            closeDetail()
        } catch {
            report(error)
        }
    }

    /// Con "Actualizar portadas automáticamente", busca la portada de la canción cargada si no tiene.
    private func resolveMissingCover(for deck: Deck) {
        guard settings.autoUpdateCovers, let song = deck.song, !CoverStore.shared.hasCover(ytid: song.ytid) else { return }
        Task { @MainActor in
            guard let cover = await CoverResolver.automatic(for: song),
                  CoverStore.shared.save(data: cover.data, ytid: song.ytid, ext: cover.ext) else { return }
            deck.refreshCover()
        }
    }

    /// Abre la biblioteca con la canción seleccionada y a la vista. Si los filtros activos la ocultan, se quitan.
    func revealInLibrary(_ song: Song) {
        guard library.song(song.id) != nil else { return }
        if !library.filtered.contains(where: { $0.id == song.id }) { library.showEverything() }
        libraryReveal = song.id
        panel = .library
    }

    /// Pide el nombre del evento o de la sesión. Dejarlo vacío lo quita.
    func renameSession() {
        prompt(title: sessionName.isEmpty ? "Nombre del evento" : "Cambiar el nombre del evento",
               message: "Por ejemplo, «Cumple de Jane». Se muestra en el panel junto a la cola. Déjalo vacío para quitarlo.",
               placeholder: "Nombre del evento o de la sesión", initial: sessionName, confirm: "Guardar", allowEmpty: true) { [weak self] text in
            self?.sessionName = text.trimmed
        }
    }

    // MARK: - Estilo de los títulos

    /// La biblioteca puede recargarse varias veces seguidas (una tanda de descargas): se revisa una sola vez.
    private func scheduleTitleRefresh() {
        guard !titleRefreshScheduled else { return }
        titleRefreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.titleRefreshScheduled = false
            self.titleStyle.refresh(songs: self.library.songs)
            self.duplicates.refresh(songs: self.library.songs)
        }
    }

    /// Aplica el estilo a los títulos indicados (todos los pendientes si no se indica ninguno).
    func fixTitles(_ ids: [Int64]? = nil) {
        let chosen = titleStyle.issues.filter { ids?.contains($0.id) ?? true }
        guard !chosen.isEmpty else { return }
        do {
            for issue in chosen { try db.renameSong(id: issue.id, name: issue.proposed) }
        } catch {
            report(error)
        }
        library.reload()
        var renamed: [Song] = []
        for issue in chosen {
            guard let song = library.song(issue.id) else { continue }
            mixer.songUpdated(song)
            renamed.append(song)
        }
        showToast(renamed.count == 1 ? "Título corregido" : "\(renamed.count) títulos corregidos")
        // Las etiquetas del archivo se reescriben después, una a una; no mientras la canción está en un deck.
        let loaded = Set(audio.decks.compactMap { $0.song?.id })
        Task { for song in renamed where !loaded.contains(song.id) { await Tools.writeID3(song) } }
    }

    // MARK: - Música continua

    /// Saca las automáticas que se salen de sus fechas y repone el hueco.
    private func applyCalendar() {
        mixer.removeDisallowedAuto()
        scheduleRefill()
    }

    /// Revisa en la siguiente vuelta del hilo principal si hay que rellenar la cola. Se pide desde
    /// varios avisos del mezclador (incluido el cambio de la propia cola), así que se agrupan.
    private func scheduleRefill() {
        guard continuous.enabled, !refillScheduled else { return }
        refillScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refillScheduled = false
            self.refillQueue()
        }
    }

    /// Con la música continua activa, mantiene al final de la cola las canciones automáticas que piden los Ajustes:
    /// repone las que van sonando o se quitan, y recorta si el número bajó.
    /// Sin nada sonando no añade: así no rellena al abrir la app ni tras una nueva sesión.
    private func refillQueue() {
        guard continuous.enabled, !Self.isTestRun else { return }
        mixer.removeDisallowedAuto()
        let missing = settings.continuousAhead - mixer.autoCount
        if missing < 0 { mixer.removeAuto(keeping: settings.continuousAhead) }
        guard missing > 0, mixer.isAnySounding else { return }
        mixer.add(pickForAmbience(count: missing), mode: .append, auto: true)
    }

    /// Guarda el tempo marcado a mano en «Marcar tempo». Queda fijo frente a los análisis automáticos.
    func saveManualBPM(_ id: Int64, bpm: Double) {
        do {
            try db.saveManualBPM(id: id, bpm: bpm)
            library.patch(id) {
                $0.bpm = bpm
                $0.bpmManual = true
            }
            if let updated = library.song(id) { mixer.songUpdated(updated) }
            showToast("Tempo guardado: \(Int(bpm.rounded())) BPM")
        } catch {
            report(error)
        }
    }

    /// Canciones por tanda de cada etiqueta en un ambiente.
    func weights(of ambience: Ambience) -> [Int64: Int] {
        var result: [Int64: Int] = [:]
        for tag in library.assignableTags { result[tag.id] = ambience.weight(for: tag.id, excluded: settings.excludedTagIDs) }
        return result
    }

    /// Si una canción puede sonar en un ambiente «solo estas etiquetas»: todas sus etiquetas tienen canciones
    /// por tanda (la automática de «agregado reciente» no cuenta). En los demás ambientes vale cualquiera.
    func fits(_ song: Song, exclusive: Bool, weights: [Int64: Int]) -> Bool {
        guard exclusive else { return true }
        return song.tags.allSatisfy { tag in weights[tag.id].map { $0 > 0 } ?? true }
    }

    /// Elige las siguientes `count` canciones del ambiente activo, sin lo que está en los decks o en la cola.
    /// Van de una en una porque el calendario depende de la hora a la que sonará cada una.
    private func pickForAmbience(count: Int) -> [Song] {
        let ambience = continuous.active
        let weights = weights(of: ambience)
        let inUse = Set(audio.decks.compactMap { $0.song?.id }).union(mixer.queue.map(\.song.id))
        var eligible = library.songs.filter {
            !inUse.contains($0.id) && !ambience.excludes($0.id) && !library.missingFiles.contains($0.id) && fits($0, exclusive: ambience.exclusive, weights: weights)
        }.shuffled()

        // La primera tanda sigue con la etiqueta de lo que suena, si esa etiqueta tiene peso.
        let current = mixer.soundingDeck?.song
        let startTag = current?.tags.map(\.id).first { (weights[$0] ?? 0) > 0 }
        var previous = mixer.queue.last?.song ?? mixer.upNextDeck?.song ?? current
        var start = mixer.queueEnd

        // Primero lo que no ha sonado en la sesión; si no alcanza, se permite repetir empezando por lo más antiguo.
        var position: [Int64: Int] = [:]
        for (index, play) in sessionPlays.enumerated() { position[play.songID] = index }
        var picked: [Song] = []
        while picked.count < count {
            let allowed = eligible.filter { calendar.allows($0.id, at: start) }
            let artists = Set(previous?.artists.map(\.id) ?? [])
            var next = ContinuousMix.pick(count: 1, from: allowed.filter { position[$0.id] == nil }, sizes: weights,
                                          run: &continuous.run, startTag: startTag, lastArtists: artists)
            if next.isEmpty {
                let replay = allowed.filter { position[$0.id] != nil }.sorted { (position[$0.id] ?? 0) < (position[$1.id] ?? 0) }
                next = ContinuousMix.pick(count: 1, from: replay, sizes: weights, run: &continuous.run, startTag: startTag,
                                          lastArtists: artists, preferLeastPlayed: false)
            }
            guard let song = next.first else { break }
            picked.append(song)
            eligible.removeAll { $0.id == song.id }
            previous = song
            start.addTimeInterval(SetBuilder.playSeconds(song))
        }
        return picked
    }

    /// Autosesión (en el código, «automix»): tras confirmar, empieza una sesión nueva con el ambiente elegido. Corta lo que suene, vacía
    /// decks y cola, reinicia el resumen de la sesión, enciende la música continua y pone a sonar la primera tanda.
    func automix(_ ambienceID: String) {
        guard let ambience = continuous.ambiences.first(where: { $0.id == ambienceID }) else { return }
        // Se comprueba antes de preguntar: no tiene sentido vaciar todo si el ambiente no puede poner nada.
        let weights = weights(of: ambience)
        let hasSongs = library.songs.contains { song in
            !ambience.excludes(song.id) && calendar.allows(song.id) && !library.missingFiles.contains(song.id) && song.tags.contains { (weights[$0.id] ?? 0) > 0 }
                && fits(song, exclusive: ambience.exclusive, weights: weights)
        }
        guard hasSongs else {
            showToast("El ambiente «\(ambience.name)» no tiene canciones disponibles", error: true)
            return
        }
        confirm(title: "¿Empezar Autosesión con «\(ambience.name)»?",
                message: "Se corta la música, se vacían los dos decks y la cola, y el resumen de la sesión vuelve a cero. No se puede deshacer. Después la música empieza sola y la cola se va rellenando.",
                confirm: "Empezar Autosesión", destructive: true) { [weak self] in
            guard let self else { return }
            self.audio.preview.stop()
            self.mixer.reset()
            self.autoStop.restart()
            self.sessionPlays = []
            self.sessionStart = nil
            self.sessionName = ""
            self.continuous.activeID = ambienceID
            if !self.continuous.enabled { self.continuous.enabled = true }
            self.continuous.run = ContinuousMix.Run()
            // Dos van directas a los decks; el resto queda en la cola como automáticas.
            let songs = self.pickForAmbience(count: self.settings.continuousAhead + 2)
            guard !songs.isEmpty else {
                self.showToast("El ambiente «\(ambience.name)» no tiene canciones disponibles", error: true)
                return
            }
            self.mixer.playNow(songs, auto: true)
            self.showToast("Autosesión: ambiente «\(ambience.name)»")
            self.closePanelAfterAdding()
        }
    }

    // MARK: - Historial

    private func recordHistory(_ song: Song) {
        // La canción pudo eliminarse mientras estaba en el deck.
        guard library.song(song.id) != nil else { return }
        sessionPlays.append(SessionPlay(songID: song.id, at: Date()))
        do {
            try db.addHistory(songID: song.id, limit: settings.historyLimit)
        } catch {
            report(error)
        }
        if panel == .history { reloadHistory() }
    }

    /// Nueva sesión: tras confirmar, vacía decks y cola y pone en cero el resumen de la sesión.
    /// El historial, las playlists y los ajustes no se tocan. Con `songs`, la sesión nueva empieza
    /// con esas canciones cargadas (las dos primeras en los decks), sin arrancar la música.
    func newSession(with songs: [Song] = []) {
        let loads = songs.isEmpty ? "" : " Después se cargan las \(songs.count) canciones elegidas."
        confirm(title: "¿Empezar una nueva sesión?",
                message: "Se corta la música, se vacían los dos decks y la cola, y el resumen de la sesión vuelve a cero. No se puede deshacer." + loads,
                confirm: "Nueva sesión", destructive: true) { [weak self] in
            guard let self else { return }
            self.audio.preview.stop()
            self.mixer.reset()
            self.autoStop.restart()
            self.continuous.run = ContinuousMix.Run()
            self.sessionPlays = []
            self.sessionStart = nil
            self.sessionName = ""
            if songs.isEmpty {
                self.showToast("Nueva sesión")
            } else {
                self.mixer.add(songs, mode: .append)
                let seconds = songs.reduce(0.0) { $0 + SetBuilder.playSeconds($1) }
                self.showToast("Nueva sesión con \(songs.count) canciones, \(SetBuilder.describe(seconds: seconds))")
                self.closePanelAfterAdding()
            }
        }
    }

    func reloadHistory() {
        do {
            try db.trimHistory(limit: settings.historyLimit)
            history = try db.loadHistory().compactMap { row in
                library.song(row.songID).map { HistoryEntry(id: row.id, song: $0, playedAt: row.playedAt) }
            }
        } catch {
            report(error)
        }
    }

    // MARK: - Playlists

    func reloadPlaylists() {
        do {
            playlists = try db.loadPlaylists()
        } catch {
            report(error)
        }
    }

    static func defaultPlaylistName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return "Playlist \(f.string(from: Date()))"
    }

    /// Pide nombre para guardar la sesión como playlist. Con la casilla marcada guarda la sesión completa
    /// (lo que ya sonó, lo de los decks y la cola); desmarcada, solo la cola de reproducción.
    func promptSaveSession() {
        let check = DialogCheck(label: "Guardar sesión completa",
                                offNote: "Solo se guardarán las canciones de la cola de reproducción.", isOn: true)
        dialog = AppDialog(title: "Guardar playlist", message: "Si ya existe una playlist con ese nombre, se reemplaza su contenido.",
                           placeholder: "Nombre", initialText: AppModel.defaultPlaylistName(), check: check,
                           actions: [.init(title: "Guardar", primary: true) { [weak self] name in
                               guard let self else { return }
                               let queue = self.mixer.queue.map(\.song.id)
                               _ = self.savePlaylist(name: name, songIDs: check.isOn ? self.sessionSongIDs() : queue, message: "Playlist guardada")
                           }])
    }

    /// Canciones de la sesión en orden: las que ya sonaron, las de los decks y la cola, sin repetir.
    func sessionSongIDs() -> [Int64] {
        // En los decks, primero la que está saliendo y después la que suena o espera.
        let order: [Deck.Status: Int] = [.fading: 0, .playing: 1, .paused: 2, .ready: 3, .loading: 4]
        let decks = [mixer.deckA, mixer.deckB]
            .filter { $0.song != nil && $0.status != .empty }
            .sorted { (order[$0.status] ?? 9) < (order[$1.status] ?? 9) }
            .compactMap { $0.song?.id }
        let all = sessionPlays.map(\.songID) + decks + mixer.queue.map(\.song.id)
        var seen = Set<Int64>()
        return all.filter { library.song($0) != nil && seen.insert($0).inserted }
    }

    func savePlaylist(name: String, songIDs: [Int64], message: String) -> Bool {
        do {
            try db.savePlaylist(name: name, songIDs: songIDs)
            reloadPlaylists()
            showToast(message)
            return true
        } catch {
            report(error)
            return false
        }
    }

    func addToPlaylist(_ playlist: Playlist, songIDs: [Int64]) {
        do {
            try db.addToPlaylist(id: playlist.id, songIDs: songIDs)
            reloadPlaylists()
            showToast(songIDs.count == 1 ? "Canción agregada a la playlist" : "\(songIDs.count) canciones agregadas a la playlist")
        } catch {
            report(error)
        }
    }

    func loadPlaylist(_ playlist: Playlist, replace: Bool) {
        let ids: [Int64]
        do {
            ids = try db.playlistSongIDs(id: playlist.id)
        } catch {
            report(error)
            return
        }
        let songs = ids.compactMap { library.song($0) }
        if replace { mixer.replaceQueue(with: songs) } else { mixer.add(songs, mode: .append) }
        showToast("Playlist \"\(playlist.name)\" cargada (\(songs.count) canciones)")
        panel = nil
    }

    /// Corta lo que suena, vacía decks y cola, y empieza a reproducir la playlist desde su primera canción.
    func playPlaylistNow(_ playlist: Playlist) {
        let ids: [Int64]
        do {
            ids = try db.playlistSongIDs(id: playlist.id)
        } catch {
            report(error)
            return
        }
        let songs = ids.compactMap { library.song($0) }.filter { !library.missingFiles.contains($0.id) }
        guard !songs.isEmpty else {
            showToast("La playlist no tiene canciones que se puedan reproducir", error: true)
            return
        }
        mixer.playNow(songs)
        showToast("Reproduciendo «\(playlist.name)» (\(songs.count) canciones)")
        panel = nil
    }

    // MARK: - Ajustes

    /// Los ajustes se aplican en el momento en que cambian; no hay botón de guardar.
    private func applySettings() {
        audio.applyDevices()
        audio.applyBaseSpeed()
        audio.applyLevels()
        scheduleRefill()
        if library.deselectedTags.isSuperset(of: settings.excludedTagIDs) == false { library.excludedTagsChanged() }
    }

    /// Archivos de audio soltados desde Finder: se abren uno a uno en "Agregar MP3".
    func importDropped(_ urls: [URL]) -> Bool {
        // Una canción compartida desde otra app de Salsamanía.
        if let shared = urls.first(where: { $0.pathExtension.lowercased() == SharedSong.fileExtension }) {
            openSharedSong(shared)
            return true
        }
        // Una tarjeta de canción: una imagen con el QR de la ficha.
        for url in urls where ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(url.pathExtension.lowercased()) {
            if let image = NSImage(contentsOf: url), openSharedImage(image) { return true }
        }
        let audio = urls.filter { ["mp3", "m4a", "wav", "aif", "aiff", "flac"].contains($0.pathExtension.lowercased()) }
        guard !audio.isEmpty else { return false }
        pendingImports.append(contentsOf: audio)
        panel = .addMP3
        return true
    }

    // MARK: - Teclas multimedia y Now Playing

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.mixer.play(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.mixer.pause(); return .success }
        center.stopCommand.addTarget { [weak self] _ in self?.mixer.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.mixer.togglePlayPause(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.mixer.next(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.mixer.restartCurrent(); return .success }
    }

    func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        let deck = mixer.soundingDeck ?? mixer.activeDeck
        guard let deck, let song = deck.song else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artistsJoined,
            MPMediaItemPropertyAlbumTitle: "Salsamanía",
            MPMediaItemPropertyPlaybackDuration: deck.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: deck.position,
            MPNowPlayingInfoPropertyPlaybackRate: deck.status.isSounding ? deck.rate : 0,
        ]
        if let cover = deck.cover {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }
        center.nowPlayingInfo = info
        center.playbackState = deck.status.isSounding ? .playing : .paused
    }

    // MARK: - Suspensión y bloqueo

    private func observePower() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.recording.willSleep()
            self?.rememberSounding()
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.resumeAfterInterruption() }
    }

    private func rememberSounding() {
        decksBeforeSleep = audio.decks.filter { $0.status.isSounding }
        decksBeforeSleep.forEach { $0.pause() }
    }

    private func resumeAfterInterruption() {
        let decks = decksBeforeSleep
        decksBeforeSleep = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.audio.applyDevices()
            decks.forEach { $0.play() }
        }
    }
}
