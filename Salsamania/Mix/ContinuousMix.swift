import Foundation

/// Música continua: elige las canciones automáticas que la cola lleva siempre al final. Va por vueltas: en cada una,
/// a cada género con canciones le toca una tanda seguida del tamaño que el usuario le puso en el ambiente.
enum ContinuousMix {
    /// Dónde va la música continua: la tanda en curso y los géneros que faltan en la vuelta.
    struct Run: Equatable {
        var tagID: Int64?
        var remaining = 0
        /// Géneros que todavía no han tenido su tanda en esta vuelta, en el orden en que les toca.
        var pending: [Int64] = []
    }

    /// Canciones automáticas que la cola lleva por adelantado si no se ha cambiado en Ajustes, y sus límites.
    static let defaultAhead = 5
    static let aheadRange = 1...10

    /// Elige hasta `count` canciones de `songs`, que debe llegar ya barajado: aquí el orden de entrada desempata.
    /// - `sizes`: canciones por tanda de cada etiqueta; 0 o ausente significa que no suena.
    /// - `run`: estado de la vuelta; se actualiza para que la siguiente llamada continúe donde quedó esta.
    /// - `startTag`: etiqueta con la que arranca la primera vuelta (la de la canción que suena), si tiene tanda.
    /// - `lastArtists`: artistas de la canción anterior, para no repetir artista seguido si hay alternativa.
    /// - `shuffle`: baraja el orden de los géneros al empezar cada vuelta.
    static func pick(count: Int, from songs: [Song], sizes: [Int64: Int], run: inout Run, startTag: Int64? = nil,
                     lastArtists: Set<Int64> = [], preferLeastPlayed: Bool = true,
                     shuffle: ([Int64]) -> [Int64] = { $0.shuffled() }) -> [Song] {
        var pool = songs
        if preferLeastPlayed {
            pool = pool.enumerated().sorted { ($0.element.playCount, $0.offset) < ($1.element.playCount, $1.offset) }.map(\.element)
        }
        var last = lastArtists
        var result: [Song] = []
        func has(_ tag: Int64) -> Bool { pool.contains { $0.tags.contains { $0.id == tag } } }
        func plays(_ tag: Int64) -> Bool { (sizes[tag] ?? 0) > 0 && has(tag) }

        while result.count < count {
            // Empieza otra tanda si la actual terminó o su género se quedó sin canciones.
            if run.remaining <= 0 || !(run.tagID.map(plays) ?? false) {
                run.pending.removeAll { !plays($0) }
                if run.pending.isEmpty {
                    // Vuelta nueva: todos los géneros con tanda y con canciones, en orden barajado.
                    var order = shuffle(sizes.keys.filter(plays).sorted())
                    guard !order.isEmpty else { break }
                    if run.tagID == nil, let startTag, let index = order.firstIndex(of: startTag) {
                        order.insert(order.remove(at: index), at: 0)
                    } else if order.count > 1, order[0] == run.tagID {
                        // No se repite el género que cerró la vuelta anterior.
                        order.append(order.removeFirst())
                    }
                    run.pending = order
                }
                let tag = run.pending.removeFirst()
                run.tagID = tag
                run.remaining = max(1, sizes[tag] ?? 1)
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

/// Ambiente: cuántas canciones seguidas le tocan a cada etiqueta en cada vuelta. Lo usan la música continua y la Autosesión.
struct Ambience: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    /// Canciones por tanda puestas a mano, por id de etiqueta (0…10). El nombre viene de cuando eran pesos de un sorteo.
    var weights: [String: Int] = [:]
    /// Ya no se usa (era el tamaño único de tanda del sorteo). Se conserva para leer los ambientes guardados.
    var runLength = 4
    /// Las etiquetas sin peso propio entran con 1 (0 si están excluidas en Ajustes). Si es falso, entran con 0:
    /// así una etiqueta nueva no se cuela en un ambiente pensado para un solo género.
    var includesNewTags = false
    /// «Solo estas etiquetas»: una canción solo entra si todas sus etiquetas suenan en el ambiente. Así «salsa»
    /// no trae las que también son «salsa romántica» si esa está en 0. Opcional para leer los ambientes guardados.
    var onlyItsTags: Bool?
    var exclusive: Bool { onlyItsTags ?? false }
    /// Canciones que este ambiente nunca elige (se marcan en la Info de cada canción). Opcional para leer los ambientes guardados.
    var excludedSongs: Set<Int64>?

    func excludes(_ songID: Int64) -> Bool { excludedSongs?.contains(songID) ?? false }

    static let maxWeight = 10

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

    /// Con esto activado, la cola lleva siempre al final unas cuantas canciones automáticas mientras suena música.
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
            onAmbienceChange?()
        }
    }

    @ObservationIgnored var run = ContinuousMix.Run()
    @ObservationIgnored var onChange: (() -> Void)?
    /// Se llama al pasar a otro ambiente, para cambiar las automáticas que aún no han sonado.
    @ObservationIgnored var onAmbienceChange: (() -> Void)?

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

    func setExclusive(_ value: Bool, in id: String) {
        change(id) { $0.onlyItsTags = value }
    }

    /// Excluye o vuelve a incluir una canción en un ambiente.
    func setExcluded(_ excluded: Bool, song songID: Int64, in id: String) {
        guard ambiences.first(where: { $0.id == id })?.excludes(songID) != excluded else { return }
        change(id) { ambience in
            var songs = ambience.excludedSongs ?? []
            if excluded { songs.insert(songID) } else { songs.remove(songID) }
            ambience.excludedSongs = songs
        }
    }

    /// Vuelve a incluir todas las canciones excluidas de un ambiente.
    func clearExcluded(in id: String) {
        change(id) { $0.excludedSongs = nil }
    }

    func setWeight(_ value: Int, for tagID: Int64, in id: String) {
        change(id) { $0.weights[String(tagID)] = min(Ambience.maxWeight, max(0, value)) }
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
        var copy = Ambience(name: name.trimmed.isEmpty ? "\(source.name) (copia)" : name.trimmed,
                            weights: Dictionary(uniqueKeysWithValues: fixed.map { (String($0.key), $0.value) }),
                            runLength: source.runLength, includesNewTags: false)
        copy.excludedSongs = source.excludedSongs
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
