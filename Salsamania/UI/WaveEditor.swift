import AppKit
import SwiftUI

/// Medidas de la zona de onda del editor de marcas.
enum WaveMetrics {
    static let ruler: CGFloat = 20
    static let flagHeight: CGFloat = 20
    static let startFlagWidth: CGFloat = 54
    static let endFlagWidth: CGFloat = 38
}

/// Estado y acciones del editor de marcas: marcas de inicio y fin, cursor de escucha, zoom, deshacer y pruebas.
@Observable
final class WaveEditor {
    enum Mark { case start, end }
    /// Prueba de escucha: los primeros segundos desde el inicio, o los últimos antes del fin.
    enum Test { case start, end }
    struct Marks: Equatable {
        var start: Double
        var end: Double
    }
    /// Audio que se edita: una canción de la biblioteca o el sonido de un efecto.
    struct Source {
        let url: URL
        var songID: Int64?
        /// Duración aproximada, hasta que el análisis da la exacta.
        var duration: Double
        var start: Double?
        var end: Double?
        /// Termina con el crossfade de Ajustes (las canciones, salvo las marcadas para terminar sin él).
        var fadesOut = false
        var isSong = false
        /// Mezcla propia de este audio (fragmentos de Hora Loca). Sin ella, la de Ajustes.
        var fade: Double?
        /// Picos ya calculados y en caché (canciones). Sin ellos, salen de la onda en detalle.
        var peaks: (() -> [Float])?

        static func song(_ song: Song) -> Source {
            Source(url: song.fileURL, songID: song.id, duration: Double(song.duration), start: song.start, end: song.end,
                   fadesOut: !song.noCrossfade, isSong: true, peaks: { AudioAnalysis.peaks(for: song) })
        }
    }

    private enum Grab {
        case mark(Mark)
        case playhead
    }

    /// Editor abierto en este momento: el monitor de teclado le pasa las teclas.
    static weak var active: WaveEditor?

    private(set) var source: Source?
    private(set) var peaks: [Float] = []
    private(set) var detail = WaveDetail(peaks: [], rate: AudioAnalysis.peaksPerSecond)
    /// Cambia cada vez que llega una onda nueva, para saber cuándo hay que redibujarla.
    private(set) var detailVersion = 0
    private(set) var duration = 0.0
    private(set) var marks = Marks(start: 0, end: 0)
    /// Marca que mueven las flechas.
    private(set) var selected: Mark = .start
    private(set) var playhead = 0.0
    var viewport = WaveViewport()
    private(set) var testing: Test?
    /// Repetir la prueba en bucle; cada vuelta usa las marcas como estén en ese momento.
    var loop = false
    private(set) var undoStack: [Marks] = []
    private(set) var redoStack: [Marks] = []
    private var preview: PreviewPlayer?

    @ObservationIgnored private var settings: AppSettings?
    @ObservationIgnored private var pointer: CGPoint?
    @ObservationIgnored private var grab: Grab?
    @ObservationIgnored private var grabOffset = 0.0
    @ObservationIgnored private var dragOrigin = Marks(start: 0, end: 0)
    @ObservationIgnored private var resumeAfterScrub = false
    /// El fin sigue siendo el final del archivo porque nadie lo ha movido.
    @ObservationIgnored private var endIsDefault = true
    @ObservationIgnored private var hasDetail = false
    @ObservationIgnored private var lastNudge: (mark: Mark, at: Date)?
    @ObservationIgnored private var monitor: Any?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    // MARK: - Abrir y cerrar

    func open(source: Source, preview: PreviewPlayer, settings: AppSettings) {
        WaveEditor.active = self
        preview.onReachedEnd = { [weak self] source in
            if source == "wave" { self?.playbackEnded() }
        }
        installScrollMonitor()
        // Si el panel vuelve a aparecer, se conserva lo que ya se había editado.
        guard self.source == nil else { return }
        self.source = source
        self.preview = preview
        self.settings = settings
        duration = max(0, source.duration)
        marks = Marks(start: source.start ?? 0, end: source.end ?? duration)
        endIsDefault = source.end == nil
        playhead = marks.start
        viewport.resize(duration: duration)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if let cached = source.peaks {
                let peaks = cached()
                DispatchQueue.main.async { self?.setPeaks(peaks) }
            }
            let detail = AudioAnalysis.detail(url: source.url)
            let derived = source.peaks == nil ? detail.peaks(perSecond: AudioAnalysis.peaksPerSecond) : nil
            DispatchQueue.main.async {
                if let derived { self?.peaks = derived }
                self?.setDetail(detail)
            }
        }
    }

    func close() {
        if isPlaying { preview?.stop() }
        preview?.onReachedEnd = nil
        if WaveEditor.active === self { WaveEditor.active = nil }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NSCursor.arrow.set()
    }

    private func setPeaks(_ value: [Float]) {
        peaks = value
        guard !hasDetail, !value.isEmpty else { return }
        detail = WaveDetail(peaks: value, rate: AudioAnalysis.peaksPerSecond)
        detailVersion += 1
        applyDuration(detail.duration)
    }

    private func setDetail(_ value: WaveDetail) {
        guard !value.isEmpty else { return }
        hasDetail = true
        detail = value
        detailVersion += 1
        applyDuration(value.duration)
    }

    /// La duración exacta sale del archivo ya decodificado.
    private func applyDuration(_ exact: Double) {
        guard exact > 0 else { return }
        if endIsDefault || marks.end > exact { marks.end = exact }
        if marks.start > marks.end - 0.01 { marks.start = max(0, marks.end - 0.01) }
        duration = exact
        playhead = min(playhead, exact)
        viewport.resize(duration: exact)
    }

    // MARK: - Marcas

    /// Hay marca de fin (distinta del final del archivo).
    var hasEnd: Bool { marks.end < duration - (source?.isSong == false ? 0.01 : 0.25) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func time(of mark: Mark) -> Double { mark == .start ? marks.start : marks.end }

    private func set(_ mark: Mark, to seconds: Double) {
        switch mark {
        case .start: marks.start = max(0, min(seconds, marks.end - 0.01))
        case .end:
            marks.end = min(duration, max(seconds, marks.start + 0.01))
            endIsDefault = false
        }
    }

    private func remember(_ previous: Marks) {
        guard previous != marks else { return }
        undoStack.append(previous)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    /// Pone la marca en la posición del cursor de escucha.
    func setHere(_ mark: Mark) {
        let previous = marks
        selected = mark
        set(mark, to: position)
        remember(previous)
        lastNudge = nil
    }

    /// Mueve la marca seleccionada unos milisegundos. Varios toques seguidos cuentan como un solo paso al deshacer.
    func nudge(_ delta: Double) {
        let previous = marks
        set(selected, to: time(of: selected) + delta)
        guard previous != marks else { return }
        let now = Date()
        if let last = lastNudge, last.mark == selected, now.timeIntervalSince(last.at) < 1, !undoStack.isEmpty {
            redoStack.removeAll()
        } else {
            remember(previous)
        }
        lastNudge = (selected, now)
        viewport.reveal(time(of: selected))
    }

    func clearMarks() {
        let previous = marks
        marks = Marks(start: 0, end: duration)
        endIsDefault = true
        remember(previous)
        lastNudge = nil
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(marks)
        marks = previous
        endIsDefault = false
        lastNudge = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(marks)
        marks = next
        endIsDefault = false
        lastNudge = nil
    }

    // MARK: - Escucha

    var isPlaying: Bool { preview?.source == "wave" && preview?.isPlaying == true }
    /// Posición del cursor: la de la escucha si está sonando, o donde se dejó.
    var position: Double { isPlaying ? (preview?.position ?? playhead) : playhead }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let source, let preview else { return }
        testing = nil
        let from = playhead >= marks.end - 0.05 ? marks.start : playhead
        viewport.reveal(from)
        preview.start(url: source.url, songID: source.songID, source: "wave", from: from, stopAt: marks.end)
    }

    /// Detiene la escucha. Tras una prueba, el cursor vuelve a donde estaba.
    func pause() {
        guard isPlaying, let preview else { return }
        if testing == nil { playhead = preview.position }
        testing = nil
        preview.stop()
    }

    func toggleTest(_ kind: Test) {
        if testing == kind, isPlaying { pause() } else { runTest(kind) }
    }

    /// Fundido con el que un deck termina esta canción: el de Ajustes, o ninguno si termina sin crossfade.
    /// Los efectos no se funden: terminan en su marca de fin.
    var crossfade: Double { source?.fadesOut == true ? max(0, source?.fade ?? settings?.crossfaderTime ?? 0) : 0 }

    private func runTest(_ kind: Test) {
        guard let source, let preview else { return }
        switch kind {
        case .start:
            let stop = min(marks.end, marks.start + 5)
            viewport.reveal(marks.start)
            preview.start(url: source.url, songID: source.songID, source: "wave", from: marks.start, stopAt: stop)
        case .end:
            let fade = crossfade
            let from = max(marks.start, marks.end - max(5, fade + 3))
            viewport.reveal(from)
            preview.start(url: source.url, songID: source.songID, source: "wave", from: from, stopAt: marks.end, fadeOut: fade)
        }
        testing = preview.isPlaying ? kind : nil
    }

    /// La escucha llegó sola a su punto de parada.
    private func playbackEnded() {
        guard let kind = testing else { return }
        if loop { runTest(kind) } else { testing = nil }
    }

    /// Mientras suena, la vista acompaña al cursor.
    func playbackMoved(from old: Double, to new: Double) {
        guard isPlaying, grab == nil else { return }
        viewport.follow(from: old, to: new)
    }

    // MARK: - Ratón

    private func flagRect(_ mark: Mark) -> CGRect {
        let x = CGFloat(viewport.x(time(of: mark)))
        switch mark {
        case .start: return CGRect(x: x, y: WaveMetrics.ruler, width: WaveMetrics.startFlagWidth, height: WaveMetrics.flagHeight)
        case .end: return CGRect(x: x - WaveMetrics.endFlagWidth, y: WaveMetrics.ruler, width: WaveMetrics.endFlagWidth, height: WaveMetrics.flagHeight)
        }
    }

    /// Marca cuyo recuadro está bajo ese punto. Si se solapan, la que tenga la línea más cerca.
    func flag(at point: CGPoint) -> Mark? {
        let hits = [Mark.start, .end].filter { flagRect($0).insetBy(dx: -3, dy: -3).contains(point) }
        return hits.min { abs(viewport.x(time(of: $0)) - Double(point.x)) < abs(viewport.x(time(of: $1)) - Double(point.x)) }
    }

    /// Arrastre sobre la onda: desde un recuadro mueve esa marca; desde cualquier otro punto, el cursor de escucha.
    func drag(at point: CGPoint, from origin: CGPoint) {
        if grab == nil {
            if let mark = flag(at: origin) {
                grab = .mark(mark)
                selected = mark
                dragOrigin = marks
                grabOffset = Double(origin.x) - viewport.x(time(of: mark))
                lastNudge = nil
            } else {
                grab = .playhead
                // Mientras se arrastra, la escucha se detiene; al soltar sigue desde el punto nuevo.
                resumeAfterScrub = isPlaying && testing == nil
                if isPlaying {
                    testing = nil
                    preview?.stop()
                }
            }
        }
        switch grab {
        case .mark(let mark): set(mark, to: viewport.seconds(x: Double(point.x) - grabOffset))
        case .playhead: playhead = min(max(0, viewport.seconds(x: Double(point.x))), duration)
        case nil: break
        }
    }

    func dragEnded() {
        switch grab {
        case .mark: remember(dragOrigin)
        case .playhead: if resumeAfterScrub { play() }
        case nil: break
        }
        grab = nil
        resumeAfterScrub = false
    }

    /// Puntero sobre la onda (nil al salir). Sobre un recuadro de marca cambia al de mover a los lados.
    func hover(at point: CGPoint?) {
        pointer = point
        guard grab == nil else { return }
        if let point, flag(at: point) != nil { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
    }

    /// Clic o arrastre en la vista general: centra ahí la vista de detalle.
    func overviewDrag(x: CGFloat, width: CGFloat) {
        guard width > 0, duration > 0 else { return }
        viewport.center(on: Double(x / width) * duration)
    }

    /// Punto que se queda quieto al hacer zoom con el deslizador: el cursor si está a la vista, o el centro.
    private var zoomAnchor: Double {
        let x = viewport.x(position)
        return x >= 0 && x <= viewport.width ? x : viewport.width / 2
    }

    var zoomLevel: Double {
        get { viewport.zoomLevel }
        set { viewport.setZoomLevel(newValue, anchorX: zoomAnchor) }
    }

    func zoomStep(_ factor: Double) { viewport.zoom(by: factor, anchorX: zoomAnchor) }

    /// Rueda y pellizco sobre la onda: desplazar, o hacer zoom centrado en el puntero.
    private func installScrollMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
            guard let self, let hover = self.pointer else { return event }
            if event.type == .magnify {
                self.viewport.zoom(by: 1 + Double(event.magnification), anchorX: Double(hover.x))
                return nil
            }
            let precise = event.hasPreciseScrollingDeltas
            var dx = Double(event.scrollingDeltaX)
            var dy = Double(event.scrollingDeltaY)
            if !precise {
                dx *= 12
                dy *= 12
            }
            if event.modifierFlags.contains(.command) {
                self.viewport.zoom(by: exp(dy * 0.01), anchorX: Double(hover.x))
            } else {
                // Una rueda normal solo da movimiento vertical: también desplaza la onda a los lados.
                self.viewport.pan(byPixels: -(abs(dx) >= abs(dy) ? dx : dy))
            }
            return nil
        }
    }

    // MARK: - Teclado

    /// Atajos del editor. Devuelve true si la tecla era suya.
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let plain = flags.isDisjoint(with: [.command, .control, .option, .shift])
        switch event.keyCode {
        case 49 where plain: // espacio
            if !event.isARepeat { togglePlay() }
        case 34 where plain: // I
            if !event.isARepeat { setHere(.start) }
        case 31 where plain: // O
            if !event.isARepeat { setHere(.end) }
        case 123 where flags.isDisjoint(with: [.command, .control, .option]): // ←
            nudge(flags.contains(.shift) ? -0.1 : -0.01)
        case 124 where flags.isDisjoint(with: [.command, .control, .option]): // →
            nudge(flags.contains(.shift) ? 0.1 : 0.01)
        case 6 where flags.contains(.command) && flags.isDisjoint(with: [.control, .option]): // ⌘Z, ⇧⌘Z
            if flags.contains(.shift) { redo() } else { undo() }
        default:
            return false
        }
        return true
    }
}
