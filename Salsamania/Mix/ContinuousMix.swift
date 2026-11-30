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

/// Ambiente: un juego de pesos por etiqueta con su tamaño de tanda. Lo usan la música continua y Automix.
struct Ambience: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    /// Pesos puestos a mano, por id de etiqueta (0…5).
    var weights: [String: Int] = [:]
    /// Canciones seguidas de una misma etiqueta antes de sortear otra (1…10).
    var runLength = 4
    /// Las etiquetas sin peso propio entran con 1 (0 si están excluidas en Ajustes). Si es falso, entran con 0:
    /// así una etiqueta nueva no se cuela en un ambiente pensado para un solo género.
    var includesNewTags = false

    static let maxWeight = 5

    func weight(for tagID: Int64, excluded: Set<Int64>) -> Int {
        weights[String(tagID)] ?? (includesNewTags && !excluded.contains(tagID) ? 1 : 0)
    }
}

/// Ajustes y estado de la música continua: si está activa, los ambientes guardados y cuál se usa.
/// Todo se guarda entre sesiones, salvo la tanda en curso.
@Observable
final class ContinuousPlay {
    private static let enabledKey = "continuous.enabled"
    private static let ambiencesKey = "continuous.ambiences"
    private static let activeKey = "continuous.active"
    // Claves de la versión anterior, con un único juego de pesos.
    private static let legacyRunKey = "continuous.runLength"
    private static let legacyWeightsKey = "continuous.weights"

    /// Con esto activado, la cola se rellena sola cuando se vacía mientras suena música.
    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            run = ContinuousMix.Run()
            onChange?()
        }
    }

    /// Ambientes guardados. Siempre hay al menos uno.
    private(set) var ambiences: [Ambience] { didSet { persist() } }

    /// Ambiente del que salen las canciones.
    var activeID: String {
        didSet {
            guard activeID != oldValue else { return }
            UserDefaults.standard.set(activeID, forKey: Self.activeKey)
            run = ContinuousMix.Run()
        }
    }

    @ObservationIgnored var run = ContinuousMix.Run()
    @ObservationIgnored var onChange: (() -> Void)?

    var active: Ambience { ambiences.first { $0.id == activeID } ?? ambiences[0] }

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: Self.enabledKey)
        var loaded: [Ambience] = []
        if let data = defaults.data(forKey: Self.ambiencesKey), let saved = try? JSONDecoder().decode([Ambience].self, from: data) {
            loaded = saved
        }
        if loaded.isEmpty {
            // Primera vez: los pesos que hubiera de la versión anterior pasan a ser el ambiente «Variado».
            let legacy = defaults.dictionary(forKey: Self.legacyWeightsKey) as? [String: Int] ?? [:]
            let length = defaults.integer(forKey: Self.legacyRunKey)
            loaded = [Ambience(name: "Variado", weights: legacy.mapValues { min(Ambience.maxWeight, max(0, $0)) },
                               runLength: length == 0 ? 4 : min(10, max(1, length)), includesNewTags: true)]
        }
        ambiences = loaded
        let saved = defaults.string(forKey: Self.activeKey) ?? ""
        activeID = loaded.contains { $0.id == saved } ? saved : loaded[0].id
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(ambiences) { UserDefaults.standard.set(data, forKey: Self.ambiencesKey) }
    }

    private func change(_ id: String, _ edit: (inout Ambience) -> Void) {
        guard let index = ambiences.firstIndex(where: { $0.id == id }) else { return }
        edit(&ambiences[index])
    }

    func setWeight(_ value: Int, for tagID: Int64, in id: String) {
        change(id) { $0.weights[String(tagID)] = min(Ambience.maxWeight, max(0, value)) }
    }

    func setRunLength(_ value: Int, in id: String) {
        change(id) { $0.runLength = min(10, max(1, value)) }
        if id == activeID { run = ContinuousMix.Run() }
    }

    func rename(_ id: String, to name: String) {
        guard !name.trimmed.isEmpty else { return }
        change(id) { $0.name = name.trimmed }
    }

    /// Crea un ambiente copiando los pesos de otro. Los pesos quedan fijados etiqueta por etiqueta
    /// (`fixed` trae el peso efectivo de cada una), para que la copia no cambie al crear etiquetas nuevas.
    @discardableResult
    func duplicate(_ id: String, name: String, fixed: [Int64: Int]) -> String {
        let source = ambiences.first { $0.id == id } ?? active
        let copy = Ambience(name: name.trimmed.isEmpty ? "\(source.name) (copia)" : name.trimmed,
                            weights: Dictionary(uniqueKeysWithValues: fixed.map { (String($0.key), $0.value) }),
                            runLength: source.runLength, includesNewTags: false)
        ambiences.append(copy)
        return copy.id
    }

    /// Elimina un ambiente. El último no se puede eliminar; si era el activo, pasa a serlo el primero.
    func remove(_ id: String) {
        guard ambiences.count > 1 else { return }
        ambiences.removeAll { $0.id == id }
        if activeID == id { activeID = ambiences[0].id }
    }
}
