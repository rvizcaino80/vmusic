import Foundation

/// Hora Loca: fragmentos cortos de canciones movidas, con mezclas rápidas y el tempo subiendo de principio a fin.
/// Aquí van las decisiones puras (qué canciones, en qué orden y qué fragmento), sin audio ni biblioteca.
enum PartyMix {
    struct Options: Equatable {
        /// Duración total aproximada, en minutos.
        var minutes = 30
        /// Segundos de cada canción.
        var clipSeconds = 75
        /// Segundos de mezcla entre fragmentos.
        var fade = 3
    }

    static let minutesRange = 10...90
    static let clipRange = 30...150
    static let fadeRange = 1...6
    /// Un fragmento puesto a mano más corto que esto no se usa: no daría tiempo a cargar el siguiente.
    static let minimumClip = 10.0

    /// El tempo detectado puede salir al doble o a la mitad: se lleva a un mismo rango (80–160) para poder comparar.
    static func tempo(_ bpm: Double?) -> Double? {
        guard var value = bpm, value > 0, value.isFinite else { return nil }
        while value < 80 { value *= 2 }
        while value >= 160 { value /= 2 }
        return value
    }

    // MARK: - Elección y orden

    /// Lo que suena un fragmento hasta que entra el siguiente.
    static func airtime(length: Double, rate: Double, fade: Double) -> Double { max(1, length / max(0.1, rate) - fade) }

    /// Fragmento puesto a mano, si es válido para la duración de la canción.
    static func manualClip(_ song: Song, duration: Double? = nil) -> (start: Double, end: Double)? {
        guard let start = song.partyStart, let end = song.partyEnd else { return nil }
        let limit = min(end, duration ?? Double(song.duration))
        return start >= 0 && limit - start >= minimumClip ? (start, limit) : nil
    }

    /// Lo que durará el fragmento de una canción, antes de saber cuál es.
    static func expectedLength(_ song: Song, options: Options) -> Double {
        if let manual = manualClip(song) { return manual.end - manual.start }
        return min(Double(options.clipSeconds), SetBuilder.playSeconds(song))
    }

    /// Elige canciones hasta completar la duración y las ordena de menor a mayor tempo.
    /// Van primero las que no han sonado en la sesión y, entre ellas, las más rápidas; ninguna se repite.
    /// `songs` debe llegar ya barajado: el orden de entrada decide entre las candidatas.
    static func choose(from songs: [Song], played: Set<Int64>, options: Options, rate: (Song) -> Double = { _ in 1 }) -> [Song] {
        let usable = songs.filter { expectedLength($0, options: options) >= minimumClip }
        let target = Double(options.minutes) * 60
        let needed = Int((target / airtime(length: Double(options.clipSeconds), rate: 1, fade: Double(options.fade))).rounded(.up))
        let fresh = usable.filter { !played.contains($0.id) }
        // Con variedad de sobra se queda la mitad más rápida, sin ir siempre a las mismas.
        let quick = Set(fresh.sorted { (tempo($0.bpm) ?? 0) > (tempo($1.bpm) ?? 0) }.prefix(needed * 2).map(\.id))
        let candidates = fresh.filter { quick.contains($0.id) } + fresh.filter { !quick.contains($0.id) } + usable.filter { played.contains($0.id) }

        var chosen: [Song] = []
        var total = 0.0
        for song in candidates {
            guard total < target else { break }
            chosen.append(song)
            total += airtime(length: expectedLength(song, options: options), rate: rate(song), fade: Double(options.fade))
        }
        return arrange(chosen)
    }

    /// De menor a mayor tempo, sin repetir artista seguido si hay otra de tempo cercano. Las que no tienen tempo van hacia la mitad.
    static func arrange(_ songs: [Song]) -> [Song] {
        let known = songs.compactMap { tempo($0.bpm) }.sorted()
        let middle = known.isEmpty ? 0 : known[known.count / 2]
        var rest = songs.enumerated().sorted {
            (tempo($0.element.bpm) ?? middle, $0.offset) < (tempo($1.element.bpm) ?? middle, $1.offset)
        }.map(\.element)
        var result: [Song] = []
        while !rest.isEmpty {
            let last = Set(result.last?.artists.map(\.id) ?? [])
            let index = rest.prefix(4).firstIndex { song in !song.artists.contains { last.contains($0.id) } } ?? 0
            result.append(rest.remove(at: index))
        }
        return result
    }

    // MARK: - Fragmento

    /// Fragmento de una canción: el puesto a mano o, si no hay, el que propone la app.
    static func clip(for song: Song, peaks: [Float], seconds: Double) -> SongClip? {
        guard !peaks.isEmpty else { return nil }
        let duration = Double(peaks.count) / AudioAnalysis.peaksPerSecond
        if let manual = manualClip(song, duration: duration) { return SongClip(start: manual.start, end: manual.end) }
        return suggest(peaks: peaks, from: song.start ?? 0, to: song.end ?? duration, length: seconds)
    }

    /// Tramo con más fuerza de la canción, empezando donde la música sube. Es una estimación por volumen: no reconoce coros.
    /// - `peaks`: amplitud de la canción (0…1), a `rate` valores por segundo.
    static func suggest(peaks: [Float], rate: Double = AudioAnalysis.peaksPerSecond, from lower: Double = 0, to upper: Double = .infinity,
                        length: Double) -> SongClip? {
        let duration = Double(peaks.count) / rate
        var low = min(max(0, lower), duration), high = min(upper, duration)
        if high - low < 1 { (low, high) = (0, duration) }
        guard high - low >= 1 else { return nil }
        guard high - low > length + 1 else { return SongClip(start: low, end: high) }

        // Fuerza media de cada segundo.
        let step = max(1, Int(rate))
        let energy: [Double] = stride(from: 0, to: peaks.count, by: step).map { i in
            let slice = peaks[i..<min(peaks.count, i + step)]
            return slice.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(slice.count)
        }
        var sums = [0.0]
        for value in energy { sums.append(sums[sums.count - 1] + value) }
        func mean(_ a: Int, _ b: Int) -> Double {
            let a = max(0, a), b = min(energy.count, b)
            return b > a ? (sums[b] - sums[a]) / Double(b - a) : 0
        }

        let window = Int(length.rounded(.up))
        let first = Int(low.rounded(.up)), last = max(first, Int((high - length).rounded(.down)))
        let top = max(1e-9, (first...last).map { mean($0, $0 + window) }.max() ?? 0)
        // En canciones con volumen muy parejo casi todos los tramos empatan: se prefiere el que cae poco después de la mitad,
        // que es donde suele estar lo más animado.
        func score(_ s: Int) -> Double {
            let center = (Double(s) + length / 2 - low) / (high - low)
            return mean(s, s + window) / top + 0.08 * exp(-pow((center - 0.6) / 0.25, 2))
        }
        let best = (first...last).max { score($0) < score($1) } ?? first

        // Cerca de ahí, el segundo en que la música sube más.
        func rise(_ s: Int) -> Double { mean(s, s + 4) - mean(s - 4, s) }
        let near = max(first, best - 6)...min(last, best + 6)
        let entry = near.max { rise($0) < rise($1) } ?? best
        let start = rise(entry) > 0.02 * top ? entry : best

        // Y dentro de ese segundo, justo antes del golpe más marcado, para no entrar a mitad de una nota.
        let from = max(1, Int((Double(start) - 0.5) * rate)), to = min(peaks.count - 1, Int((Double(start) + 0.5) * rate))
        var exact = Double(start)
        if from < to, let hit = (from...to).max(by: { peaks[$0] - peaks[$0 - 1] < peaks[$1] - peaks[$1 - 1] }) {
            exact = Double(hit) / rate - 0.02
        }
        exact = min(max(low, exact), high - length)
        return SongClip(start: exact, end: exact + length)
    }
}

/// Ajustes de la Hora Loca (se guardan) y estado de su preparación.
@Observable
final class PartyHour {
    private static let optionsKey = "party.options"
    private static let ambienceKey = "party.ambience"

    var options: PartyMix.Options {
        didSet { UserDefaults.standard.set([options.minutes, options.clipSeconds, options.fade], forKey: Self.optionsKey) }
    }
    /// Ambiente del que salen las canciones; vacío mientras no se elija uno.
    var ambienceID: String { didSet { UserDefaults.standard.set(ambienceID, forKey: Self.ambienceKey) } }
    /// Se están buscando los fragmentos.
    private(set) var preparing = false
    @ObservationIgnored private var generation = 0

    init() {
        var options = PartyMix.Options()
        if let saved = UserDefaults.standard.array(forKey: Self.optionsKey) as? [Int], saved.count == 3 {
            func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(range.upperBound, max(range.lowerBound, value)) }
            options = .init(minutes: clamp(saved[0], PartyMix.minutesRange), clipSeconds: clamp(saved[1], PartyMix.clipRange),
                            fade: clamp(saved[2], PartyMix.fadeRange))
        }
        self.options = options
        ambienceID = UserDefaults.standard.string(forKey: Self.ambienceKey) ?? ""
    }

    /// El ambiente elegido; si no hay, uno que se llame «Hora Loca» y, si tampoco, el que está en uso.
    func ambience(in continuous: ContinuousPlay) -> Ambience {
        continuous.ambiences.first { $0.id == ambienceID }
            ?? continuous.ambiences.first { $0.name.normalizedForSearch.contains("hora loca") }
            ?? continuous.active
    }

    /// Busca el fragmento de cada canción sin bloquear la ventana. `done` recibe, en orden, las que se pudieron leer.
    func prepare(_ songs: [Song], done: @escaping ([(song: Song, clip: SongClip)]) -> Void) {
        generation += 1
        let current = generation
        let seconds = Double(options.clipSeconds)
        preparing = true
        let work = OperationQueue()
        // Pocas a la vez: puede haber música sonando.
        work.maxConcurrentOperationCount = 3
        work.qualityOfService = .userInitiated
        let lock = NSLock()
        var clips: [Int64: SongClip] = [:]
        for song in songs {
            work.addOperation {
                let clip = PartyMix.clip(for: song, peaks: AudioAnalysis.peaks(for: song), seconds: seconds)
                lock.lock()
                clips[song.id] = clip
                lock.unlock()
            }
        }
        work.addBarrierBlock { [weak self] in
            lock.lock()
            let found = clips
            lock.unlock()
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.preparing = false
                done(songs.compactMap { song in found[song.id].map { (song, $0) } })
            }
        }
    }

    /// Descarta la preparación en curso (empezó otra sesión).
    func cancel() {
        generation += 1
        preparing = false
    }
}
