import Foundation

/// Lista de canciones en el formato estándar de importación (JSON).
///
/// ```json
/// { "nombre": "…", "fuente": "…",
///   "canciones": [ { "artista": "…" o ["…", "…"], "titulo": "…", "enlace": "…" } ] }
/// ```
/// Solo `artista` y `titulo` son obligatorios. El orden del archivo es el orden de la lista.
struct ImportList: Equatable {
    struct Item: Equatable {
        var artists: [String]
        var title: String
        /// Enlace de YouTube ya conocido: si viene, no hace falta buscar.
        var link: String?
    }

    var name: String
    var source: String
    var songs: [Item]
}

/// Resultado de buscar una canción de la lista.
struct ImportCandidate: Codable, Equatable {
    var id: String
    var title: String
    var author: String
    /// El título y el artista encontrados coinciden con los de la lista.
    var confident: Bool
}

enum ListImport {
    // MARK: - Lectura del archivo

    static func parse(_ data: Data) throws -> ImportList {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw ToolError(message: "El archivo no es un JSON válido")
        }
        // También se acepta directamente una lista de canciones, sin nombre ni fuente.
        let object = root as? [String: Any] ?? [:]
        let raw = (object["canciones"] ?? object["songs"] ?? root) as? [Any] ?? []
        func text(_ item: [String: Any], _ keys: [String]) -> String? {
            for key in keys { if let value = item[key] as? String, !value.trimmed.isEmpty { return value.trimmed } }
            return nil
        }
        let songs: [ImportList.Item] = raw.compactMap { element in
            guard let item = element as? [String: Any], let title = text(item, ["titulo", "título", "title"]) else { return nil }
            var artists: [String] = []
            for key in ["artista", "artistas", "artist", "artists"] {
                if let many = item[key] as? [String] { artists = many.map(\.trimmed).filter { !$0.isEmpty } }
                else if let one = item[key] as? String, !one.trimmed.isEmpty { artists = [one.trimmed] }
                if !artists.isEmpty { break }
            }
            guard !artists.isEmpty else { return nil }
            return ImportList.Item(artists: artists, title: title, link: text(item, ["enlace", "link", "url"]))
        }
        guard !songs.isEmpty else {
            throw ToolError(message: "No se encontraron canciones. Cada una necesita «artista» y «titulo».")
        }
        return ImportList(name: text(object, ["nombre", "name"]) ?? "Lista importada", source: text(object, ["fuente", "source"]) ?? "", songs: songs)
    }

    // MARK: - Comparación de textos

    /// Texto reducido a letras y números, sin acentos, sin mayúsculas y sin lo que va entre paréntesis.
    /// Los apóstrofos desaparecen sin dejar hueco: «Pa'l» y «Pal» quedan iguales.
    static func plain(_ text: String) -> String {
        let withoutNotes = text.replacingOccurrences(of: "[\\(\\[][^\\)\\]]*[\\)\\]]", with: " ", options: .regularExpression)
        let joined = withoutNotes.replacingOccurrences(of: "['’‘`´]", with: "", options: .regularExpression)
        return joined.normalizedForSearch.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    /// Parecido por palabras entre dos textos ya reducidos con `plain` (0…1).
    static func similarity(_ a: String, _ b: String) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        if a.count >= 4, b.count >= 4, a.contains(b) || b.contains(a) { return 0.85 }
        let ta = Set(a.split(separator: " ")), tb = Set(b.split(separator: " "))
        return Double(ta.intersection(tb).count) / Double(max(ta.count, tb.count))
    }

    /// Parecido letra a letra (0…1), sin contar los espacios: tolera una letra de más o de menos,
    /// palabras pegadas o separadas y pequeñas erratas («Che Che Cole» y «Che Che Colé», «Tocala» y «Tócala»).
    static func closeness(_ a: String, _ b: String) -> Double {
        let x = Array(a.replacingOccurrences(of: " ", with: "")), y = Array(b.replacingOccurrences(of: " ", with: ""))
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        if x == y { return 1 }
        // Distancia de edición clásica, con dos filas.
        var previous = Array(0...y.count)
        var current = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            current[0] = i
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[y.count]) / Double(max(x.count, y.count))
    }

    /// Dos títulos son el mismo, con algo de tolerancia. Los títulos muy cortos exigen coincidir más.
    static func sameTitle(_ a: String, _ b: String) -> Bool {
        samePlainTitle(plain(a), plain(b))
    }

    /// Lo mismo con los títulos ya reducidos con `plain`.
    static func samePlainTitle(_ x: String, _ y: String) -> Bool {
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y { return true }
        return closeness(x, y) >= (min(x.count, y.count) <= 6 ? 0.9 : 0.82)
    }

    /// El título encontrado corresponde al de la lista: igual con tolerancia, o lo contiene
    /// (YouTube suele añadir «Remasterizado», «En vivo», el nombre del álbum…).
    static func titleFits(_ wanted: String, _ found: String) -> Bool {
        sameTitle(wanted, found) || similarity(plain(wanted), plain(found)) >= 0.6
    }

    /// Algún artista de la lista se parece a alguno de los nombres dados.
    static func artistsMatch(_ wanted: [String], _ found: [String]) -> Bool {
        let a = wanted.map(plain).filter { !$0.isEmpty }, b = found.map(plain).filter { !$0.isEmpty }
        return a.contains { x in b.contains { similarity(x, $0) >= 0.5 || closeness(x, $0) >= 0.82 } }
    }

    /// Artistas de una entrada, también por separado cuando vienen juntos en un texto ("A/B", "A y B").
    static func wantedArtists(_ item: ImportList.Item) -> [String] { item.artists + item.artists.flatMap(Metadata.splitArtists) }

    /// El resultado de una búsqueda coincide en título y artista con la entrada de la lista.
    static func isConfident(_ item: ImportList.Item, title: String, author: String) -> Bool {
        titleFits(item.title, title) && !author.isEmpty && artistsMatch(wantedArtists(item), [author] + Metadata.splitArtists(author))
    }

    /// Canción de la biblioteca que corresponde a una entrada de la lista: mismo título (con algo de
    /// tolerancia) y algún artista en común.
    static func findInLibrary(_ item: ImportList.Item, songs: [Song]) -> Song? {
        guard !plain(item.title).isEmpty else { return nil }
        let wanted = wantedArtists(item)
        return songs.first { song in
            sameTitle(item.title, song.name) && artistsMatch(wanted, song.artists.map(\.name) + [song.cantante ?? ""])
        }
    }

    // MARK: - Búsqueda en YouTube Music

    /// Interpreta la salida de `yt-dlp --flat-playlist --dump-single-json` de una búsqueda.
    static func parseSearch(json data: Data) -> [(id: String, title: String)] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["entries"] as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard let id = entry["id"] as? String, id.count == 11, let title = entry["title"] as? String, !title.trimmed.isEmpty else { return nil }
            return (id, title.trimmed)
        }
    }

    /// Nombre del canal de un vídeo (para comprobar el artista). Consulta ligera, sin descargar nada.
    private static func author(of videoID: String) async -> String? {
        guard var components = URLComponents(string: "https://www.youtube.com/oembed") else { return nil }
        components.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoID)"), URLQueryItem(name: "format", value: "json")]
        guard let url = components.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["author_name"] as? String).map { $0.replacingOccurrences(of: "\\s*-\\s*Topic\\s*$", with: "", options: [.regularExpression, .caseInsensitive]) }
    }

    /// Busca la canción en YouTube Music (sección de canciones) y devuelve el mejor resultado, o nil si no hay ninguno.
    static func search(_ item: ImportList.Item) async throws -> ImportCandidate? {
        // Con enlace en la lista no se busca: se usa ese vídeo.
        if let link = item.link, let id = Metadata.videoID(from: link) {
            return ImportCandidate(id: id, title: item.title, author: await author(of: id) ?? "", confident: true)
        }
        let ytdlp = try Tools.require("yt-dlp")
        guard var components = URLComponents(string: "https://music.youtube.com/search") else { return nil }
        components.queryItems = [URLQueryItem(name: "q", value: (item.artists + [item.title]).joined(separator: " "))]
        guard let url = components.url else { return nil }
        var args = ["--flat-playlist", "--dump-single-json", "--no-warnings", "--playlist-end", "4"]
        if let deno = Paths.binary("deno") { args += ["--js-runtimes", "deno:\(deno.path)"] }
        args.append(url.absoluteString + "#songs")
        let result = try await Tools.run(ytdlp, args, timeout: 90)
        let found = parseSearch(json: Data(result.stdout.utf8))
        guard !found.isEmpty else {
            let detail = result.stderr.trimmed
            // Sin resultados y con error: se informa el error (por ejemplo, sin conexión) en vez de «sin resultado».
            if result.status != 0, !detail.isEmpty { throw ToolError(message: String(detail.suffix(200))) }
            return nil
        }
        // El primero cuyo título coincide; si ninguno coincide, el primero de la búsqueda, marcado como dudoso.
        let best = found.first { titleFits(item.title, $0.title) } ?? found[0]
        let channel = await author(of: best.id) ?? ""
        return ImportCandidate(id: best.id, title: best.title, author: channel, confident: isConfident(item, title: best.title, author: channel))
    }
}

/// Resultados de búsquedas anteriores, guardados para no repetirlas al reabrir una lista.
enum ImportCache {
    private static let url = Paths.appSupport.appendingPathComponent("import-cache.json")
    /// `id` vacío significa «buscada y sin resultado».
    private static var entries: [String: ImportCandidate] = {
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: ImportCandidate].self, from: data) else { return [:] }
        return saved
    }()

    static func key(_ item: ImportList.Item) -> String {
        item.artists.map(ListImport.plain).joined(separator: "+") + "|" + ListImport.plain(item.title)
    }

    /// nil: nunca se buscó. `.some(nil)`: se buscó y no hubo resultado.
    static func lookup(_ item: ImportList.Item) -> ImportCandidate?? {
        guard let hit = entries[key(item)] else { return nil }
        return .some(hit.id.isEmpty ? nil : hit)
    }

    static func store(_ candidate: ImportCandidate?, for item: ImportList.Item) {
        entries[key(item)] = candidate ?? ImportCandidate(id: "", title: "", author: "", confident: false)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
    }

    static func forget(_ item: ImportList.Item) {
        entries[key(item)] = nil
    }
}

/// Importación en curso: la lista, el estado de cada canción y la búsqueda en segundo plano.
/// Vive en el modelo de la app, así que sigue aunque se cierre el panel.
@Observable
final class ListImportSession {
    enum Status: Equatable {
        /// Ya está en la biblioteca.
        case owned(Int64)
        case pending
        case searching
        case found(ImportCandidate)
        case notFound
        case failed(String)
    }

    struct Row: Identifiable {
        let id: Int
        let item: ImportList.Item
        var status: Status
        /// Marcada para descargar.
        var selected = true
    }

    let list: ImportList
    private(set) var rows: [Row]
    private(set) var searching = false

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var workers = 0
    /// Búsquedas simultáneas. Más de tres no acelera y arriesga que YouTube las frene.
    private static let parallel = 3

    init(list: ImportList, model: AppModel) {
        self.list = list
        self.model = model
        let songs = model.library.songs
        rows = list.songs.enumerated().map { index, item in
            if let song = ListImport.findInLibrary(item, songs: songs) { return Row(id: index, item: item, status: .owned(song.id)) }
            // Con enlace propio (listas de YouTube Music) el vídeo ya se conoce: no hay nada que buscar.
            if let link = item.link, let id = Metadata.videoID(from: link) {
                return Row(id: index, item: item, status: .found(ImportCandidate(id: id, title: item.title, author: item.artists.joined(separator: ", "), confident: true)))
            }
            // Lo que ya se buscó otra vez se recupera sin volver a buscar.
            if let cached = ImportCache.lookup(item) {
                if var candidate = cached {
                    // Lo guardado como dudoso se vuelve a valorar: la comparación pudo mejorar desde entonces.
                    if !candidate.confident { candidate.confident = ListImport.isConfident(item, title: candidate.title, author: candidate.author) }
                    return Row(id: index, item: item, status: .found(candidate), selected: candidate.confident)
                }
                return Row(id: index, item: item, status: .notFound, selected: false)
            }
            return Row(id: index, item: item, status: .pending)
        }
        markOwnedByVideo()
    }

    var pendingCount: Int { rows.filter { $0.status == .pending || $0.status == .searching }.count }

    /// Canciones de la lista que siguen sin resolver: ni están en la biblioteca ni se pidieron descargar.
    /// `requested` son los vídeos que ya están en la lista de descargas.
    func unresolvedCount(requested: Set<String>) -> Int {
        rows.filter { row in
            switch row.status {
            case .owned: return false
            case .found(let candidate): return !requested.contains(candidate.id)
            default: return true
            }
        }.count
    }

    /// Una canción encontrada puede estar ya en la biblioteca con otro título: se reconoce por el vídeo.
    private func markOwnedByVideo() {
        guard let model else { return }
        for index in rows.indices {
            if case .found(let candidate) = rows[index].status, let id = try? model.db.songID(ytid: candidate.id) {
                rows[index].status = .owned(id)
            }
        }
    }

    /// Vuelve a cruzar con la biblioteca (por ejemplo, tras terminar descargas).
    func refreshOwned() {
        guard let model else { return }
        let songs = model.library.songs
        for index in rows.indices {
            if case .owned(let id) = rows[index].status {
                // Pudo eliminarse de la biblioteca: vuelve a quedar pendiente.
                if model.library.song(id) == nil { rows[index].status = .pending }
            } else if rows[index].status != .searching, let song = ListImport.findInLibrary(rows[index].item, songs: songs) {
                rows[index].status = .owned(song.id)
            }
        }
        markOwnedByVideo()
    }

    func setSelected(_ value: Bool, for id: Int) {
        guard rows.indices.contains(id) else { return }
        rows[id].selected = value
    }

    func setAllSelected(_ value: Bool, where include: (Row) -> Bool) {
        for index in rows.indices where include(rows[index]) { rows[index].selected = value }
    }

    /// Fija a mano el vídeo de una canción (cuando la búsqueda falló o eligió otra versión).
    func setVideo(_ videoID: String, for id: Int) {
        guard rows.indices.contains(id) else { return }
        let candidate = ImportCandidate(id: videoID, title: rows[id].item.title, author: "", confident: true)
        ImportCache.store(candidate, for: rows[id].item)
        rows[id].status = .found(candidate)
        rows[id].selected = true
        markOwnedByVideo()
    }

    /// Vuelve a buscar una canción, olvidando el resultado anterior.
    func retry(_ id: Int) {
        guard rows.indices.contains(id), rows[id].status != .searching else { return }
        ImportCache.forget(rows[id].item)
        rows[id].status = .pending
        rows[id].selected = true
        startSearch()
    }

    func retryFailed() {
        for index in rows.indices { if case .failed = rows[index].status { rows[index].status = .pending } }
        startSearch()
    }

    func startSearch() {
        guard !searching, rows.contains(where: { $0.status == .pending }) else { return }
        searching = true
        generation += 1
        let current = generation
        workers = Self.parallel
        for _ in 0..<Self.parallel { Task { @MainActor in await self.work(current) } }
    }

    func stopSearch() {
        generation += 1
        searching = false
    }

    @MainActor private func work(_ current: Int) async {
        while current == generation, let index = rows.firstIndex(where: { $0.status == .pending }) {
            rows[index].status = .searching
            let item = rows[index].item
            do {
                let candidate = try await ListImport.search(item)
                ImportCache.store(candidate, for: item)
                if let candidate {
                    rows[index].status = .found(candidate)
                    rows[index].selected = candidate.confident
                    markOwnedByVideo()
                } else {
                    rows[index].status = .notFound
                    rows[index].selected = false
                }
            } catch {
                rows[index].status = .failed(error.localizedDescription)
            }
        }
        // Solo la tanda en curso apaga el indicador: una pausa ya lo apagó y pudo arrancar otra.
        if current == generation {
            workers -= 1
            if workers <= 0 { searching = false }
        }
    }
}
