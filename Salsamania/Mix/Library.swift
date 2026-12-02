import Foundation

enum MatchMode: String { case any, all }

enum SongSort: String { case name, artist, duration, playCount, createdAt, bpm, key }

/// Biblioteca en memoria más el estado de filtros de la tabla.
@Observable
final class Library {
    private(set) var songs: [Song] = []
    private(set) var artists: [Artist] = [] {
        didSet { Metadata.knownGroups = artists.map(\.name).filter { Metadata.splitParts($0).count > 1 } }
    }
    private(set) var tags: [Tag] = []
    private(set) var songsByID: [Int64: Song] = [:]
    /// Canciones que pasan los filtros, ya ordenadas. Se recalcula solo cuando cambia algo.
    private(set) var filtered: [Song] = []
    /// Canciones cuyo archivo de audio no está en la carpeta de música.
    private(set) var missingFiles: Set<Int64> = []

    // Se guardan los deseleccionados: lo nuevo queda seleccionado por defecto.
    var deselectedArtists: Set<Int64> { didSet { changed() } }
    var deselectedTags: Set<Int64> { didSet { changed() } }
    /// Artistas y etiquetas marcados como «sin»: cualquier canción que los tenga queda fuera de la lista,
    /// aunque entre por otro artista u otra etiqueta. Es distinto de desmarcar, que solo deja de incluir.
    var rejectedArtists: Set<Int64> { didSet { changed() } }
    var rejectedTags: Set<Int64> { didSet { changed() } }
    /// Se llama cada vez que la biblioteca se vuelve a leer de la base de datos.
    @ObservationIgnored var onReload: (() -> Void)?
    var artistMode: MatchMode { didSet { changed() } }
    var tagMode: MatchMode { didSet { changed() } }
    var search: String { didSet { changed() } }
    var sort: SongSort { didSet { changed() } }
    var ascending: Bool { didSet { changed() } }

    @ObservationIgnored var onError: ((Error) -> Void)?
    @ObservationIgnored private var searchKeys: [Int64: String] = [:]
    @ObservationIgnored private var artistKeys: [Int64: String] = [:]
    @ObservationIgnored private var ready = false
    @ObservationIgnored private let db: Database
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let defaults = UserDefaults.standard

    init(db: Database, settings: AppSettings) {
        self.db = db
        self.settings = settings
        deselectedArtists = Set((defaults.array(forKey: "lib.deselectedArtists") as? [Int] ?? []).map(Int64.init))
        if let saved = defaults.array(forKey: "lib.deselectedTags") as? [Int] {
            deselectedTags = Set(saved.map(Int64.init))
        } else {
            deselectedTags = settings.excludedTagIDs
        }
        rejectedArtists = Set((defaults.array(forKey: "lib.rejectedArtists") as? [Int] ?? []).map(Int64.init))
        rejectedTags = Set((defaults.array(forKey: "lib.rejectedTags") as? [Int] ?? []).map(Int64.init))
        artistMode = MatchMode(rawValue: defaults.string(forKey: "lib.artistMode") ?? "") ?? .any
        tagMode = MatchMode(rawValue: defaults.string(forKey: "lib.tagMode") ?? "") ?? .any
        search = defaults.string(forKey: "lib.search") ?? ""
        let savedSort = SongSort(rawValue: defaults.string(forKey: "lib.sort") ?? "") ?? .name
        // El tempo y la tonalidad ya no son columnas: no se puede quedar ordenado por ellas.
        sort = (savedSort == .bpm || savedSort == .key) ? .name : savedSort
        ascending = defaults.object(forKey: "lib.ascending") as? Bool ?? true
        ready = true
        reload()
    }

    private func changed() {
        guard ready else { return }
        save()
        refilter()
    }

    private func save() {
        defaults.set(deselectedArtists.map { Int($0) }, forKey: "lib.deselectedArtists")
        defaults.set(deselectedTags.map { Int($0) }, forKey: "lib.deselectedTags")
        defaults.set(rejectedArtists.map { Int($0) }, forKey: "lib.rejectedArtists")
        defaults.set(rejectedTags.map { Int($0) }, forKey: "lib.rejectedTags")
        defaults.set(artistMode.rawValue, forKey: "lib.artistMode")
        defaults.set(tagMode.rawValue, forKey: "lib.tagMode")
        defaults.set(search, forKey: "lib.search")
        defaults.set(sort.rawValue, forKey: "lib.sort")
        defaults.set(ascending, forKey: "lib.ascending")
    }

    func reload(refreshRecent: Bool = false) {
        do {
            if refreshRecent {
                try db.refreshRecentTag(hours: settings.recentHours)
                lastRecentRefresh = Date()
            }
            songs = try db.loadSongs()
            artists = try db.loadArtists()
            tags = try db.loadTags()
            songsByID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            searchKeys = Dictionary(songs.map { ($0.id, $0.searchKey) }, uniquingKeysWith: { first, _ in first })
            artistKeys = Dictionary(songs.map { ($0.id, $0.artistsJoined) }, uniquingKeysWith: { first, _ in first })
            refilter()
            onReload?()
        } catch {
            NSLog("No se pudo cargar la biblioteca: \(error.localizedDescription)")
            onError?(error)
        }
    }

    @ObservationIgnored private var lastRecentRefresh = Date.distantPast

    /// Renueva la etiqueta "agregado-reciente" como mucho cada 10 minutos (depende de la hora, no de cambios).
    func refreshRecentIfDue() {
        guard Date().timeIntervalSince(lastRecentRefresh) > 600 else { return }
        reload(refreshRecent: true)
    }

    /// Revisa en segundo plano qué canciones no tienen su archivo de audio.
    func checkFiles(completion: ((Int) -> Void)? = nil) {
        let snapshot = songs.map { ($0.id, $0.fileURL.path) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let missing = Set(snapshot.filter { !FileManager.default.fileExists(atPath: $0.1) }.map(\.0))
            DispatchQueue.main.async {
                guard let self else { return }
                if missing != self.missingFiles { self.missingFiles = missing }
                completion?(missing.count)
            }
        }
    }

    /// Etiquetas que el usuario puede asignar (sin la automática).
    var assignableTags: [Tag] { tags.filter { $0.id != Tag.recentID } }

    /// Canciones sin ninguna etiqueta propia (la automática de «agregado reciente» no cuenta).
    /// No aparecen al filtrar por etiquetas ni las eligen las secuencias o la música continua.
    var untagged: [Song] { songs.filter { song in !song.tags.contains { $0.id != Tag.recentID } } }

    /// Canciones que vienen de Apple Music y conviene cambiar por su versión de YouTube Music.
    var appleMusic: [Song] { songs.filter(\.isAppleMusic) }

    func song(_ id: Int64) -> Song? { songsByID[id] }

    // MARK: - Filtros

    var selectedArtistCount: Int { artists.filter { !deselectedArtists.contains($0.id) }.count }
    var selectedTagCount: Int { tags.filter { !deselectedTags.contains($0.id) }.count }

    /// Reglas de filtrado, separadas del estado para poder probarlas.
    static func filter(_ songs: [Song], artistIDs: Set<Int64>, allArtists: Bool, artistMode: MatchMode,
                       tagIDs: Set<Int64>, allTags: Bool, tagMode: MatchMode, includeUntagged: Bool,
                       rejectedArtistIDs: Set<Int64> = [], rejectedTagIDs: Set<Int64> = [],
                       query: String, searchKey: (Song) -> String) -> [Song] {
        guard !artistIDs.isEmpty, !tagIDs.isEmpty else { return [] }
        return songs.filter { song in
            // «Sin»: basta con que la canción tenga uno de los rechazados para quedar fuera.
            if !rejectedArtistIDs.isEmpty, song.artists.contains(where: { rejectedArtistIDs.contains($0.id) }) { return false }
            if !rejectedTagIDs.isEmpty, song.tags.contains(where: { rejectedTagIDs.contains($0.id) }) { return false }
            if !allArtists {
                let ids = Set(song.artists.map(\.id))
                if artistMode == .any ? ids.isDisjoint(with: artistIDs) : !artistIDs.isSubset(of: ids) { return false }
            }
            if !allTags {
                // Una canción sin etiquetas no se oculta por las etiquetas excluidas en Ajustes.
                if song.tags.isEmpty {
                    if !(includeUntagged && tagMode == .any) { return false }
                } else {
                    let ids = Set(song.tags.map(\.id))
                    if tagMode == .any ? ids.isDisjoint(with: tagIDs) : !tagIDs.isSubset(of: ids) { return false }
                }
            }
            if !query.isEmpty && !searchKey(song).contains(query) { return false }
            return true
        }
    }

    private func refilter() {
        // Un rechazado no cuenta entre los marcados: no puede incluir y excluir a la vez.
        let artistIDs = Set(artists.map(\.id)).subtracting(deselectedArtists).subtracting(rejectedArtists)
        let tagIDs = Set(tags.map(\.id)).subtracting(deselectedTags).subtracting(rejectedTags)
        var result = Library.filter(songs, artistIDs: artistIDs, allArtists: artistIDs.count == artists.count, artistMode: artistMode,
                                    tagIDs: tagIDs, allTags: tagIDs.count == tags.count, tagMode: tagMode,
                                    includeUntagged: deselectedTags.isSubset(of: settings.excludedTagIDs),
                                    rejectedArtistIDs: rejectedArtists, rejectedTagIDs: rejectedTags,
                                    query: search.trimmed.normalizedForSearch) { [searchKeys] in searchKeys[$0.id] ?? $0.searchKey }
        let artistKeys = artistKeys
        let sort = sort, ascending = ascending
        result.sort { a, b in
            let order: ComparisonResult
            switch sort {
            case .name: order = a.name.localizedCaseInsensitiveCompare(b.name)
            case .artist: order = (artistKeys[a.id] ?? "").localizedCaseInsensitiveCompare(artistKeys[b.id] ?? "")
            case .duration: order = a.duration == b.duration ? .orderedSame : (a.duration < b.duration ? .orderedAscending : .orderedDescending)
            case .playCount: order = a.playCount == b.playCount ? .orderedSame : (a.playCount < b.playCount ? .orderedAscending : .orderedDescending)
            case .createdAt: order = a.createdAt == b.createdAt ? .orderedSame : (a.createdAt < b.createdAt ? .orderedAscending : .orderedDescending)
            case .bpm: order = a.bpmValue == b.bpmValue ? .orderedSame : (a.bpmValue < b.bpmValue ? .orderedAscending : .orderedDescending)
            case .key: order = a.keyValue == b.keyValue ? .orderedSame : (a.keyValue < b.keyValue ? .orderedAscending : .orderedDescending)
            }
            if order == .orderedSame { return a.id < b.id }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
        filtered = result
    }

    /// Las etiquetas excluidas en Ajustes cambiaron.
    func excludedTagsChanged() {
        deselectedTags.formUnion(settings.excludedTagIDs)
        refilter()
    }

    // «Todos», «Ninguno» y «solo» devuelven la lista a su estado normal: también quitan los «sin».
    func selectAllArtists() {
        rejectedArtists = []
        deselectedArtists = []
    }
    func selectNoArtists() {
        rejectedArtists = []
        deselectedArtists = Set(artists.map(\.id))
    }
    func selectOnlyArtist(_ id: Int64) {
        rejectedArtists = []
        deselectedArtists = Set(artists.map(\.id)).subtracting([id])
    }

    /// Marca o desmarca un artista como «sin». Al rechazarlo deja de estar desmarcado: son estados distintos.
    func toggleRejected(artist id: Int64) {
        if rejectedArtists.contains(id) { rejectedArtists.remove(id) } else {
            deselectedArtists.remove(id)
            rejectedArtists.insert(id)
        }
    }

    func toggleRejected(tag id: Int64) {
        if rejectedTags.contains(id) { rejectedTags.remove(id) } else {
            deselectedTags.remove(id)
            rejectedTags.insert(id)
        }
    }

    /// "Todos" deja fuera las etiquetas excluidas en Ajustes, salvo que se pida incluirlas.
    func selectAllTags(includeExcluded: Bool = false) {
        rejectedTags = []
        deselectedTags = includeExcluded ? [] : settings.excludedTagIDs
    }
    /// Deja la lista con lo que un ambiente puede poner: sus etiquetas con canciones por tanda (las mismas
    /// reglas que la Autosesión), todos los artistas, sin búsqueda y con «Unión» en los dos filtros.
    /// Si el ambiente es «solo estas etiquetas», las demás quedan en «sin» en vez de desmarcadas.
    func apply(ambience: Ambience) {
        search = ""
        selectAllArtists()
        artistMode = .any
        let excluded = settings.excludedTagIDs
        let off = Set(assignableTags.filter { ambience.weight(for: $0.id, excluded: excluded) == 0 }.map(\.id))
        // «Agregado reciente» no cuenta en los ambientes: se desmarca para que no cuele canciones de otros géneros.
        let recent: Set<Int64> = tags.contains { $0.id == Tag.recentID } ? [Tag.recentID] : []
        if ambience.exclusive {
            deselectedTags = recent
            rejectedTags = off
        } else {
            rejectedTags = []
            deselectedTags = off.union(recent)
        }
        tagMode = .any
    }
    func selectNoTags() {
        rejectedTags = []
        deselectedTags = Set(tags.map(\.id))
    }
    func selectOnlyTag(_ id: Int64) {
        rejectedTags = []
        deselectedTags = Set(tags.map(\.id)).subtracting([id])
    }

    /// Filtro rápido al pulsar un artista: solo ese artista, todas las etiquetas, sin búsqueda.
    func showOnly(artistID: Int64) {
        selectOnlyArtist(artistID)
        rejectedTags = []
        deselectedTags = []
        search = ""
    }

    /// Solo las canciones de una etiqueta: todos los artistas y sin búsqueda.
    func showOnly(tagID: Int64) {
        selectOnlyTag(tagID)
        selectAllArtists()
        search = ""
    }

    /// Quita todos los filtros, incluidas las etiquetas excluidas en Ajustes, para que se vea cualquier canción.
    func showEverything() {
        rejectedArtists = []
        rejectedTags = []
        deselectedArtists = []
        deselectedTags = []
        search = ""
    }

    /// Doble Esc: restablece todos los filtros.
    func resetFilters() {
        rejectedArtists = []
        rejectedTags = []
        deselectedArtists = []
        deselectedTags = settings.excludedTagIDs
        search = ""
    }

    // MARK: - Cambios puntuales en memoria

    func patch(_ id: Int64, _ change: (inout Song) -> Void) {
        guard let index = songs.firstIndex(where: { $0.id == id }) else { return }
        change(&songs[index])
        songsByID[id] = songs[index]
        // Se actualiza en su sitio, sin reordenar la tabla a mitad de sesión.
        if let shown = filtered.firstIndex(where: { $0.id == id }) { filtered[shown] = songs[index] }
    }
}
