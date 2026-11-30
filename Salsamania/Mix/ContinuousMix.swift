import Foundation

/// Música continua: elige canciones para rellenar la cola cuando se vacía, por tandas de una misma
/// etiqueta. La etiqueta de cada tanda se sortea según los pesos que define el usuario.
enum ContinuousMix {
    /// Tanda en curso: su etiqueta y cuántas canciones le faltan.
    struct Run: Equatable {
        var tagID: Int64?
        var remaining = 0
    }

    /// Cuántas canciones se añaden cada vez que la cola se vacía.
    static let batch = 5

    /// Elige hasta `count` canciones de `songs`, que debe llegar ya barajado: aquí el orden de entrada desempata.
    /// - `weights`: peso de cada etiqueta; 0 o ausente significa que no suena.
    /// - `run`: tanda en curso; se actualiza para que la siguiente llamada continúe donde quedó esta.
    /// - `startTag`: etiqueta con la que arranca la primera tanda (la de la canción que suena), si tiene peso.
    /// - `lastArtists`: artistas de la canción anterior, para no repetir artista seguido si hay alternativa.
    static func pick(count: Int, from songs: [Song], weights: [Int64: Int], runLength: Int, run: inout Run, startTag: Int64? = nil,
                     lastArtists: Set<Int64> = [], preferLeastPlayed: Bool = true,
                     random: () -> Double = { Double.random(in: 0..<1) }) -> [Song] {
        var pool = songs
        if preferLeastPlayed {
            pool = pool.enumerated().sorted { ($0.element.playCount, $0.offset) < ($1.element.playCount, $1.offset) }.map(\.element)
        }
        var last = lastArtists
        var result: [Song] = []
        func has(_ tag: Int64) -> Bool { pool.contains { $0.tags.contains { $0.id == tag } } }

        while result.count < count {
            // Empieza otra tanda si la actual terminó o su etiqueta se quedó sin canciones.
            if run.remaining <= 0 || !(run.tagID.map(has) ?? false) {
                let options = weights.filter { $0.value > 0 && has($0.key) }.sorted { $0.key < $1.key }
                guard !options.isEmpty else { break }
                let tag: Int64
                if run.tagID == nil, let startTag, options.contains(where: { $0.key == startTag }) {
                    tag = startTag
                } else {
                    // No se repite la etiqueta de la tanda anterior si hay otra con peso.
                    var choices = options
                    if choices.count > 1, let previous = run.tagID { choices.removeAll { $0.key == previous } }
                    var point = random() * Double(choices.reduce(0) { $0 + $1.value })
                    var chosen = choices[choices.count - 1].key
                    for choice in choices {
                        point -= Double(choice.value)
                        if point < 0 {
                            chosen = choice.key
                            break
                        }
                    }
                    tag = chosen
                }
                run = Run(tagID: tag, remaining: max(1, runLength))
            }
            guard let tag = run.tagID else { break }
            let candidates = pool.indices.filter { pool[$0].tags.contains { $0.id == tag } }
            guard let first = candidates.first else { break }
            let index = candidates.first { i in !pool[i].artists.contains { last.contains($0.id) } } ?? first
            let song = pool.remove(at: index)
            result.append(song)
            run.remaining -= 1
            last = Set(song.artists.map(\.id))
        }
        return result
    }
}

/// Ajustes y estado de la música continua. Se guardan entre sesiones, salvo la tanda en curso.
@Observable
final class ContinuousPlay {
    private static let enabledKey = "continuous.enabled"
    private static let runKey = "continuous.runLength"
    private static let weightsKey = "continuous.weights"

    /// Con esto activado, la cola se rellena sola cuando se vacía mientras suena música.
    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            run = ContinuousMix.Run()
            onChange?()
        }
    }

    /// Canciones seguidas de una misma etiqueta antes de sortear otra (1…10).
    var runLength: Int { didSet { UserDefaults.standard.set(runLength, forKey: Self.runKey) } }

    /// Pesos que el usuario cambió a mano. Las demás etiquetas usan el valor por defecto.
    private(set) var customWeights: [Int64: Int]

    @ObservationIgnored var run = ContinuousMix.Run()
    @ObservationIgnored var onChange: (() -> Void)?

    static let maxWeight = 5

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: Self.enabledKey)
        let saved = defaults.integer(forKey: Self.runKey)
        runLength = saved == 0 ? 4 : min(10, max(1, saved))
        let stored = defaults.dictionary(forKey: Self.weightsKey) as? [String: Int] ?? [:]
        customWeights = Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in Int64(key).map { ($0, min(Self.maxWeight, max(0, value))) } })
    }

    /// Peso de una etiqueta: el elegido a mano o, si no, 1 (0 para las excluidas en Ajustes).
    func weight(for tagID: Int64, excluded: Set<Int64>) -> Int {
        customWeights[tagID] ?? (excluded.contains(tagID) ? 0 : 1)
    }

    func setWeight(_ value: Int, for tagID: Int64) {
        customWeights[tagID] = min(Self.maxWeight, max(0, value))
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: customWeights.map { (String($0.key), $0.value) }), forKey: Self.weightsKey)
    }
}
