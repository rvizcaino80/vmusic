import Foundation
import IOKit.ps

// Solo se usa desde el hilo principal; las tareas en segundo plano vuelven a él antes de tocarlo.
extension LyricsStore: @unchecked Sendable {}

/// Estado de las letras para la interfaz: qué se sabe de cada canción, cuál es la línea activa
/// y qué canciones esperan a procesarse. Todo se toca desde el hilo principal.
@Observable
final class LyricsStore {
    struct State {
        var hash: String?
        var entry: LyricsCacheEntry?
        /// Letra sin corregir, mientras llega la corregida.
        var provisional: SyncedLyrics?
        /// Lo que se está haciendo ahora con la canción (nil si no está en proceso).
        var status: String?
        var error: String?
        /// Ajuste manual en segundos; se suma al tiempo de cada línea al mostrarla.
        var offset = 0.0

        var lyrics: SyncedLyrics? { entry?.lyrics ?? provisional }
    }

    private(set) var states: [Int64: State] = [:]
    /// Línea que suena ahora en la canción del panel (nil antes de la primera línea).
    private(set) var activeIndex: Int?
    /// Canciones de la biblioteca que faltan en el proceso por lotes (0 si no hay ninguno en marcha).
    private(set) var batchRemaining = 0

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored let cache = LyricsCache()
    @ObservationIgnored private lazy var engine = LyricsEngine(cache: cache)

    private struct Job: Equatable {
        let song: Song
        var high: Bool
        var force = false
        var batch = false
        static func == (a: Job, b: Job) -> Bool { a.song.id == b.song.id }
    }

    @ObservationIgnored private var pending: [Job] = []
    @ObservationIgnored private var running: (job: Job, task: Task<Void, Never>)?
    /// Canciones ya resueltas en esta sesión (con su archivo), para no volver a encolarlas en cada cambio de cola.
    @ObservationIgnored private var settled: Set<String> = []
    @ObservationIgnored private var batch: [Int64] = []
    @ObservationIgnored private var timer: Timer?
    /// Latencia de la salida de audio; se consulta cada pocos segundos, no en cada tick.
    @ObservationIgnored private var latency: Double?
    @ObservationIgnored private var latencyAge = 0

    /// La línea cambia un poco antes de su inicio, para compensar el tiempo de lectura.
    static let lead = 0.15
    static let offsetStep = 0.5

    private func key(_ song: Song) -> String { "\(song.id)|\(song.ytid)" }

    // MARK: Qué procesar

    /// Se llama cuando cambia lo que hay en los decks o en la cola.
    /// La canción que suena va con prioridad alta; la del otro deck y las dos siguientes de la cola, con baja.
    func refresh() {
        // -testLyrics YES: también en las pruebas.
        guard let model, model.settings.lyricsEnabled, !AppModel.isTestRun || UserDefaults.standard.bool(forKey: "testLyrics") else { return }
        let mixer = model.mixer
        let active = mixer.activeDeck?.song
        var wanted: [(Song, Bool)] = []
        if let active { wanted.append((active, true)) }
        for deck in model.audio.decks { if let song = deck.song, song.id != active?.id { wanted.append((song, deck.status.isSounding)) } }
        for entry in mixer.queue.prefix(2) { wanted.append((entry.song, false)) }
        let wantedIDs = Set(wanted.map { $0.0.id })

        // Lo que ya no está ni en los decks ni cerca en la cola deja de esperar (salvo el proceso por lotes).
        pending.removeAll { !$0.batch && !$0.force && !wantedIDs.contains($0.song.id) }
        for (song, high) in wanted {
            if let index = pending.firstIndex(where: { $0.song.id == song.id }) {
                pending[index].high = pending[index].high || high
            } else if running?.job.song.id == song.id {
                if high { running?.job.high = true }
            } else if !settled.contains(key(song)) {
                pending.append(Job(song: song, high: high))
            }
        }
        if let running {
            let job = running.job
            let urgentWaiting = pending.contains { $0.high }
            // Si el usuario salta varias pistas seguidas, se deja la que ya no interesa.
            let abandoned = !job.batch && !job.force && !wantedIDs.contains(job.song.id)
            if abandoned || (!job.high && urgentWaiting) {
                running.task.cancel()
                if !abandoned, !pending.contains(job) { pending.append(job) }
            }
        }
        pump()
    }

    /// Vuelve a procesar una canción desde cero, ignorando lo guardado.
    func reprocess(_ song: Song) {
        settled.remove(key(song))
        pending.removeAll { $0.song.id == song.id }
        if running?.job.song.id == song.id { running?.task.cancel() }
        states[song.id]?.entry = nil
        states[song.id]?.provisional = nil
        states[song.id]?.error = nil
        pending.insert(Job(song: song, high: true, force: true), at: 0)
        pump()
    }

    /// Prepara las letras de toda la biblioteca, en segundo plano y solo con el Mac enchufado.
    func prepareLibrary() {
        guard let model else { return }
        let missing = model.library.missingFiles
        batch = model.library.songs.filter { !missing.contains($0.id) && !settled.contains(key($0)) }.map(\.id)
        batchRemaining = batch.count
        pump()
    }

    func stopBatch() {
        batch = []
        batchRemaining = 0
        pending.removeAll { $0.batch }
        if running?.job.batch == true { running?.task.cancel() }
    }

    static var onACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPMACPowerKey
    }

    private func nextJob() -> Job? {
        if let index = pending.firstIndex(where: { $0.high }) ?? pending.indices.first { return pending.remove(at: index) }
        guard let model, !batch.isEmpty else { return nil }
        // El proceso por lotes no corre con batería ni mientras suena música: la transcripción compite con el audio.
        guard Self.onACPower, !model.mixer.isAnySounding else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.pump() }
            return nil
        }
        while !batch.isEmpty {
            let id = batch.removeFirst()
            batchRemaining = batch.count
            if let song = model.library.song(id), !settled.contains(key(song)) { return Job(song: song, high: false, batch: true) }
        }
        return nil
    }

    private func pump() {
        guard running == nil, let model, let job = nextJob() else { return }
        let song = job.song
        let request = LyricsRequest(songID: song.id, url: song.fileURL, title: song.name, artist: song.artists.first?.name ?? "",
                                    autoCorrect: model.settings.lyricsAutoCorrect, force: job.force, exportLRC: model.settings.lyricsExportLRC)
        if !job.batch || job.high { states[song.id, default: State()].status = "Buscando la letra…" }
        states[song.id]?.error = nil
        let engine = engine
        let task = Task { [weak self] in
            var outcome: LyricsOutcome?
            var failure: String?
            do {
                outcome = try await engine.process(request) { [weak self] update in
                    DispatchQueue.main.async { self?.apply(update, songID: song.id) }
                }
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            let cancelled = Task.isCancelled
            await MainActor.run { [weak self, outcome, failure] in
                guard let self else { return }
                self.running = nil
                // Del proceso por lotes solo queda lo guardado en disco: no se tiene en memoria la letra de toda la biblioteca.
                if job.batch, self.states[song.id] == nil {
                    if !cancelled { self.settled.insert(self.key(song)) }
                    self.pump()
                    return
                }
                var state = self.states[song.id] ?? State()
                state.status = nil
                if let outcome {
                    state.hash = outcome.hash
                    state.entry = outcome.entry
                    state.provisional = nil
                    state.offset = self.cache.offset(outcome.hash)
                    self.settled.insert(self.key(song))
                } else if !cancelled {
                    // Ninguna falla bloquea nada: se muestra lo que haya y no se reintenta hasta la próxima sesión.
                    state.error = failure
                    self.settled.insert(self.key(song))
                }
                self.states[song.id] = state
                self.pump()
            }
        }
        running = (job, task)
    }

    private func apply(_ update: LyricsUpdate, songID: Int64) {
        guard running?.job.song.id == songID else { return }
        switch update {
        case .status(let text):
            if states[songID] != nil { states[songID]?.status = text }
        case .provisional(let lyrics, let hash):
            var state = states[songID] ?? State()
            state.provisional = lyrics
            state.hash = hash
            state.offset = cache.offset(hash)
            states[songID] = state
        }
    }

    // MARK: Ajuste manual y archivos

    func nudge(_ song: Song, by delta: Double) {
        guard var state = states[song.id], let hash = state.hash, state.lyrics != nil else { return }
        state.offset = ((state.offset + delta) * 10).rounded() / 10
        states[song.id] = state
        cache.setOffset(state.offset, hash: hash)
        updateActiveLine()
    }

    func resetOffset(_ song: Song) {
        guard let state = states[song.id] else { return }
        nudge(song, by: -state.offset)
    }

    func importLRC(_ url: URL, for song: Song) {
        guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
            model?.showToast("No se pudo leer el archivo", error: true)
            return
        }
        let engine = engine
        Task { [weak self] in
            do {
                let outcome = try await engine.importLRC(text, for: song.fileURL)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    var state = self.states[song.id] ?? State()
                    state.hash = outcome.hash
                    state.entry = outcome.entry
                    state.provisional = nil
                    state.offset = self.cache.offset(outcome.hash)
                    self.states[song.id] = state
                    self.settled.insert(self.key(song))
                }
            } catch {
                await MainActor.run { [weak self] in self?.model?.showToast(error.localizedDescription, error: true) }
            }
        }
    }

    /// Texto del `.lrc` de la canción, con el ajuste manual aplicado.
    func lrcText(for song: Song) -> String? {
        guard let state = states[song.id], let lyrics = state.lyrics else { return nil }
        return LRCParser.serialize(lyrics.lines, offset: state.offset)
    }

    // MARK: Línea activa

    /// Canción cuya letra muestra el panel: la del deck activo.
    var displayedSong: Song? { model?.mixer.activeDeck?.song }

    /// Índice de la línea que suena en `time` (búsqueda binaria; las líneas están ordenadas por inicio).
    static func activeLine(in lines: [LyricLine], at time: Double) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    func updateActiveLine() {
        guard let model, let deck = model.mixer.activeDeck, let song = deck.song, let state = states[song.id], let lyrics = state.lyrics else {
            if activeIndex != nil { activeIndex = nil }
            return
        }
        // Lo que se oye va por detrás de lo ya entregado a la salida de audio.
        latencyAge += 1
        if latencyAge >= 100 || latency == nil {
            latency = model.audio.outputLatency
            latencyAge = 0
        }
        let heard = deck.position - (latency ?? 0)
        let index = Self.activeLine(in: lyrics.lines, at: heard - state.offset + Self.lead)
        // Solo se publica cuando cambia de línea: la lista no se repinta en cada tick.
        if index != activeIndex { activeIndex = index }
    }

    /// El panel de letra arranca el seguimiento al abrirse y lo para al cerrarse.
    func startTracking() {
        refresh()
        updateActiveLine()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.updateActiveLine() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopTracking() {
        timer?.invalidate()
        timer = nil
    }

    /// Clic en una línea: la canción salta a su inicio.
    func seek(to line: LyricLine, in song: Song) {
        guard let model, let deck = model.mixer.deck(holding: song.id), deck.canSeek else { return }
        deck.seek(to: max(0, line.start + (states[song.id]?.offset ?? 0)))
        updateActiveLine()
    }
}
