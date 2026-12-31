import Foundation

struct QueueEntry: Identifiable, Hashable {
    let id = UUID()
    var song: Song
    var ignoreMarks = false
    /// La añadió la música continua, no el usuario.
    var auto = false
}

enum AddMode { case prepend, append, random }

/// Operaciones puras sobre el orden de la cola (sin audio), para poder probarlas.
enum QueueOps {
    /// Mueve los elementos marcados, conservando su orden relativo, para que queden delante
    /// del elemento que hoy está en `destination` (0…count).
    static func move<T>(_ items: [T], selected: (T) -> Bool, to destination: Int) -> [T] {
        let moving = items.filter(selected)
        guard !moving.isEmpty else { return items }
        let clamped = min(max(0, destination), items.count)
        let before = items[..<clamped].filter { !selected($0) }
        let after = items[clamped...].filter { !selected($0) }
        return before + moving + after
    }

    /// Desplaza el bloque seleccionado una posición hacia arriba (−1) o abajo (+1).
    static func shift<T>(_ items: [T], selected: (T) -> Bool, by delta: Int) -> [T] {
        let indices = items.indices.filter { selected(items[$0]) }
        guard let first = indices.first, let last = indices.last else { return items }
        if delta < 0 {
            guard first > 0 else { return items }
            return move(items, selected: selected, to: first - 1)
        }
        guard last < items.count - 1 else { return items }
        return move(items, selected: selected, to: last + 2)
    }

    /// Índice donde empieza el bloque final de elementos automáticos (`count` si la lista no termina en uno).
    /// Lo que se añade a mano «al final» va ahí: delante de lo que puso la música continua.
    static func autoTailStart<T>(_ items: [T], isAuto: (T) -> Bool) -> Int {
        var index = items.count
        while index > 0, isAuto(items[index - 1]) { index -= 1 }
        return index
    }

    /// Aleatorio: primero las menos reproducidas; los empates quedan en el orden (ya barajado) recibido.
    static func leastPlayedFirst<T>(_ items: [T], playCount: (T) -> Int) -> [T] {
        items.enumerated().sorted { (playCount($0.element), $0.offset) < (playCount($1.element), $1.offset) }.map(\.element)
    }
}

/// Cola de reproducción y lógica de automix entre los dos decks.
@Observable
final class Mixer {
    private(set) var queue: [QueueEntry] = [] {
        didSet {
            persist()
            onQueueChanged?()
        }
    }
    var selection: Set<UUID> = []
    /// Descripción de la última operación que se puede deshacer (nil si no hay).
    private(set) var undoLabel: String?
    var autopause = false
    var queueSearch = "" { didSet { searchIndex = 0 } }
    private(set) var searchIndex = 0

    @ObservationIgnored let audio: AudioCore
    @ObservationIgnored private var isFirstPlay = true
    @ObservationIgnored private weak var lastActive: Deck?
    @ObservationIgnored private var continueAfterStop = false
    /// La canción terminó sin que hubiera otro deck listo: el siguiente que cargue arranca solo.
    @ObservationIgnored private var startWhenLoaded = false
    /// Deck con la última canción antes de parar por tiempo (nil si no hay que parar).
    private(set) var finalDeck: Deck?
    @ObservationIgnored private var undoSnapshot: [QueueEntry]?
    @ObservationIgnored private var restoring = false
    @ObservationIgnored var onLoadFailed: ((Song) -> Void)?
    /// Dice si hay que igualar el tempo durante la mezcla (ajuste del usuario).
    @ObservationIgnored var shouldMatchTempo: (() -> Bool)?
    /// Dice si la app puede elegir una canción para una hora concreta (calendario). No limita lo que pone el usuario.
    @ObservationIgnored var allowsAuto: ((Int64, Date) -> Bool)?
    @ObservationIgnored var onAudioError: (() -> Void)?
    @ObservationIgnored var onFinished: ((Song) -> Void)?
    @ObservationIgnored var onFirstPlay: ((Song) -> Void)?
    @ObservationIgnored var onSpeedChanged: ((Song, Int) -> Void)?
    @ObservationIgnored var onNowPlayingChanged: (() -> Void)?
    @ObservationIgnored var onDeckLoaded: ((Deck) -> Void)?
    @ObservationIgnored var onQueueChanged: (() -> Void)?
    /// Terminó la canción que cerraba la música (ver `finishWithCurrent`).
    @ObservationIgnored var onFinalSongEnded: (() -> Void)?
    /// El usuario empezó otra cosa mientras terminaba la última canción.
    @ObservationIgnored var onFinalSongDropped: (() -> Void)?

    var deckA: Deck { audio.deckA }
    var deckB: Deck { audio.deckB }

    init(audio: AudioCore) {
        self.audio = audio
        for deck in audio.decks {
            deck.onLoaded = { [weak self, weak deck] in
                guard let self, let deck else { return }
                self.loadPlayers()
                self.persist()
                self.onDeckLoaded?(deck)
                if self.startWhenLoaded {
                    self.startWhenLoaded = false
                    if !self.holdsNext, !self.isAnySounding, deck.status.isLoadedIdle {
                        deck.play()
                        self.lastActive = deck
                        self.onNowPlayingChanged?()
                    }
                }
            }
            deck.nextStartsWithoutCrossfade = { [weak self, weak deck] in
                // Con la pausa automática o el apagado por tiempo no entra ninguna canción: la que suena termina como siempre.
                guard let self, let deck, !self.holdsNext else { return false }
                return self.other(than: deck).song?.noCrossfadeIn == true
            }
            deck.onLoadFailed = { [weak self] song in
                // El deck quedó vacío: se rellena con la siguiente de la cola.
                self?.onLoadFailed?(song)
                self?.loadPlayers()
                self?.persist()
            }
            deck.onAudioError = { [weak self] in self?.onAudioError?() }
            deck.onFading = { [weak self, weak deck] in
                guard let self, let deck else { return }
                self.startOther(than: deck)
            }
            deck.onFinished = { [weak self] song in
                self?.continueAfterStop = true
                self?.onFinished?(song)
            }
            deck.onStopped = { [weak self] in self?.deckStopped() }
            deck.onFirstPlay = { [weak self] song in
                self?.onFirstPlay?(song)
                self?.onNowPlayingChanged?()
            }
            deck.onSpeedChanged = { [weak self] song, speed in self?.onSpeedChanged?(song, speed) }
        }
    }

    private func other(than deck: Deck) -> Deck { deck === deckA ? deckB : deckA }

    // MARK: - Estado para la interfaz

    var soundingDeck: Deck? { audio.decks.first { $0.status.isSounding } }
    var isAnySounding: Bool { soundingDeck != nil }
    var isCrossfading: Bool { audio.decks.contains { $0.status == .fading } }
    var canPlay: Bool { !isAnySounding && audio.decks.contains { $0.status.isLoadedIdle } }
    var canPause: Bool { isAnySounding && !isCrossfading }

    var canNext: Bool {
        guard let sounding = soundingDeck, !isCrossfading else { return false }
        return other(than: sounding).status.isLoadedIdle
    }

    /// Deck sobre el que actúan los atajos: el que suena o el último activo con canción.
    var activeDeck: Deck? {
        if let sounding = audio.decks.first(where: { $0.status == .playing }) { return sounding }
        if let last = lastActive, last.song != nil { return last }
        return audio.decks.first { $0.song != nil }
    }

    /// Deck en espera cuya canción sonará después de la actual (nil si la siguiente aún está en la cola).
    var upNextDeck: Deck? {
        let waiting = audio.decks.filter { !$0.status.isSounding && $0.song != nil }
        if !isAnySounding, let last = lastActive, waiting.contains(where: { $0 === last }) { return last }
        return waiting.first
    }

    /// Canción que sonará después de la actual: la del deck en espera o, si no hay, la primera de la cola.
    var upNext: Song? { upNextDeck?.song ?? queue.first?.song }

    // MARK: - Automix

    func loadPlayers() {
        guard !queue.isEmpty else { return }
        let aEmpty = deckA.status == .empty
        let bEmpty = deckB.status == .empty
        if aEmpty { fill(deckA) }
        guard bEmpty else { return }
        if aEmpty {
            // Con ambos vacíos, el B se carga un segundo después del A.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.fill(self.deckB)
            }
        } else {
            fill(deckB)
        }
    }

    private func fill(_ deck: Deck) {
        guard deck.status == .empty else { return }
        // Última comprobación del calendario: la hora prevista pudo cambiar desde que se eligió la canción.
        let start = nextStart
        while let first = queue.first, first.auto, !isAllowed(first.song, at: start) { queue.removeFirst() }
        guard !queue.isEmpty else { return }
        let entry = queue.removeFirst()
        selection.remove(entry.id)
        // La cola avanzó: lo guardado para deshacer ya no corresponde.
        clearUndo()
        deck.load(entry.song, ignoreMarks: entry.ignoreMarks, auto: entry.auto)
    }

    private func startOther(than deck: Deck) {
        let next = other(than: deck)
        guard !holdsNext else { return }
        if next.status == .loading {
            startWhenLoaded = true
            return
        }
        guard next.status.isLoadedIdle else { return }
        applyTempoSync(from: deck, to: next)
        next.play()
        lastActive = next
    }

    /// Diferencia máxima de tempo que el tempo igualado corrige.
    static let tempoSyncLimit = 0.10

    /// Factor de velocidad que acerca `incoming` al tempo de `outgoing`. Admite que el tempo
    /// detectado esté al doble o a la mitad. Devuelve 1 si la diferencia supera el límite.
    static func tempoSyncFactor(outgoing: Double, incoming: Double, limit: Double = tempoSyncLimit) -> Double {
        guard outgoing > 0, incoming > 0 else { return 1 }
        let raw = outgoing / incoming
        let best = [raw, raw * 2, raw / 2].min { abs($0 - 1) < abs($1 - 1) } ?? 1
        return abs(best - 1) <= limit ? best : 1
    }

    /// Lo que el indicador «Mix» de un deck tiene que mostrar.
    enum MixPreview {
        /// Factor de velocidad real (durante la mezcla) o previsto (en espera).
        case factor(Double)
        /// Los tempos están demasiado lejos (más del 10 %): la mezcla no los igualará.
        case outOfRange
        /// Falta el tempo de alguna de las dos canciones.
        case missingBPM
    }

    /// Como `mixAdjustment`, pero distingue por qué no habrá ajuste. nil si no hay nada que mostrar
    /// (tempo igualado apagado, el deck suena sin igualar o no hay otra canción sonando).
    func mixPreview(for deck: Deck) -> MixPreview? {
        guard shouldMatchTempo?() == true else { return nil }
        if deck.isTempoSynced { return .factor(deck.syncFactor) }
        guard !deck.status.isSounding, deck.song != nil,
              let playing = audio.decks.first(where: { $0 !== deck && $0.status == .playing }),
              !playing.endsWithoutCrossfade else { return nil }
        guard let incoming = deck.song?.bpm, let outgoing = playing.song?.bpm else { return .missingBPM }
        let a = outgoing * playing.rate, b = incoming * deck.naturalRate
        let factor = Mixer.tempoSyncFactor(outgoing: a, incoming: b)
        // Con factor 1 puede ser que ya coincidan o que estén fuera del límite.
        if factor == 1, abs(Mixer.tempoSyncFactor(outgoing: a, incoming: b, limit: .infinity) - 1) > Mixer.tempoSyncLimit { return .outOfRange }
        return .factor(factor)
    }

    /// Factor de velocidad que el tempo igualado aplica a este deck, o el que le va a aplicar cuando entre.
    /// - Si el deck ya está igualado (durante la mezcla y mientras vuelve a su velocidad), es el factor real.
    /// - Si está en espera y hay otra canción sonando, es el previsto para esa mezcla: cambia si se
    ///   mueve la velocidad de cualquiera de los dos.
    /// Devuelve nil si el tempo igualado está apagado o falta el tempo de alguna de las dos canciones.
    func mixAdjustment(for deck: Deck) -> Double? {
        guard shouldMatchTempo?() == true else { return nil }
        if deck.isTempoSynced { return deck.syncFactor }
        guard !deck.status.isSounding, let incoming = deck.song?.bpm,
              let playing = audio.decks.first(where: { $0 !== deck && $0.status == .playing }),
              !playing.endsWithoutCrossfade, let outgoing = playing.song?.bpm else { return nil }
        return Mixer.tempoSyncFactor(outgoing: outgoing * playing.rate, incoming: incoming * deck.naturalRate)
    }

    private func applyTempoSync(from outgoing: Deck, to incoming: Deck) {
        // Sin crossfade no hay tramo compartido: igualar el tempo no aporta nada.
        guard shouldMatchTempo?() == true, !outgoing.endsWithoutCrossfade, let a = outgoing.song?.bpm, let b = incoming.song?.bpm else {
            incoming.setTempoSync(1)
            return
        }
        incoming.setTempoSync(Mixer.tempoSyncFactor(outgoing: a * outgoing.rate, incoming: b * incoming.naturalRate))
    }

    private func deckStopped() {
        let shouldContinue = continueAfterStop
        continueAfterStop = false
        if let final = finalDeck, final.status == .empty {
            // Se suelta en la siguiente vuelta: al saltar de canción, el aviso para arrancar el otro deck llega después de este.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.finalDeck === final else { return }
                self.finalDeck = nil
                self.onFinalSongEnded?()
            }
        }
        // Terminó la mezcla: la canción que queda vuelve poco a poco a su velocidad.
        audio.decks.filter { $0.status.isSounding }.forEach { $0.releaseTempoSync(over: 10) }
        loadPlayers()
        // Respaldo: si la canción terminó y el otro deck quedó listo sin arrancar, se arranca.
        if shouldContinue, !holdsNext, !isAnySounding {
            if let ready = audio.decks.first(where: { $0.status.isLoadedIdle }) {
                ready.play()
                lastActive = ready
            } else if audio.decks.contains(where: { $0.status == .loading }) {
                // Todavía se está cargando la siguiente: arrancará en cuanto esté lista.
                startWhenLoaded = true
            }
        }
        persist()
        onNowPlayingChanged?()
    }

    // MARK: - Apagado por tiempo

    /// Al terminar la canción actual no arranca ninguna: por la autopausa o por el apagado por tiempo.
    var holdsNext: Bool { autopause || finalDeck != nil }

    /// La canción que suena es la última: llega a su final y la música para. Devuelve false si no suena nada.
    func finishWithCurrent() -> Bool {
        startWhenLoaded = false
        // En plena mezcla, la última es la que está entrando.
        finalDeck = audio.decks.first { $0.status == .playing } ?? soundingDeck
        return finalDeck != nil
    }

    func cancelFinish() { finalDeck = nil }

    private func dropFinish() {
        guard finalDeck != nil else { return }
        finalDeck = nil
        onFinalSongDropped?()
    }

    // MARK: - Transporte

    func play() {
        guard canPlay else { return }
        autopause = false
        startWhenLoaded = false
        let candidates: [Deck?] = isFirstPlay ? [deckA, deckB] : [lastActive, deckA, deckB]
        guard let deck = candidates.compactMap({ $0 }).first(where: { $0.status.isLoadedIdle }) else { return }
        isFirstPlay = false
        // Reanudar la última canción no quita el apagado: la que arranca pasa a ser la última.
        if finalDeck != nil { finalDeck = deck }
        deck.play()
        lastActive = deck
        onNowPlayingChanged?()
    }

    func pause() {
        guard canPause else { return }
        startWhenLoaded = false
        audio.decks.filter { $0.status == .playing }.forEach { $0.pause() }
        onNowPlayingChanged?()
    }

    func togglePlayPause() { isAnySounding ? pause() : play() }

    func next() {
        guard canNext, let sounding = soundingDeck else { return }
        sounding.next()
    }

    /// Pasa a la siguiente canción con el crossfade configurado, sin esperar al final.
    func mixNow() {
        guard canNext, let sounding = soundingDeck else { return }
        sounding.fadeNow()
    }

    func restartCurrent() { soundingDeck?.restart() }

    /// Deck que se queda al volver al comienzo: el que suena (en una mezcla, el que entra) o, si no suena nada, el que arrancaría
    /// con Reproducir. `last` es el último que sonó.
    static func deckToRewind(_ statuses: [Deck.Status], last: Int?) -> Int? {
        statuses.firstIndex(of: .playing) ?? statuses.firstIndex(of: .fading)
            ?? last.flatMap { statuses[$0].isLoadedIdle ? $0 : nil } ?? statuses.firstIndex { $0.isLoadedIdle }
    }

    /// Detiene la música y deja la canción en su comienzo, lista para arrancar con `play()`. No cuenta como otra reproducción.
    /// En plena mezcla se queda la que entra; la que salía termina ahí.
    func rewind() {
        startWhenLoaded = false
        let decks = audio.decks
        guard let index = Self.deckToRewind(decks.map(\.status), last: isFirstPlay ? nil : decks.firstIndex { $0 === lastActive }) else { return }
        let deck = decks[index]
        for other in decks where other !== deck && other.status.isSounding { other.finishNow() }
        continueAfterStop = false
        deck.pause()
        deck.setTempoSync(1)
        deck.restart()
        lastActive = deck
        isFirstPlay = false
        loadPlayers()
        persist()
        onNowPlayingChanged?()
    }

    // MARK: - Cola

    func add(_ songs: [Song], mode: AddMode, ignoreMarks: Bool = false, auto: Bool = false) {
        guard !songs.isEmpty else { return }
        let entries = songs.map { QueueEntry(song: $0, ignoreMarks: ignoreMarks, auto: auto) }
        // Lo añadido a mano queda delante de las automáticas del final; las automáticas van siempre al final.
        let end = auto ? queue.count : QueueOps.autoTailStart(queue) { $0.auto }
        switch mode {
        case .prepend: queue.insert(contentsOf: entries, at: 0)
        case .append: queue.insert(contentsOf: entries, at: end)
        case .random: queue.insert(contentsOf: QueueOps.leastPlayedFirst(entries.shuffled()) { $0.song.playCount }, at: end)
        }
        loadPlayers()
    }

    /// Cuántas canciones de la cola puso la música continua.
    var autoCount: Int { queue.filter(\.auto).count }

    /// Quita de la cola las canciones automáticas, dejando como mucho las `keep` primeras. No se puede deshacer:
    /// la música continua las repone sola.
    func removeAuto(keeping keep: Int = 0) {
        var kept = 0
        var removed: Set<UUID> = []
        for entry in queue where entry.auto {
            if kept < keep { kept += 1 } else { removed.insert(entry.id) }
        }
        guard !removed.isEmpty else { return }
        queue.removeAll { removed.contains($0.id) }
        selection.subtract(removed)
    }

    // MARK: - Calendario

    private func isAllowed(_ song: Song, at date: Date) -> Bool { allowsAuto?(song.id, date) ?? true }

    /// Segundos que le faltan a lo que está sonando (nil si no suena nada).
    private var soundingRemaining: Double? { audio.decks.filter { $0.status.isSounding }.map(\.remaining).max() }

    /// Hora aproximada a la que sonará la primera de la cola: después de lo que suena y de los decks en espera.
    private var nextStart: Date {
        let waiting = audio.decks.filter { !$0.status.isSounding }.compactMap(\.song).reduce(0.0) { $0 + SetBuilder.playSeconds($1) }
        return Date().addingTimeInterval((soundingRemaining ?? 0) + waiting)
    }

    /// Hora aproximada a la que sonará lo que se añada ahora al final de la cola.
    var queueEnd: Date { queue.reduce(nextStart) { $0.addingTimeInterval(SetBuilder.playSeconds($1.song)) } }

    /// Quita las canciones automáticas que, a la hora en que les toca, ya no estarían en sus fechas.
    func removeDisallowedAuto() {
        guard allowsAuto != nil else { return }
        let now = Date()
        // A punto de mezclar, el deck en espera se deja como está: cambiarlo dejaría un silencio.
        if soundingRemaining.map({ $0 > 40 }) ?? true {
            for deck in audio.decks where deck.isAuto && deck.status == .ready {
                if let song = deck.song, !isAllowed(song, at: now.addingTimeInterval(soundingRemaining ?? 0)) { deck.eject() }
            }
        }
        var start = nextStart
        var removed: Set<UUID> = []
        for entry in queue {
            if entry.auto, !isAllowed(entry.song, at: start) { removed.insert(entry.id) } else {
                start.addTimeInterval(SetBuilder.playSeconds(entry.song))
            }
        }
        guard !removed.isEmpty else { return }
        queue.removeAll { removed.contains($0.id) }
        selection.subtract(removed)
    }

    /// Una canción automática que el usuario mueve a mano pasa a ser suya: ya no se reemplaza ni cuenta como automática.
    private func claim(_ entries: [QueueEntry], where moved: (QueueEntry) -> Bool) -> [QueueEntry] {
        entries.map { entry in
            guard entry.auto, moved(entry) else { return entry }
            var own = entry
            own.auto = false
            return own
        }
    }

    /// Inserta canciones en una posición concreta de la cola (arrastrar desde la biblioteca).
    func insert(_ songs: [Song], at index: Int) {
        guard !songs.isEmpty else { return }
        queue.insert(contentsOf: songs.map { QueueEntry(song: $0) }, at: min(max(0, index), queue.count))
        loadPlayers()
    }

    func replaceQueue(with songs: [Song]) {
        rememberForUndo("Reemplazar la cola")
        queue = songs.map { QueueEntry(song: $0) }
        selection = []
        loadPlayers()
    }

    /// Reproducir ahora: corta lo que suena, vacía los dos decks, deja la cola solo con estas canciones
    /// y arranca la primera en cuanto termina de cargarse.
    func playNow(_ songs: [Song], auto: Bool = false) {
        guard !songs.isEmpty else { return }
        rememberForUndo("Reproducir ahora")
        dropFinish()
        audio.decks.forEach { $0.clear() }
        queue = songs.map { QueueEntry(song: $0, auto: auto) }
        selection = []
        autopause = false
        isFirstPlay = false
        startWhenLoaded = true
        loadPlayers()
        persist()
        onNowPlayingChanged?()
    }

    /// Deja el reproductor como recién abierto: corta lo que suena, vacía los dos decks y la cola.
    /// No se puede deshacer.
    func reset() {
        dropFinish()
        startWhenLoaded = false
        continueAfterStop = false
        queue = []
        selection = []
        clearUndo()
        audio.decks.forEach { $0.clear() }
        autopause = false
        isFirstPlay = true
        lastActive = nil
        queueSearch = ""
        persist()
        onNowPlayingChanged?()
    }

    private func isSelected(_ entry: QueueEntry) -> Bool { selection.contains(entry.id) }

    private var selectedIndex: Int? { queue.firstIndex(where: isSelected) }

    var hasSelection: Bool { selectedIndex != nil }
    var selectedCount: Int { queue.filter(isSelected).count }

    /// Clic en una fila: normal (solo esa), ⌘ (alterna) o ⇧ (rango desde la última seleccionada).
    func select(_ id: UUID, toggle: Bool = false, extend: Bool = false) {
        if extend, let anchor = selectedIndex, let target = queue.firstIndex(where: { $0.id == id }) {
            let range = min(anchor, target)...max(anchor, target)
            selection.formUnion(queue[range].map(\.id))
        } else if toggle {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
    }

    func moveSelected(toEnd: Bool) {
        queue = QueueOps.move(claim(queue, where: isSelected), selected: isSelected, to: toEnd ? queue.count : 0)
    }

    func moveSelected(by delta: Int) {
        queue = QueueOps.shift(claim(queue, where: isSelected), selected: isSelected, by: delta)
    }

    /// Mueve las filas seleccionadas para que queden delante de la fila `index` (arrastre).
    func moveSelected(to index: Int) {
        queue = QueueOps.move(claim(queue, where: isSelected), selected: isSelected, to: index)
    }

    func removeSelected() {
        guard let first = selectedIndex else { return }
        let count = selectedCount
        rememberForUndo(count == 1 ? "Quitar canción" : "Quitar \(count) canciones")
        queue.removeAll(where: isSelected)
        selection = queue.indices.contains(first) ? [queue[first].id] : []
    }

    /// Quita una fila concreta de la cola (control remoto).
    func remove(entry id: UUID) {
        guard queue.contains(where: { $0.id == id }) else { return }
        rememberForUndo("Quitar canción")
        queue.removeAll { $0.id == id }
        selection.remove(id)
    }

    /// Mueve una fila concreta para que quede delante de la fila `index` (control remoto).
    func move(entry id: UUID, to index: Int) {
        guard queue.contains(where: { $0.id == id }) else { return }
        queue = QueueOps.move(claim(queue) { $0.id == id }, selected: { $0.id == id }, to: min(max(0, index), queue.count))
    }

    func clear() {
        guard !queue.isEmpty else { return }
        rememberForUndo("Vaciar la cola")
        queue = []
        selection = []
    }

    /// Baraja la cola; con `afterSelection`, solo lo que está después de la fila seleccionada.
    func shuffle(afterSelection: Bool) {
        guard queue.count > 1 else { return }
        rememberForUndo("Revolver")
        if afterSelection, let i = selectedIndex, i + 1 < queue.count {
            let tail = queue[(i + 1)...].shuffled()
            queue.replaceSubrange((i + 1)..., with: tail)
        } else {
            queue.shuffle()
        }
    }

    // MARK: - Deshacer

    var canUndo: Bool { undoLabel != nil }

    private func rememberForUndo(_ label: String) {
        undoSnapshot = queue
        undoLabel = label
    }

    private func clearUndo() {
        undoSnapshot = nil
        if undoLabel != nil { undoLabel = nil }
    }

    /// Devuelve la cola al estado anterior a la última operación destructiva.
    func undo() {
        guard let snapshot = undoSnapshot else { return }
        clearUndo()
        queue = snapshot
        selection = []
        loadPlayers()
    }

    // MARK: - Persistencia

    private static let savedKey = "mixer.savedQueue"

    /// Guarda las canciones de los decks y de la cola para recuperarlas si la app se cierra.
    private func persist() {
        guard !restoring else { return }
        var items: [[String: Any]] = []
        for deck in audio.decks {
            if let song = deck.song { items.append(["id": Int(song.id), "full": false, "auto": deck.isAuto]) }
        }
        items += queue.map { ["id": Int($0.song.id), "full": $0.ignoreMarks, "auto": $0.auto] }
        UserDefaults.standard.set(items, forKey: Self.savedKey)
    }

    /// Recupera la cola de la sesión anterior. Las dos primeras canciones vuelven a los decks.
    func restoreSaved(lookup: (Int64) -> Song?) -> Int {
        guard queue.isEmpty, let items = UserDefaults.standard.array(forKey: Self.savedKey) as? [[String: Any]] else { return 0 }
        let entries: [QueueEntry] = items.compactMap { item in
            guard let id = item["id"] as? Int, let song = lookup(Int64(id)) else { return nil }
            let auto = item["auto"] as? Bool ?? false
            // La app pudo cerrarse otro día: las automáticas que ya no están en sus fechas no vuelven.
            if auto, !isAllowed(song, at: Date()) { return nil }
            return QueueEntry(song: song, ignoreMarks: item["full"] as? Bool ?? false, auto: auto)
        }
        guard !entries.isEmpty else { return 0 }
        restoring = true
        queue = entries
        restoring = false
        loadPlayers()
        return entries.count
    }

    /// Carga la fila seleccionada de la cola en un deck. Si el deck tenía canción, ocupa su lugar.
    func loadSelected(into deck: Deck) {
        guard let i = selectedIndex, !deck.status.isSounding, deck.status != .loading else { return }
        let entry = queue.remove(at: i)
        selection.remove(entry.id)
        if let previous = deck.takeSong() {
            queue.insert(QueueEntry(song: previous.song, ignoreMarks: previous.ignoreMarks), at: min(i, queue.count))
        }
        deck.load(entry.song, ignoreMarks: entry.ignoreMarks)
    }

    /// Carga una canción de la biblioteca en un deck. Si estaba ocupado, la anterior va al inicio de la cola.
    func load(_ song: Song, into deck: Deck) {
        guard !deck.status.isSounding, deck.status != .loading else { return }
        if let previous = deck.takeSong() {
            queue.insert(QueueEntry(song: previous.song, ignoreMarks: previous.ignoreMarks), at: 0)
        }
        deck.load(song)
    }

    func canLoad(into deck: Deck) -> Bool { !deck.status.isSounding && deck.status != .loading }

    /// Deck donde va lo que debe sonar a continuación: el que no está activo (el A si no hay nada cargado).
    /// Nil si ese deck no admite carga ahora, por estar en plena mezcla o cargando.
    var deckForNext: Deck? {
        let target = activeDeck.map { other(than: $0) } ?? deckA
        return canLoad(into: target) ? target : nil
    }

    /// Carga una fila concreta de la cola en un deck (control remoto). Si el deck tenía canción, pasa a la cola:
    /// al lugar de la fila o, con `previousFirst`, al principio.
    func load(entry id: UUID, into deck: Deck, previousFirst: Bool = false) {
        guard let i = queue.firstIndex(where: { $0.id == id }), canLoad(into: deck) else { return }
        let entry = queue.remove(at: i)
        selection.remove(id)
        if let previous = deck.takeSong() {
            queue.insert(QueueEntry(song: previous.song, ignoreMarks: previous.ignoreMarks), at: previousFirst ? 0 : min(i, queue.count))
        }
        deck.load(entry.song, ignoreMarks: entry.ignoreMarks)
    }

    /// Primer deck disponible para cargar: el primero vacío; si no hay, el primero que no esté sonando ni cargando.
    var firstAvailableDeck: Deck? {
        let decks = [deckA, deckB]
        return decks.first { $0.status == .empty } ?? decks.first { canLoad(into: $0) }
    }

    /// Carga una fila de la cola en el primer deck disponible (doble clic en la cola).
    /// Si el deck tenía canción, pasa al principio de la cola.
    func loadIntoFirstAvailableDeck(entry id: UUID) {
        guard let deck = firstAvailableDeck else { return }
        load(entry: id, into: deck, previousFirst: true)
    }

    /// La fila comparte algún artista con la inmediatamente anterior.
    func repeatsArtist(at index: Int) -> Bool {
        guard index > 0, queue.indices.contains(index) else { return false }
        let previous = Set(queue[index - 1].song.artists.map(\.id))
        return queue[index].song.artists.contains { previous.contains($0.id) }
    }

    /// Hora estimada en que termina toda la cola.
    var estimatedEnd: Date? {
        guard !queue.isEmpty else { return nil }
        let total = queue.reduce(0.0) { $0 + Double($1.song.duration) } + deckA.remaining + deckB.remaining
        return Date().addingTimeInterval(total)
    }

    // MARK: - Búsqueda en la cola

    var searchMatches: [UUID] {
        let query = queueSearch.trimmed.normalizedForSearch
        guard !query.isEmpty else { return [] }
        return queue.filter { $0.song.searchKey.contains(query) }.map(\.id)
    }

    func stepSearch(_ delta: Int) {
        let matches = searchMatches
        guard !matches.isEmpty else { return }
        searchIndex = ((searchIndex + delta) % matches.count + matches.count) % matches.count
        selection = [matches[searchIndex]]
    }

    func selectFirstMatch() {
        if let first = searchMatches.first { selection = [first] }
    }

    // MARK: - Sincronización con la biblioteca

    func songUpdated(_ song: Song) {
        for i in queue.indices where queue[i].song.id == song.id { queue[i].song = song }
        audio.decks.forEach { $0.updateSong(song) }
    }

    /// Pone al día las canciones de la cola y de los decks con lo que hay ahora en la biblioteca.
    /// Hace falta cuando cambia algo que no es de una canción concreta: renombrar un artista o una
    /// etiqueta afecta a todas las canciones que lo usan.
    func refreshSongs(lookup: (Int64) -> Song?) {
        var updated = queue
        var changed = false
        for index in updated.indices {
            if let fresh = lookup(updated[index].song.id), fresh != updated[index].song {
                updated[index].song = fresh
                changed = true
            }
        }
        // Una sola asignación: la cola se guarda y avisa una vez, no por cada canción.
        if changed { queue = updated }
        for deck in audio.decks {
            guard let song = deck.song, let fresh = lookup(song.id) else { continue }
            // Las marcas de un deck que suena no cambian a mitad de canción: no cuentan como diferencia.
            var comparable = fresh
            comparable.start = song.start
            comparable.end = song.end
            if comparable != song { deck.updateSong(fresh) }
        }
    }

    func songDeleted(_ id: Int64) {
        queue.removeAll { $0.song.id == id }
        undoSnapshot?.removeAll { $0.song.id == id }
    }

    /// Deck que tiene cargada la canción, si lo hay.
    func deck(holding id: Int64) -> Deck? { audio.decks.first { $0.song?.id == id } }
}
