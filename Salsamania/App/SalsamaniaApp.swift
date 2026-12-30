import SwiftUI

@main
struct SalsamaniaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel?
    @State private var startupError: String?
    @StateObject private var updater = Updater.shared

    init() {
        // Los menús y controles del sistema usan el color de acento que el usuario eligió en macOS
        // (rosado, verde…), que no combina con la app. Estas dos claves, guardadas solo en las
        // preferencias de Salsamanía, hacen que aquí se use siempre el azul. No cambian nada del sistema.
        // Si el sistema ya había leído el acento al llegar aquí, el cambio se ve desde el siguiente arranque.
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "AppleAccentColor") as? Int != 4 {
            defaults.set(4, forKey: "AppleAccentColor")
            defaults.set("0.698039 0.843137 1.000000 Blue", forKey: "AppleHighlightColor")
        }
    }

    var body: some Scene {
        Window("Salsamanía", id: "main") {
            Group {
                if let model {
                    MainView().environment(model)
                } else if let startupError {
                    ContentUnavailableView("No se pudo abrir la biblioteca", systemImage: "exclamationmark.triangle", description: Text(startupError))
                } else {
                    Color.black
                }
            }
            .frame(minWidth: 780, minHeight: 680)
            .onAppear(perform: start)
        }
        .defaultSize(width: 1600, height: 950)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Buscar actualizaciones") { updater.checkForUpdates() }.disabled(!updater.canCheck)
            }
            CommandMenu("Reproducción") {
                Button("Reproducir / Pausar") { model?.mixer.togglePlayPause() }.keyboardShortcut("p", modifiers: .command)
                // ⌘→ y las teclas sueltas no son atajos de menú: en un campo de texto deben escribir o mover el cursor (ver KeyboardMonitor).
                Button("Siguiente (⌘→)") { model?.mixer.next() }
                Button("Reiniciar canción (R)") { model?.mixer.restartCurrent() }
                Button("Retroceder 5 s (W)") { model?.mixer.activeDeck?.seekBy(-5) }
                Button("Adelantar 5 s (E)") { model?.mixer.activeDeck?.seekBy(5) }
                Divider()
                // ⌘⇧Z, ⌘Z y ⌘⌥⇧Z hacen lo mismo que X, Z y C (ver KeyboardMonitor).
                Button("Más velocidad (X)") { model?.mixer.activeDeck?.changeSpeed(by: 1) }
                Button("Menos velocidad (Z)") { model?.mixer.activeDeck?.changeSpeed(by: -1) }
                Button("Restablecer velocidad (C)") { model?.mixer.activeDeck?.resetSpeed() }
                Divider()
                // ↑ y ↓ tampoco son atajos de menú: en tablas y listas deben mover la selección (ver KeyboardMonitor).
                Button("Subir volumen (↑)") { model?.audio.stepVolume(by: 0.05) }
                Button("Bajar volumen (↓)") { model?.audio.stepVolume(by: -0.05) }
                Button("Silenciar / Quitar el silencio (Q)") { model?.audio.isMuted.toggle() }
                Divider()
                Button("Adelantar la letra 0,5 s") { model?.nudgeLyrics(by: -LyricsStore.offsetStep) }.keyboardShortcut("[", modifiers: .command)
                Button("Atrasar la letra 0,5 s") { model?.nudgeLyrics(by: LyricsStore.offsetStep) }.keyboardShortcut("]", modifiers: .command)
                Divider()
                Button(model?.recording.isBusy == true ? "Detener la grabación" : "Grabar video…") { model?.recording.toggle() }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandMenu("Ir") {
                Button("Biblioteca") { model?.requestPanel(.library) }.keyboardShortcut("1", modifiers: .command)
                Button("Descargar") { model?.requestPanel(.download) }.keyboardShortcut("2", modifiers: .command)
                Button("Agregar MP3") { model?.requestPanel(.addMP3) }.keyboardShortcut("3", modifiers: .command)
                Button("Historial") { model?.requestPanel(.history) }.keyboardShortcut("4", modifiers: .command)
                Button("Playlists") { model?.requestPanel(.playlists) }.keyboardShortcut("5", modifiers: .command)
                Button("Automatizaciones") { model?.requestPanel(.automations) }.keyboardShortcut("6", modifiers: .command)
                Button("Letra") { model?.requestPanel(.lyrics) }.keyboardShortcut("7", modifiers: .command)
                Divider()
                Button("Ajustes") { model?.requestPanel(.settings) }.keyboardShortcut(",", modifiers: .command)
            }
        }
    }

    private func start() {
        guard model == nil, startupError == nil else { return }
        // Bajo XCTest la app anfitriona no abre la biblioteca ni el audio.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        AppFont.register()
        do {
            let created = try AppModel()
            model = created
            delegate.model = created
            KeyboardMonitor.shared.install(model: created)
            delegate.notch = NotchHUDController(model: created)
            Updater.shared.start()
            if let window = NSApp.windows.first(where: { $0.title == "Salsamanía" && !($0 is NSPanel) }) { created.recording.install(window: window) }
        } catch {
            startupError = error.localizedDescription
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel? {
        didSet {
            // Archivos que se abrieron antes de que la biblioteca estuviera lista (doble clic con la app cerrada).
            guard model != nil, !pendingFiles.isEmpty else { return }
            let files = pendingFiles
            pendingFiles = []
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in files.forEach { self?.model?.openSharedSong($0) } }
        }
    }
    private var pendingFiles: [URL] = []

    #if DEBUG
    /// Las pruebas no aparecen en el Dock ni se ponen delante de lo que el usuario está haciendo.
    /// Con -testBack YES la ventana queda detrás de todas las demás.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let unitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard unitTests || UserDefaults.standard.bool(forKey: "testBack") else { return }
        NSApp.setActivationPolicy(unitTests ? .prohibited : .accessory)
        for name in [NSWindow.didUpdateNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let window = note.object as? NSWindow, window.title == "Salsamanía", self?.sentBack.contains(window.windowNumber) == false else { return }
                self?.sentBack.insert(window.windowNumber)
                if unitTests { window.orderOut(nil) } else {
                    window.ignoresMouseEvents = true
                    window.orderBack(nil)
                }
            }
        }
    }
    private var sentBack: Set<Int> = []
    #endif
    /// «Ahora suena» junto al notch.
    var notch: NotchHUDController?

    /// Doble clic en una canción compartida (.salsamania), o «Abrir con» desde Finder o Mensajes.
    func application(_ application: NSApplication, open urls: [URL]) {
        let shared = urls.filter { $0.pathExtension.lowercased() == SharedSong.fileExtension }
        guard !shared.isEmpty else { return }
        if let model {
            // De una en una: cada canción pide su confirmación.
            if let first = shared.first { model.openSharedSong(first) }
        } else {
            pendingFiles += shared
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Con descargas en curso se pregunta antes de cerrar: al salir se pierden la que está a medias y las que esperan.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        guard model.downloads.activeCount > 0 else { return closeRecording(model) }
        let count = model.downloads.activeCount
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1 ? "Hay 1 descarga en curso" : "Hay \(count) descargas en curso"
        alert.informativeText = "Si cierras Salsamanía ahora, se pierden la que está a medias y las que esperan. Las canciones ya descargadas se conservan."
        alert.addButton(withTitle: "Seguir descargando")
        alert.addButton(withTitle: "Cerrar de todos modos")
        // El primer botón (el que responde a Intro) es el que no pierde nada.
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : closeRecording(model)
    }

    /// Si se está grabando un video, la app espera a que el archivo quede bien cerrado.
    private func closeRecording(_ model: AppModel) -> NSApplication.TerminateReply {
        model.recording.finishBeforeQuitting { NSApp.reply(toApplicationShouldTerminate: true) } ? .terminateLater : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.db.backup()
    }
}

/// Teclas sueltas de reproducción: Z, X y C velocidad; Q silencio; W, E y R posición.
enum PlaybackKey {
    case slower, faster, resetSpeed, mute, back, forward, restart

    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        guard flags.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        switch keyCode {
        case 6: self = .slower // Z
        case 7: self = .faster // X
        case 8: self = .resetSpeed // C
        case 12: self = .mute // Q
        case 13: self = .back // W
        case 14: self = .forward // E
        case 15: self = .restart // R
        default: return nil
        }
    }

    /// Solo la velocidad admite la tecla mantenida.
    var repeats: Bool { self == .slower || self == .faster }
}

/// Atajos que no pasan por el menú: flechas, Esc y estado de la tecla Opción.
final class KeyboardMonitor {
    static let shared = KeyboardMonitor()
    private var lastEscape = Date.distantPast

    /// Código de tecla → posición del efecto. Fila de números (1…9, 0) y teclado numérico.
    static let effectIndex: [UInt16: Int] = [
        18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8, 29: 9,
        83: 0, 84: 1, 85: 2, 86: 3, 87: 4, 88: 5, 89: 6, 91: 7, 92: 8, 82: 9,
    ]

    /// Ventana principal sin diálogos encima: los atajos no deben actuar sobre alertas ni paneles de archivos.
    private func isMainWindow(_ window: NSWindow?) -> Bool {
        guard let window, !(window is NSPanel), window.attachedSheet == nil else { return false }
        return true
    }

    private func isEditingText(in window: NSWindow?) -> Bool { window?.firstResponder is NSText }

    /// El foco está en un control que usa las flechas (tabla, lista, deslizador, selector…).
    private func focusUsesArrows(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder, responder !== window else { return false }
        return responder is NSControl || responder is NSText
    }

    func install(model: AppModel) {
        NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { event in
            model.isOptionDown = event.modifierFlags.contains(.option)
            return event
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isMainWindow(event.window) else { return event }
            let window = event.window
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let editing = self.isEditingText(in: window)
            // Durante la cuenta regresiva de una grabación: Esc la cancela y el resto de teclas no actúa.
            if model.recording.countdown != nil {
                if event.keyCode == 53 { model.recording.cancelCountdown() }
                return event.keyCode == 53 || !flags.contains(.command) ? nil : event
            }
            // Con «Marcar tempo» abierto: Esc lo cierra, la barra espaciadora marca un golpe y el resto no actúa.
            if model.tapTempoSongID != nil, model.dialog == nil {
                if event.keyCode == 53 {
                    model.tapTempoSongID = nil
                    return nil
                }
                if event.keyCode == 49 {
                    if !event.isARepeat { NotificationCenter.default.post(name: TapTempoOverlay.spaceTap, object: nil) }
                    return nil
                }
                return event
            }
            // Con una portada en grande: Esc o V la cierran y el resto de atajos no actúa.
            if model.coverSong != nil, model.dialog == nil {
                if event.keyCode == 53 || (event.keyCode == 9 && flags.isDisjoint(with: [.command, .control, .option, .shift])) {
                    model.coverSong = nil
                    return nil
                }
                return event
            }
            // Con la tarjeta de una canción a la vista: Esc la cierra y el resto de atajos no actúa.
            if model.shareCard != nil, model.dialog == nil {
                if event.keyCode == 53 {
                    model.shareCard = nil
                    return nil
                }
                return event
            }
            // Con un diálogo abierto: Esc lo cierra y el resto de atajos no actúa.
            if model.dialog != nil {
                if event.keyCode == 53 {
                    model.dialog = nil
                    return nil
                }
                return event
            }
            // Esc con un panel abierto lo cierra (avisando si hay cambios sin guardar). En la biblioteca, si hay
            // texto en el buscador primero lo limpia, y otro Esc en menos de 1 s restablece los filtros.
            if event.keyCode == 53, model.panel != nil {
                let now = Date()
                if model.panel == .library, !model.library.search.isEmpty {
                    model.library.search = ""
                    self.lastEscape = now
                    window?.makeFirstResponder(nil)
                } else if model.panel == .library, now.timeIntervalSince(self.lastEscape) < 1 {
                    model.library.resetFilters()
                    self.lastEscape = .distantPast
                } else {
                    model.requestPanel(nil)
                }
                return nil
            }
            guard !editing else { return event }
            // Editor de onda abierto (marcas de una canción o recorte de un efecto): espacio, I, O, flechas y ⌘Z
            // actúan sobre el editor, no sobre la música que suena.
            if model.panel != nil, let editor = WaveEditor.active, editor.handleKey(event) { return nil }
            // ⌘V: si lo copiado es una tarjeta de canción (o su archivo), se abre. Si no, la tecla sigue su curso.
            if event.keyCode == 9, flags.contains(.command), flags.isDisjoint(with: [.control, .option, .shift]), model.pasteSharedSong() {
                return nil
            }
            // ⌘A en la biblioteca: seleccionar todas las canciones de la lista.
            if model.panel == .library, event.keyCode == 0, flags.contains(.command), flags.isDisjoint(with: [.control, .option, .shift]) {
                NotificationCenter.default.post(name: LibraryPanel.selectAll, object: nil)
                return nil
            }
            // V: portada en grande de la canción seleccionada (o de la que suena).
            if event.keyCode == 9, flags.isDisjoint(with: [.command, .control, .option, .shift]), !event.isARepeat {
                model.showSelectedCover()
                return nil
            }
            // B: búsqueda global. Abre la biblioteca con todos los artistas y etiquetas marcados y el buscador listo.
            if event.keyCode == 11, flags.isDisjoint(with: [.command, .control, .option, .shift]), !event.isARepeat {
                model.openGlobalSearch()
                return nil
            }
            let plainCommand = flags.contains(.command) && flags.isDisjoint(with: [.control, .option, .shift])
            // ⌘→ siguiente canción, ⌘← reiniciar. Solo fuera de los campos de texto.
            if plainCommand, event.keyCode == 124 {
                model.mixer.next()
                return nil
            }
            if plainCommand, event.keyCode == 123 {
                model.mixer.restartCurrent()
                return nil
            }
            // Supr: quita de la cola las filas seleccionadas (con la vista principal a la vista).
            if model.panel == nil, flags.isDisjoint(with: [.command, .control, .option]), event.keyCode == 51 || event.keyCode == 117,
               model.mixer.hasSelection {
                model.mixer.removeSelected()
                return nil
            }
            // Teclas 1…9 y 0 (fila superior o teclado numérico): lanzan los efectos de ambiente.
            if flags.isDisjoint(with: [.command, .control, .option, .shift]), !event.isARepeat,
               let index = KeyboardMonitor.effectIndex[event.keyCode] {
                model.audio.effects.trigger(index: index)
                return nil
            }
            // Barra espaciadora: pausa o reanuda, desde cualquier pantalla mientras no se esté escribiendo.
            if event.keyCode == 49, flags.isDisjoint(with: [.command, .control, .option, .shift]) {
                if !event.isARepeat { model.mixer.togglePlayPause() }
                return nil
            }
            // ↑ / ↓: volumen de Salsamanía ±5 %, también con la tecla mantenida. Solo si el foco no está en una
            // tabla, lista u otro control que use las flechas.
            if event.keyCode == 126 || event.keyCode == 125, flags.isDisjoint(with: [.command, .control, .option]),
               !self.focusUsesArrows(in: window) {
                model.audio.stepVolume(by: event.keyCode == 126 ? 0.05 : -0.05)
                return nil
            }
            // Z, X, C, Q, W, E, R: velocidad, silencio y posición (ver PlaybackKey).
            if let key = PlaybackKey(keyCode: event.keyCode, flags: flags) {
                guard key.repeats || !event.isARepeat else { return nil }
                let deck = model.mixer.activeDeck
                switch key {
                case .slower: deck?.changeSpeed(by: -1)
                case .faster: deck?.changeSpeed(by: 1)
                case .resetSpeed: deck?.resetSpeed()
                case .mute: model.audio.isMuted.toggle()
                case .back: deck?.seekBy(-5)
                case .forward: deck?.seekBy(5)
                case .restart: model.mixer.restartCurrent()
                }
                return nil
            }
            guard let deck = model.mixer.activeDeck else { return event }
            // ⌘Z / ⌘⇧Z: velocidad −1 / +1. ⌘⌥⇧Z: restablecer.
            if event.keyCode == 6, flags.contains(.command), !flags.contains(.control) {
                if flags.contains(.option) && flags.contains(.shift) {
                    deck.resetSpeed()
                } else {
                    deck.changeSpeed(by: flags.contains(.shift) ? 1 : -1)
                }
                return nil
            }
            // Flechas: solo si el foco no está en una tabla, lista u otro control que las use.
            guard flags.isDisjoint(with: [.command, .control, .option]), !event.isARepeat, !self.focusUsesArrows(in: window) else { return event }
            switch event.keyCode {
            case 123: deck.seekBy(-5)
            case 124: deck.seekBy(5)
            default: return event
            }
            return nil
        }
    }
}
