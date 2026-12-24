import Foundation

/// Playlist de YouTube Music que la app sigue: las canciones que se guardan en ella desde el teléfono
/// entran solas en las descargas. Cada persona conecta la suya desde el panel Descargar.
struct FollowedPlaylist: Codable, Equatable {
    var listID: String
    var title: String
    var tagIDs: [Int64]
    /// Vídeos ya resueltos (descargados, descartados o que estaban antes): no se vuelven a pedir,
    /// aunque la canción se borre después de la biblioteca.
    var handled: Set<String>
}

/// Revisa la playlist cada pocos minutos mientras la app está abierta. Solo la lee: no necesita cuenta
/// de Google ni cambia nada en ella. Se usa desde el hilo principal.
@Observable
final class PlaylistFollower {
    private(set) var followed: FollowedPlaylist?
    private(set) var checking = false
    private(set) var lastCheck: Date?
    /// Por qué falló la última revisión (nil si fue bien).
    private(set) var problem: String?
    /// Qué encontró la última revisión, para que nunca parezca que no pasó nada.
    private(set) var summary: String?
    /// Canciones de la playlist en la última revisión, en su orden.
    private(set) var entries: [DownloadManager.PlaylistEntry] = []

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var timer: Timer?
    /// Veces que se ha pedido cada vídeo desde que se abrió la app.
    @ObservationIgnored private var attempts: [String: Int] = [:]

    static let interval: TimeInterval = 5 * 60
    static let maxAttempts = 3

    init(file: URL = Paths.appSupport.appendingPathComponent("followed-playlist.json")) {
        self.file = file
        if let data = try? Data(contentsOf: file) { followed = try? JSONDecoder().decode(FollowedPlaylist.self, from: data) }
    }

    /// Al abrir la app: primera revisión a los pocos segundos y después una cada cinco minutos.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 20
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.check() }
    }

    // MARK: - Conectar

    struct Preview {
        var listID: String
        var title: String
        /// Vídeos de la playlist, en orden.
        var ids: [String]
        /// Los que todavía no están en la biblioteca.
        var missing: [String]
    }

    /// Lee la playlist de un enlace antes de empezar a seguirla.
    @MainActor func preview(link: String) async throws -> Preview {
        guard let model else { throw ToolError(message: "La app no está lista") }
        guard let listID = DownloadManager.playlistID(from: link) else {
            throw ToolError(message: "Ese enlace no es de una playlist. En YouTube Music abre la playlist, toca Compartir y copia el enlace.")
        }
        // «Me gusta» (LM, LL) y «Ver más tarde» (WL) son siempre privadas.
        guard !["LM", "LL", "WL"].contains(listID) else {
            throw ToolError(message: "Esa lista siempre es privada y Salsamanía no puede leerla. Crea una playlist normal y ponla como «No listada».")
        }
        let result = try await read(listID)
        let ids = result.entries.map(\.id)
        return Preview(listID: listID, title: result.title, ids: ids, missing: ids.filter { (try? model.db.songExists(ytid: $0)) != true })
    }

    /// Empieza a seguir la playlist. Con `includeCurrent` a false, lo que ya contiene no se descarga.
    @MainActor func follow(_ preview: Preview, tagIDs: Set<Int64>, includeCurrent: Bool) {
        attempts = [:]
        clearStatus()
        followed = FollowedPlaylist(listID: preview.listID, title: preview.title, tagIDs: tagIDs.sorted(), handled: includeCurrent ? [] : Set(preview.ids))
        save()
        check()
    }

    /// Deja de seguirla. Las canciones descargadas se quedan en la biblioteca.
    func stop() {
        followed = nil
        attempts = [:]
        clearStatus()
        save()
    }

    private func clearStatus() {
        problem = nil
        lastCheck = nil
        summary = nil
        entries = []
    }

    func setTags(_ tagIDs: Set<Int64>) {
        followed?.tagIDs = tagIDs.sorted()
        save()
    }

    private func save() {
        do {
            if let followed {
                try JSONEncoder().encode(followed).write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            model?.report(error)
        }
    }

    // MARK: - Revisar

    func check() {
        guard followed != nil, !checking else { return }
        checking = true
        Task { @MainActor in
            await checkNow()
            checking = false
        }
    }

    private func read(_ listID: String) async throws -> (title: String, entries: [DownloadManager.PlaylistEntry]) {
        guard let model else { throw ToolError(message: "La app no está lista") }
        do {
            return try await model.downloads.fetchPlaylist(listID: listID, allowEmpty: true)
        } catch {
            throw ToolError(message: Self.explain(error.localizedDescription))
        }
    }

    /// Mensaje claro para los fallos que el usuario puede arreglar.
    static func explain(_ detail: String) -> String {
        let text = detail.lowercased()
        if text.contains("does not exist") || text.contains("private") || text.contains("unviewable") {
            return "No se puede abrir la playlist. Comprueba en YouTube Music que siga existiendo y que su privacidad sea «No listada», no «Privada»."
        }
        if text.contains("resolve") || text.contains("timed out") || text.contains("tiempo límite") || text.contains("connection") {
            return "No se pudo conectar con YouTube. Se volverá a intentar en unos minutos."
        }
        return detail
    }

    @MainActor private func checkNow() async {
        guard let model, let listID = followed?.listID else { return }
        let result: (title: String, entries: [DownloadManager.PlaylistEntry])
        do {
            result = try await read(listID)
        } catch {
            if followed?.listID == listID { problem = error.localizedDescription }
            return
        }
        // Pudo cambiarse o quitarse mientras se leía.
        guard var current = followed, current.listID == listID else { return }
        problem = nil
        lastCheck = Date()
        current.title = result.title
        entries = result.entries

        // La lista de descargas guarda primero lo más reciente: vale el último estado de cada vídeo.
        let tasks = Dictionary(model.downloads.tasks.map { ($0.videoID, $0) }, uniquingKeysWith: { newest, _ in newest })
        let plan = Self.plan(ids: result.entries.map(\.id), handled: current.handled, attempts: attempts, states: tasks.mapValues(\.state)) {
            (try? model.db.songExists(ytid: $0)) == true
        }
        current.handled = plan.handled
        if current != followed {
            followed = current
            save()
        }

        for id in plan.retry {
            attempts[id, default: 0] += 1
            if let task = tasks[id] { model.downloads.retry(task.id) }
        }
        let valid = Set(model.library.assignableTags.map(\.id))
        let fresh = Set(plan.start)
        summary = Self.summarize(total: result.entries.count, new: fresh.count, retried: plan.retry.count)
        for entry in result.entries where fresh.contains(entry.id) {
            attempts[entry.id] = 1
            let info = Self.describe(title: entry.title, uploader: entry.uploader) { ArtistMatcher.match($0, in: model.library.artists) != nil }
            model.downloads.start(DownloadRequest(videoID: entry.id, title: model.titleStyle.format(info.title), cantante: nil, compositor: nil, note: nil,
                                                  artistIDs: artistIDs(info.artists, model: model), tagIDs: current.tagIDs.filter(valid.contains), coverURL: nil))
        }
        if !fresh.isEmpty {
            model.showToast(fresh.count == 1 ? "1 canción nueva de «\(current.title)»" : "\(fresh.count) canciones nuevas de «\(current.title)»")
        }
    }

    @MainActor private func artistIDs(_ names: [String], model: AppModel) -> [Int64] {
        names.compactMap { name in
            if let match = ArtistMatcher.match(name, in: model.library.artists) { return match.artist.id }
            guard let created = try? model.db.createArtist(name: name) else { return nil }
            model.library.reload()
            return created.id
        }
    }

    // MARK: - Decisiones (sin red ni base de datos)

    struct Plan: Equatable {
        var start: [String] = []
        var retry: [String] = []
        var handled: Set<String> = []
    }

    /// Qué hacer con cada vídeo de la playlist.
    static func plan(ids: [String], handled: Set<String>, attempts: [String: Int], states: [String: DownloadTask.State], exists: (String) -> Bool) -> Plan {
        var plan = Plan(handled: handled)
        for id in ids where !handled.contains(id) {
            if exists(id) || states[id] == .done {
                plan.handled.insert(id)
                continue
            }
            let tried = attempts[id] ?? 0
            switch states[id] {
            case .failed:
                if tried < maxAttempts { plan.retry.append(id) }
            case .queued, .downloading, .saving:
                break
            case .done:
                break
            case nil:
                // Se pidió y ya no está en la lista de descargas: el usuario la quitó, no la quiere.
                if tried > 0 { plan.handled.insert(id) } else { plan.start.append(id) }
            }
        }
        return plan
    }

    static func summarize(total: Int, new: Int, retried: Int) -> String {
        if total == 0 { return "La playlist está vacía. Guarda una canción en ella desde el teléfono." }
        var parts: [String] = []
        if new > 0 { parts.append(new == 1 ? "1 canción nueva: se está descargando." : "\(new) canciones nuevas: se están descargando.") }
        if retried > 0 { parts.append(retried == 1 ? "Se reintenta 1 que había fallado." : "Se reintentan \(retried) que habían fallado.") }
        return parts.isEmpty ? "No hay canciones nuevas en la playlist." : parts.joined(separator: " ")
    }

    enum EntryStatus: Equatable {
        case inLibrary, waiting, downloading, failed(String), skipped, pending
    }

    /// Estado que se muestra de una canción de la playlist.
    static func status(inLibrary: Bool, task: DownloadTask.State?, handled: Bool) -> EntryStatus {
        if inLibrary { return .inLibrary }
        switch task {
        case .queued: return .waiting
        case .downloading, .saving: return .downloading
        case .failed(let message): return .failed(message)
        // Descargada y borrada después, quitada de las descargas, o ya estaba al conectar la playlist.
        case .done: return .skipped
        case nil: return handled ? .skipped : .pending
        }
    }

    /// Título y artistas de un vídeo. Las canciones de YouTube Music traen el artista en el canal; en un vídeo
    /// suelto, «Artista - Título» solo se parte cuando el artista ya está en la biblioteca o es el del canal.
    static func describe(title: String, uploader: String, isKnown: (String) -> Bool) -> (title: String, artists: [String]) {
        let noise = "\\s*[\\(\\[][^\\)\\]]*\\b(?:official|oficial|video|vídeo|audio|lyrics?|letra|visualizer|hd|hq|4k)\\b[^\\)\\]]*[\\)\\]]"
        let stripped = title.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive]).trimmed
        let clean = stripped.isEmpty ? title.trimmed : stripped
        let channel = Metadata.splitArtists(uploader)
        let fallback = channel.isEmpty ? ["Artista desconocido"] : channel
        guard let dash = clean.range(of: "\\s+[-–—]\\s+", options: .regularExpression) else { return (clean, fallback) }
        let left = String(clean[..<dash.lowerBound]).trimmed, right = String(clean[dash.upperBound...]).trimmed
        guard !left.isEmpty, !right.isEmpty else { return (clean, fallback) }
        func isArtist(_ text: String) -> Bool {
            let names = Metadata.splitArtists(text)
            guard !names.isEmpty else { return false }
            return names.allSatisfy(isKnown) || names.map(\.normalizedForSearch) == channel.map(\.normalizedForSearch)
        }
        if isArtist(left) { return (Metadata.capitalizeFirst(right), Metadata.splitArtists(left)) }
        if isArtist(right) { return (Metadata.capitalizeFirst(left), Metadata.splitArtists(right)) }
        return (clean, fallback)
    }
}
