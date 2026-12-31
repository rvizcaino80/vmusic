import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// Grabación de la sesión en video: pide el nombre, prepara la ventana, cuenta 3 segundos, graba y guarda.
/// Nada de esto sale en el video: el botón está en la barra de título, que queda fuera de la imagen, y el tiempo
/// y «Detener» están además en la barra de menús del Mac. Todo se usa desde el hilo principal.
@Observable
final class RecordingController: NSObject, NSMenuDelegate {
    enum Phase { case idle, preparing, recording, saving }

    enum StopReason {
        case user, autoStop, musicEnded, lowSpace, sleep
        case failure(Error)

        /// Lo que hay que contarle al usuario además de que el video está guardado.
        var note: String? {
            switch self {
            case .user: return nil
            case .autoStop: return "Paró sola al cumplirse el tiempo."
            case .musicEnded: return "Paró sola al terminar la música."
            case .lowSpace: return "Paró porque el disco se está llenando."
            case .sleep: return "Paró porque el Mac entró en reposo."
            case .failure(let error): return "Paró por un problema: \(error.localizedDescription)."
            }
        }
    }

    private(set) var phase: Phase = .idle
    /// Número de la cuenta regresiva a la vista (nil si no hay).
    private(set) var countdown: Int?
    private(set) var seconds = 0
    /// Otra ventana tapa del todo a Salsamanía.
    private(set) var isCovered = false

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var recorder: SessionRecorder?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var saved: SavedWindow?
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var coveredTicks = 0
    @ObservationIgnored private var lastSongEnded: Double?
    /// Cuándo se abrió el menú de la barra de menús: el video se corta ahí, no cuando se elige «Detener».
    @ObservationIgnored private var menuOpened: Double?
    /// Lo que va sonando, para los capítulos y las letras.
    @ObservationIgnored private var tracker: SessionTimeline.Tracker?
    @ObservationIgnored private var backedUp = 0
    @ObservationIgnored private var keepsAutopause = false

    private static let folderKey = "recording.folder"
    /// Archivo a medio grabar: si sigue anotado al abrir la app, se cerró de golpe.
    private static let openKey = "recording.open"
    /// Lo que se deja tras el último sonido cuando la grabación para sola.
    private static let tail = 1.5

    private struct SavedWindow {
        let frame: NSRect
        let style: NSWindow.StyleMask
        let movable: Bool
        let fullScreen: Bool
    }

    var isBusy: Bool { phase != .idle }

    var folder: URL {
        if let path = UserDefaults.standard.string(forKey: Self.folderKey), !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Salsamania", isDirectory: true)
    }

    // MARK: - Ventana

    /// Pone el botón en la barra de título y avisa si la última grabación se quedó a medias.
    func install(window: NSWindow) {
        self.window = window
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        let host = NSHostingView(rootView: RecordingTitleButton(recording: self))
        host.frame.size = host.fittingSize
        accessory.view = host
        window.addTitlebarAccessoryViewController(accessory)

        if let path = UserDefaults.standard.string(forKey: Self.openKey) {
            UserDefaults.standard.removeObject(forKey: Self.openKey)
            let file = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path), let cache = model?.lyrics.cache else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                var exports: SessionExports?
                if let timeline = TimelineBackup.load(video: file) {
                    exports = await Task.detached { await SessionExports.write(timeline, video: file, seconds: nil, cache: cache) }.value
                }
                TimelineBackup.clear()
                self?.present(title: "La última grabación se interrumpió",
                              message: "Salsamanía se cerró mientras grababa «\(file.lastPathComponent)». El video quedó guardado hasta unos 15 segundos antes.", file: file, exports: exports)
            }
        }
    }

    // MARK: - Empezar

    /// Botón, menú y atajo: pregunta y empieza o, si ya se está grabando, detiene y guarda.
    func toggle() {
        switch phase {
        case .idle: ask()
        case .preparing: cancelCountdown()
        case .recording: stop(.user)
        case .saving: break
        }
    }

    private func ask(name: String? = nil) {
        guard let model, model.dialog == nil else { return }
        guard model.unsaved == nil else { return model.showToast("Guarda o descarta los cambios del panel antes de grabar", error: true) }
        guard model.mixer.isAnySounding || model.mixer.canPlay else {
            return model.showToast("Carga al menos una canción antes de grabar", error: true)
        }
        let free = Self.freeSpace(folder)
        let space = free.map { "Hay espacio para unas \(RecordingLogic.describe(space: $0))." } ?? ""
        let music = "La canción vuelve al comienzo y arranca sola al terminar la cuenta de 3."
        let place = NSString(string: folder.path).abbreviatingWithTildeInPath
        let initial = name ?? RecordingLogic.defaultName(session: model.sessionName, date: Date())
        model.dialog = AppDialog(title: "Grabar video", message: "\(music) Se guarda en \(place). \(space)", placeholder: "Nombre del video", initialText: initial, actions: [
            .init(title: "Grabar", primary: true) { [weak self] in self?.start(name: $0) },
            .init(title: "Elegir otra carpeta…") { [weak self] in self?.chooseFolder(name: $0) },
        ])
    }

    private func chooseFolder(name: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Guardar aquí"
        panel.directoryURL = FileManager.default.fileExists(atPath: folder.path) ? folder : folder.deletingLastPathComponent()
        if panel.runModal() == .OK, let chosen = panel.url { UserDefaults.standard.set(chosen.path, forKey: Self.folderKey) }
        ask(name: name)
    }

    static func freeSpace(_ folder: URL) -> Int64? {
        // La carpeta puede no existir todavía: se pregunta por la primera que exista hacia arriba.
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place.deleteLastPathComponent() }
        let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // En discos externos la primera cifra puede venir en cero.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map { Int64($0) }
    }

    private func start(name: String) {
        let folder = folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return present(title: "No se puede guardar ahí", message: "No se pudo crear la carpeta \(folder.path): \(error.localizedDescription)")
        }
        start(file: RecordingLogic.fileURL(folder: folder, name: name, exists: SessionExports.exists))
    }

    func start(file: URL) {
        guard phase == .idle, let model, let window else { return }
        let folder = file.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            return present(title: "No se puede guardar ahí", message: "Salsamanía no puede escribir en \(folder.path). Elige otra carpeta.")
        }
        if let free = Self.freeSpace(folder), free < RecordingLogic.minFreeToStart {
            return present(title: "Falta espacio en el disco",
                           message: "Una hora de video ocupa unos 3,7 GB y quedan \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)). Libera espacio o elige otro disco.")
        }
        phase = .preparing
        cancelled = false
        keepsAutopause = false
        url = file
        // La grabación empieza con la ventana principal a la vista.
        model.panel = nil
        model.coverSong = nil
        model.shareCard = nil
        model.tapTempoSongID = nil
        window.makeFirstResponder(nil)
        #if DEBUG
        // -testLevels YES: anota el nivel de lo que sale del motor desde que se confirma hasta que empieza el video.
        if UserDefaults.standard.bool(forKey: "testLevels") { model.audio.startRecording { Self.logLevel($0, $1) } }
        #endif
        rewind(model)
        AudioLog.write(String(format: "Grabación: confirmada en %.3f", CACurrentMediaTime()))
        Task { @MainActor in
            do {
                try await prepare(window: window, file: file, model: model)
            } catch {
                await abandon()
                explain(error)
            }
        }
    }

    /// Silencio y la canción en su comienzo, para que el video empiece con ella.
    private func rewind(_ model: AppModel) {
        // La pausa automática se quitaría al arrancar: si la música estaba en marcha, sigue como el usuario la dejó.
        keepsAutopause = keepsAutopause || (model.mixer.isAnySounding && model.mixer.autopause)
        model.mixer.rewind()
        model.audio.preview.stop()
        model.audio.effects.stop()
        // El apagado por tiempo vuelve a esperar a que suene la música.
        model.autoStop.restart()
    }

    private struct Cancelled: Error {}

    @MainActor
    private func prepare(window: NSWindow, file: URL, model: AppModel) async throws {
        let (titleBar, content) = try await fit(window)
        let recorder = try SessionRecorder(url: file)
        self.recorder = recorder
        recorder.onFailure = { [weak self] error in self?.stop(.failure(error)) }
        try await recorder.prepare(window: window, titleBar: titleBar, content: content)
        for number in [3, 2, 1] {
            countdown = number
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(100))
                if cancelled { throw Cancelled() }
            }
        }
        countdown = nil
        // Un respiro para que la cuenta ya no esté en pantalla cuando empiece el video.
        try await Task.sleep(for: .milliseconds(400))
        if cancelled { throw Cancelled() }

        // Por si algo volvió a sonar durante la cuenta.
        if model.mixer.isAnySounding { rewind(model) }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "testLevels") { model.audio.stopRecording() }
        #endif
        model.audio.startRecording { [weak recorder] in recorder?.audio($0, $1) }
        try recorder.begin(at: CACurrentMediaTime() + 0.2)
        UserDefaults.standard.set(file.path, forKey: Self.openKey)
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "Grabación de video")
        lastSongEnded = nil
        menuOpened = nil
        tracker = SessionTimeline.Tracker()
        backedUp = 0
        coveredTicks = 0
        seconds = 0
        phase = .recording
        showStatusItem()
        startTimer()
        AudioLog.write("Grabación: empieza \(file.lastPathComponent) · ventana \(Int(content.width))×\(Int(content.height))")
        // El video empieza a los 0,2 s: primero se ve la canción en su comienzo y enseguida arranca, sin perder el primer golpe.
        try? await Task.sleep(for: .milliseconds(400))
        guard phase == .recording, !model.mixer.isAnySounding else { return }
        model.mixer.play()
        if keepsAutopause { model.mixer.autopause = true }
    }

    func cancelCountdown() { if phase == .preparing { cancelled = true } }

    @MainActor
    private func abandon() async {
        model?.audio.stopRecording()
        await recorder?.cancel()
        recorder = nil
        countdown = nil
        await restoreWindow()
        phase = .idle
        let deck = model?.mixer.activeDeck
        AudioLog.write("Grabación: no empezó · deck \(deck?.name ?? "–") \(deck.map { "\($0.status)" } ?? "vacío") en \(String(format: "%.2f", deck?.position ?? 0)) s")
    }

    private func explain(_ error: Error) {
        if error is Cancelled { return }
        if case SessionRecorder.Failure.noPermission = error {
            let actions: [AppDialog.Action] = [.init(title: "Abrir Ajustes del Sistema", primary: true) { _ in
                CGRequestScreenCaptureAccess()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
            }]
            show(AppDialog(title: "Falta un permiso de macOS",
                           message: "Para grabar su propia ventana, esta versión de macOS pide el permiso «Grabación de pantalla». Actívalo para Salsamanía en Privacidad y seguridad y vuelve a abrir la app. Desde macOS 14.4 no hace falta.",
                           actions: actions))
            return
        }
        present(title: "No se pudo grabar", message: error.localizedDescription)
    }

    #if DEBUG
    private static func logLevel(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        guard let data = buffer.floatChannelData?[0] else { return }
        let peak = (0..<Int(buffer.frameLength)).reduce(Float(0)) { max($0, abs(data[$1])) }
        FileHandle.standardError.write(Data(String(format: "nivel %.3f %.5f\n", AVAudioTime.seconds(forHostTime: when.hostTime), peak).utf8))
    }

    /// Fotos de la ventana entera para las pruebas: con el diálogo, en la cuenta y grabando.
    func testLook(_ base: String) {
        ask()
        shoot(base + "-dialogo.png", after: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.model?.dialog = nil
            self?.start(file: URL(fileURLWithPath: base + ".mp4"))
        }
        shoot(base + "-cuenta.png", after: 5)
        shoot(base + "-grabando.png", after: 10)
        // Detener por la barra de menús, como lo haría el usuario.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.stopFromMenu() }
        shoot(base + "-aviso.png", after: 22)
    }

    func testResize(width: CGFloat) {
        guard let window else { return }
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.minY, width: width, height: window.frame.height), display: true)
    }

    func shoot(_ path: String, after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let number = self?.window?.windowNumber else { return }
            Task {
                guard #available(macOS 14.4, *), let own = try? await SCShareableContent.currentProcess,
                      let target = own.windows.first(where: { Int($0.windowID) == number }) else { return }
                let config = SCStreamConfiguration()
                config.width = Int(target.frame.width)
                config.height = Int(target.frame.height)
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config) else { return }
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
    }
    #endif

    // MARK: - Tamaño de la ventana

    private struct SmallScreen: LocalizedError {
        var errorDescription: String? { "La pantalla es demasiado pequeña para la ventana en 16:9. En Ajustes del Sistema > Pantallas, elige «Más espacio», u oculta el Dock." }
    }

    /// Lleva la ventana al mayor 16:9 que quepa y no deja que cambie de tamaño, se minimice ni se cierre.
    @MainActor
    private func fit(_ window: NSWindow) async throws -> (titleBar: CGFloat, content: CGSize) {
        let fullScreen = window.styleMask.contains(.fullScreen)
        if fullScreen { await toggleFullScreen(window, on: false) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        saved = SavedWindow(frame: window.frame, style: window.styleMask, movable: window.isMovable, fullScreen: fullScreen)
        let titleBar = window.frame.height - window.contentLayoutRect.height
        guard let area = (window.screen ?? NSScreen.main)?.visibleFrame,
              let content = RecordingLogic.contentSize(available: area.size, titleBar: titleBar) else { throw SmallScreen() }
        window.styleMask.subtract([.resizable, .miniaturizable, .closable])
        window.isMovable = false
        let frame = RecordingLogic.windowFrame(content: content, titleBar: titleBar, in: area)
        window.setFrame(frame, display: true, animate: false)
        try await Task.sleep(for: .milliseconds(300))
        guard abs(window.frame.width - content.width) < 1, abs(window.contentLayoutRect.height - content.height) < 1 else { throw SmallScreen() }
        observe(window, size: frame.size)
        return (titleBar, content)
    }

    private func observe(_ window: NSWindow, size: NSSize) {
        let center = NotificationCenter.default
        observers = [
            // Un cambio de pantalla puede encoger la ventana: se devuelve a su tamaño para no deformar el video.
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak window] _ in
                guard let window, window.frame.size != size else { return }
                window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            },
            // Oculta (⌘H) no se puede grabar.
            center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { _ in NSApp.unhideWithoutActivation() },
        ]
    }

    @MainActor
    private func restoreWindow() async {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window, let saved else { return }
        self.saved = nil
        window.styleMask = saved.style
        window.isMovable = saved.movable
        window.setFrame(saved.frame, display: true, animate: false)
        if saved.fullScreen { await toggleFullScreen(window, on: true) }
    }

    @MainActor
    private func toggleFullScreen(_ window: NSWindow, on: Bool) async {
        window.toggleFullScreen(nil)
        // La animación del sistema tarda alrededor de un segundo.
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(100))
            if window.styleMask.contains(.fullScreen) == on { break }
        }
        try? await Task.sleep(for: .milliseconds(800))
    }

    // MARK: - Mientras graba

    private func startTimer() {
        let new = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(new, forMode: .common)
        timer = new
    }

    /// Anota qué suena en cada deck. Lo llama el reloj del audio, unas 30 veces por segundo.
    func trackDecks() {
        guard tracker != nil, let model, let time = recorder?.soundTime(at: CACurrentMediaTime()) else { return }
        for (index, deck) in model.audio.decks.enumerated() {
            let track = deck.song.map { SessionTimeline.Track(id: $0.id, title: $0.name, artists: $0.artistsJoined, file: $0.fileURL.path) }
            tracker?.observe(deck: index, time: time, track: track, position: deck.position, rate: deck.rate, sounding: deck.status.isSounding)
        }
        if let url, let tracker, Int(time) >= backedUp + 5 {
            backedUp = Int(time)
            TimelineBackup.save(tracker.timeline, video: url)
            #if DEBUG
            // Para comparar después lo anotado con el sonido del video.
            if UserDefaults.standard.bool(forKey: "testKeepTimeline") {
                try? JSONEncoder().encode(tracker.timeline).write(to: url.deletingPathExtension().appendingPathExtension("json"))
            }
            #endif
        }
    }

    private func tick() {
        guard phase == .recording, let recorder else { return }
        let now = Int(recorder.elapsed)
        let covered = window?.occlusionState.contains(.visible) == false
        if covered != isCovered { isCovered = covered }
        if covered { coveredTicks += 1 }
        if now != seconds {
            seconds = now
            if now % 10 == 0, let url, let free = Self.freeSpace(url.deletingLastPathComponent()), free < RecordingLogic.minFreeToContinue {
                return stop(.lowSpace)
            }
        }
        updateStatusItem()
        checkMusicEnded()
    }

    /// Terminó una canción (de forma natural o al saltar a la siguiente).
    func songEnded() { lastSongEnded = CACurrentMediaTime() }

    private func checkMusicEnded() {
        guard let model, let ended = lastSongEnded else { return }
        let since = CACurrentMediaTime() - ended
        // Se espera a que la cola y la música continua hayan tenido ocasión de poner otra.
        guard since >= 1, RecordingLogic.musicEnded(sounding: model.mixer.isAnySounding, decksEmpty: model.audio.decks.allSatisfy { $0.status == .empty },
                                                    queueEmpty: model.mixer.queue.isEmpty, sinceLastSongEnded: since) else { return }
        stop(.musicEnded, at: ended + Self.tail)
    }

    /// El apagado por tiempo paró la música.
    func autoStopFinished() { if phase == .recording { stop(.autoStop, at: CACurrentMediaTime() + Self.tail) } }

    func willSleep() { stop(.sleep) }

    // MARK: - Terminar

    /// `host` es la hora en que termina el video; sin ella, justo antes de la acción del usuario.
    func stop(_ reason: StopReason, at host: Double? = nil) {
        if phase == .preparing { return cancelCountdown() }
        guard phase == .recording, let recorder, let url else { return }
        phase = .saving
        timer?.invalidate()
        timer = nil
        let end = host ?? (menuOpened ?? CACurrentMediaTime()) - 0.3
        Task { @MainActor in
            // El sonido y la imagen de ese instante tardan un poco en llegar.
            let wait = end + 0.4 - CACurrentMediaTime()
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            var problem: Error?
            var summary: SessionRecorder.Summary?
            do { summary = try await recorder.finish(at: end) } catch { problem = error }
            model?.audio.stopRecording()
            self.recorder = nil
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            hideStatusItem()
            isCovered = false
            if let summary {
                AudioLog.write("Grabación: guardada \(url.lastPathComponent) · \(String(format: "%.1f", summary.seconds)) s · \(summary.frames) cuadros, \(summary.repeated) repetidos"
                    + " · \(summary.captured) capturados · huecos de audio \(summary.gaps) (\(String(format: "%.2f", summary.silence)) s) · reloj corregido \(String(format: "%.0f", summary.drift * 1000)) ms · ventana tapada \(coveredTicks / 2) s")
            } else if let problem {
                AudioLog.write("Grabación: error al guardar \(url.lastPathComponent) · \(problem.localizedDescription)")
            }
            await restoreWindow()
            var exports: SessionExports?
            if let timeline = tracker?.timeline, let cache = model?.lyrics.cache, FileManager.default.fileExists(atPath: url.path) {
                exports = await Task.detached { [summary] in await SessionExports.write(timeline, video: url, seconds: summary?.seconds, cache: cache) }.value
            }
            UserDefaults.standard.removeObject(forKey: Self.openKey)
            TimelineBackup.clear()
            tracker = nil
            phase = .idle
            report(reason, url: url, summary: summary, problem: problem, exports: exports)
        }
    }

    /// Guarda antes de que la app se cierre. Bloquea el hilo principal hasta tener el archivo cerrado: durante el cierre no
    /// siempre se atienden las tareas pendientes de ese hilo.
    func finishBeforeQuitting() {
        guard phase != .idle else { return }
        let timeline = tracker?.timeline, cache = model?.lyrics.cache, url = url
        let export: @Sendable (Double?) async -> Void = { seconds in
            guard let timeline, let cache, let url, FileManager.default.fileExists(atPath: url.path) else { return }
            _ = await SessionExports.write(timeline, video: url, seconds: seconds, cache: cache)
        }
        switch phase {
        case .idle: return
        case .preparing:
            if let recorder { Self.wait { await recorder.cancel() } }
        case .recording:
            phase = .saving
            timer?.invalidate()
            let end = (menuOpened ?? CACurrentMediaTime()) - 0.3
            if let recorder { Self.wait {
                // El sonido y la imagen de ese instante tardan un poco en llegar.
                try? await Task.sleep(for: .milliseconds(150))
                let summary = try? await recorder.finish(at: end)
                await export(summary?.seconds)
            } }
        case .saving:
            recorder?.waitUntilClosed()
            // Pueden haber quedado a medias los capítulos y las letras: se escriben otra vez.
            Self.wait { await export(nil) }
        }
        TimelineBackup.clear()
        UserDefaults.standard.removeObject(forKey: Self.openKey)
        // El tamaño de grabar no es el que el usuario había dejado.
        if let window, let saved { window.setFrame(saved.frame, display: false) }
    }

    private static func wait(for work: @escaping @Sendable () async -> Void) {
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await work()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 25)
    }

    private func report(_ reason: StopReason, url: URL, summary: SessionRecorder.Summary?, problem: Error?, exports: SessionExports?) {
        let exists = FileManager.default.fileExists(atPath: url.path)
        if let problem {
            present(title: "Hubo un problema al guardar el video",
                    message: problem.localizedDescription + (exists ? ". El archivo puede verse hasta unos segundos antes del fallo." : "."), file: exists ? url : nil, exports: exports)
            return
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let facts = [RecordingLogic.clock(Int(summary?.seconds ?? 0)), size].compactMap { $0 }.joined(separator: ", ")
        present(title: "Video guardado", message: ["«\(url.lastPathComponent)»: \(facts).", reason.note].compactMap { $0 }.joined(separator: " "), file: url, exports: exports)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    // MARK: - Avisos

    private func present(title: String, message: String, file: URL? = nil, exports: SessionExports? = nil) {
        var actions: [AppDialog.Action] = file.map { file in
            [.init(title: "Mostrar en Finder", primary: true) { _ in NSWorkspace.shared.activateFileViewerSelecting([file]) }]
        } ?? []
        if let exports, !exports.chapterText.isEmpty {
            actions.append(.init(title: "Copiar capítulos") { [weak self] _ in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(exports.chapterText, forType: .string)
                self?.model?.showToast("Capítulos copiados")
                // El aviso sigue a la vista, para poder ir después al video.
                self?.present(title: title, message: message, file: file, exports: exports)
            })
        }
        let text = [message, exports?.note.nilIfEmpty].compactMap { $0 }.joined(separator: " ")
        show(AppDialog(title: title, message: text, actions: actions, cancelTitle: "Cerrar"))
    }

    /// Si hay otro diálogo a la vista, espera a que se cierre.
    private func show(_ dialog: AppDialog) {
        guard let model else { return }
        if model.dialog == nil, !isBusy { model.dialog = dialog } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.show(dialog) }
        }
    }

    // MARK: - Barra de menús

    private func showStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let stop = NSMenuItem(title: "Detener y guardar", action: #selector(stopFromMenu), keyEquivalent: "")
        stop.target = self
        let show = NSMenuItem(title: "Mostrar Salsamanía", action: #selector(showApp), keyEquivalent: "")
        show.target = self
        let warning = NSMenuItem(title: "Otra ventana tapa a Salsamanía: el video pierde fluidez", action: nil, keyEquivalent: "")
        warning.isEnabled = false
        warning.tag = 1
        menu.items = [warning, stop, show]
        item.menu = menu
        statusItem = item
        updateStatusItem()
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let title = NSMutableAttributedString(string: isCovered ? "⚠︎ " : "● ", attributes: [.foregroundColor: isCovered ? NSColor.systemYellow : NSColor.systemRed])
        title.append(NSAttributedString(string: RecordingLogic.clock(seconds), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)]))
        if button.attributedTitle != title { button.attributedTitle = title }
        button.setAccessibilityLabel("Grabando, \(RecordingLogic.clock(seconds))")
        statusItem?.menu?.item(withTag: 1)?.isHidden = !isCovered
    }

    private func hideStatusItem() {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpened = CACurrentMediaTime() }

    func menuDidClose(_ menu: NSMenu) {
        // La acción del menú llega después de este aviso.
        DispatchQueue.main.async { [weak self] in self?.menuOpened = nil }
    }

    @objc private func stopFromMenu() { stop(.user) }

    @objc private func showApp() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Botón de la barra de título. Mientras graba muestra el tiempo y detiene.
struct RecordingTitleButton: View {
    let recording: RecordingController
    @State private var hovering = false

    var body: some View {
        let active = recording.phase == .recording
        Button { recording.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: active ? "stop.fill" : "record.circle").font(.system(size: active ? 9 : 12, weight: .semibold))
                    .foregroundStyle(active ? Color.red : Color.secondary)
                Text(label).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(hovering || active ? .primary : .secondary)
            }
            .padding(.horizontal, 10).frame(width: 128, height: 22)
            .background(Capsule().fill(Color.primary.opacity(hovering ? 0.12 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(recording.phase == .saving)
        .onHover { hovering = $0 }
        .padding(.trailing, 10).frame(height: 28)
        .help(active ? "Detener y guardar el video (⇧⌘R)" : "Grabar la sesión en un video 16:9 (⇧⌘R)")
        .accessibilityLabel(active ? "Detener la grabación" : "Grabar video")
    }

    private var label: String {
        switch recording.phase {
        case .idle: return "Grabar video"
        case .preparing: return "Cancelar"
        case .recording: return RecordingLogic.clock(recording.seconds)
        case .saving: return "Guardando…"
        }
    }
}

/// Cuenta regresiva a toda la ventana. Se quita antes de que empiece el video.
struct RecordingCountdown: View {
    let number: Int

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().contentShape(Rectangle())
            VStack(spacing: 10) {
                Text("\(number)").font(.gl(size: 160, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                Text("Esc para cancelar").font(.gl(.body)).foregroundStyle(.white.opacity(0.7))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("La grabación empieza en \(number)")
    }
}
