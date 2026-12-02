import Foundation

/// Cambio de las canciones de Apple Music por su versión de YouTube Music: busca cada una en segundo
/// plano y reemplaza su audio conservando toda su información. Vive en el modelo de la app, así que
/// sigue trabajando aunque se cierre el panel.
@Observable
final class AppleMusicReplacer {
    enum Status: Equatable {
        case pending
        case searching
        case found(ImportCandidate)
        case notFound
        case failed(String)
        /// En cola para reemplazar.
        case queued(ImportCandidate)
        case replacing(ImportCandidate)
        case replaceFailed(ImportCandidate, String)
    }

    private(set) var statuses: [Int64: Status] = [:]
    private(set) var searching = false

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var order: [Int64] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var workers = 0
    @ObservationIgnored private var replacers = 0
    /// Búsquedas simultáneas. Más de tres no acelera y arriesga que YouTube las frene.
    private static let parallelSearches = 3
    /// Descargas simultáneas, como en la lista de descargas.
    private static let parallelReplacements = 2

    static func item(for song: Song) -> ImportList.Item {
        var artists = song.artists.map(\.name)
        if let singer = song.cantante?.trimmed, !singer.isEmpty { artists.append(singer) }
        return ImportList.Item(artists: artists, title: song.name, link: nil)
    }

    static func candidate(_ status: Status) -> ImportCandidate? {
        switch status {
        case .found(let c), .queued(let c), .replacing(let c), .replaceFailed(let c, _): return c
        default: return nil
        }
    }

    func status(_ id: Int64) -> Status { statuses[id] ?? .pending }

    /// Pone al día la lista con las canciones de Apple Music que quedan, recuperando lo ya buscado.
    func prepare(_ songs: [Song]) {
        order = songs.map(\.id)
        let alive = Set(order)
        for id in statuses.keys where !alive.contains(id) { statuses[id] = nil }
        for song in songs where statuses[song.id] == nil {
            let item = Self.item(for: song)
            guard let cached = ImportCache.lookup(item) else { continue }
            if var candidate = cached {
                if !candidate.confident { candidate.confident = ListImport.isConfident(item, title: candidate.title, author: candidate.author) }
                statuses[song.id] = .found(candidate)
            } else {
                statuses[song.id] = .notFound
            }
        }
    }

    var pendingCount: Int { order.filter { status($0) == .pending || status($0) == .searching }.count }

    /// Canciones encontradas con título y artista coincidentes, listas para reemplazar.
    var confidentIDs: [Int64] {
        order.filter { if case .found(let c) = status($0) { return c.confident } else { return false } }
    }

    var busyCount: Int {
        statuses.values.filter { if case .queued = $0 { return true }; if case .replacing = $0 { return true }; return false }.count
    }

    // MARK: - Búsqueda

    func startSearch() {
        guard !searching, order.contains(where: { status($0) == .pending }) else { return }
        searching = true
        generation += 1
        let current = generation
        workers = Self.parallelSearches
        for _ in 0..<Self.parallelSearches { Task { @MainActor in await self.searchWork(current) } }
    }

    func stopSearch() {
        generation += 1
        searching = false
    }

    /// Vuelve a buscar una canción, olvidando el resultado anterior.
    func retry(_ song: Song) {
        guard status(song.id) != .searching else { return }
        ImportCache.forget(Self.item(for: song))
        statuses[song.id] = .pending
        if searching { return }
        startSearch()
    }

    /// Fija a mano el vídeo de una canción (cuando la búsqueda falló o eligió otra versión).
    func setVideo(_ videoID: String, for song: Song) {
        let candidate = ImportCandidate(id: videoID, title: song.name, author: "", confident: true)
        ImportCache.store(candidate, for: Self.item(for: song))
        statuses[song.id] = .found(candidate)
    }

    @MainActor private func searchWork(_ current: Int) async {
        while current == generation, let id = order.first(where: { status($0) == .pending }) {
            guard let song = model?.library.song(id) else { statuses[id] = .notFound; continue }
            statuses[id] = .searching
            let item = Self.item(for: song)
            do {
                let candidate = try await ListImport.search(item)
                ImportCache.store(candidate, for: item)
                // Pudo reemplazarse a mano mientras se buscaba.
                if status(id) == .searching { statuses[id] = candidate.map { .found($0) } ?? .notFound }
            } catch {
                if status(id) == .searching { statuses[id] = .failed(error.localizedDescription) }
            }
        }
        if current == generation {
            workers -= 1
            if workers <= 0 { searching = false }
        }
    }

    // MARK: - Reemplazo

    func replace(_ ids: [Int64]) {
        for id in ids {
            guard let candidate = Self.candidate(status(id)) else { continue }
            switch status(id) {
            case .found, .replaceFailed: statuses[id] = .queued(candidate)
            default: break
            }
        }
        while replacers < Self.parallelReplacements, statuses.values.contains(where: { if case .queued = $0 { return true }; return false }) {
            replacers += 1
            Task { @MainActor in await self.replaceWork() }
        }
    }

    /// Saca de la cola lo que aún no ha empezado.
    func cancelQueued() {
        for (id, value) in statuses { if case .queued(let c) = value { statuses[id] = .found(c) } }
    }

    @MainActor private func replaceWork() async {
        while let id = order.first(where: { if case .queued = status($0) { return true }; return false }) ?? statuses.first(where: { if case .queued = $0.value { return true }; return false })?.key {
            guard case .queued(let candidate) = status(id) else { continue }
            guard let model, let song = model.library.song(id), song.isAppleMusic else { statuses[id] = nil; continue }
            statuses[id] = .replacing(candidate)
            do {
                try await model.downloads.replaceWithYouTube(song, videoID: candidate.id)
                statuses[id] = nil
                order.removeAll { $0 == id }
            } catch {
                statuses[id] = .replaceFailed(candidate, error.localizedDescription)
            }
        }
        replacers -= 1
    }
}
