import Foundation

/// Fuentes gratuitas y sin cuenta de las que salen las canciones: listas de usuarios de YouTube y de Deezer, y Wikipedia.
/// Solo se leen textos; no se descarga nada.
enum MusicSources {
    enum Kind: String, Codable { case youtube, deezer, page }

    struct Track: Equatable {
        var title: String
        var artist: String
    }

    /// Una lista de reproducción o una página, con lo que trae.
    struct Source: Equatable {
        var kind: Kind
        var title: String
        var url: String
        var tracks: [Track] = []
        /// Texto de la página (vacío en las listas).
        var text = ""
    }

    private static let maxLists = 12
    private static let maxTracks = 100
    /// Con menos canciones suelen ser listas de mezclas de una hora.
    private static let minTracks = 5
    /// Lecturas simultáneas. Más arriesga que las frenen.
    private static let parallel = 3

    /// Lee todas las fuentes a la vez. La que falle se queda fuera: la lista sale igual, con menos fuentes.
    static func collect(queries: [String], article: String) async -> [Source] {
        async let youtube = lists(queries, search: searchYouTube, read: readYouTube)
        async let deezer = lists(queries, search: searchDeezer, read: readDeezer)
        async let pages = wikipedia(article)
        return withoutCopies(await youtube + deezer) + (await pages)
    }

    private static func lists(_ queries: [String], search: (String) async throws -> [String], read: @escaping (String) async throws -> Source?) async -> [Source] {
        var found: [[String]] = []
        for query in queries { found.append((try? await search(query)) ?? []) }
        let ids = interleave(found, limit: maxLists)
        var sources: [Int: Source] = [:]
        await withTaskGroup(of: (Int, Source?).self) { group in
            var next = 0
            func add() {
                guard next < ids.count, !Task.isCancelled else { return }
                let index = next
                next += 1
                group.addTask { (index, try? await read(ids[index])) }
            }
            for _ in 0..<parallel { add() }
            for await (index, source) in group {
                if let source, source.tracks.count >= minTracks { sources[index] = source }
                add()
            }
        }
        return sources.sorted { $0.key < $1.key }.map(\.value)
    }

    /// Alterna los resultados de cada búsqueda, sin repetir, para que ninguna acapare el cupo.
    static func interleave(_ groups: [[String]], limit: Int) -> [String] {
        var seen = Set<String>(), result: [String] = []
        for position in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where position < group.count && result.count < limit {
                if seen.insert(group[position]).inserted { result.append(group[position]) }
            }
        }
        return result
    }

    /// Hay quien copia la lista de otro: dos listas casi iguales son una sola fuente, no una coincidencia.
    static func withoutCopies(_ sources: [Source]) -> [Source] {
        var kept: [(source: Source, titles: Set<String>)] = []
        for source in sources {
            let titles = Set(source.tracks.map { ListImport.plain($0.title) })
            let isCopy = kept.contains { Double($0.titles.intersection(titles).count) >= 0.8 * Double(max(1, $0.titles.union(titles).count)) }
            if !isCopy { kept.append((source, titles)) }
        }
        return kept.map(\.source)
    }

    // MARK: - YouTube

    private static func ytdlp(_ url: String, limit: Int) async throws -> Data {
        var args = ["--flat-playlist", "--dump-single-json", "--no-warnings", "--force-ipv4", "--playlist-end", "\(limit)"]
        if let deno = Paths.binary("deno") { args += ["--js-runtimes", "deno:\(deno.path)"] }
        return Data(try await Tools.run(Tools.require("yt-dlp"), args + [url], timeout: 60).stdout.utf8)
    }

    private static func searchYouTube(_ query: String) async throws -> [String] {
        // «sp=EgIQAw==» es el filtro «Listas de reproducción» de la búsqueda de YouTube.
        guard let url = address("https://www.youtube.com/results", ["search_query": query, "sp": "EgIQAw=="]) else { return [] }
        return parseYouTubeSearch(json: try await ytdlp(url.absoluteString, limit: 10))
    }

    static func parseYouTubeSearch(json data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let entries = root["entries"] as? [[String: Any]] else { return [] }
        // Las «RD…» son mezclas automáticas, no listas hechas por alguien.
        return entries.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("PL") }
    }

    private static func readYouTube(_ id: String) async throws -> Source? {
        let url = "https://www.youtube.com/playlist?list=\(id)"
        guard let list = DownloadManager.parsePlaylist(json: try await ytdlp(url, limit: maxTracks)) else { return nil }
        return Source(kind: .youtube, title: list.title, url: url, tracks: list.entries.map {
            Track(title: $0.title, artist: $0.uploader.replacingOccurrences(of: "\\s*-\\s*Topic\\s*$", with: "", options: [.regularExpression, .caseInsensitive]))
        })
    }

    // MARK: - Deezer

    private static func searchDeezer(_ query: String) async throws -> [String] {
        guard let url = address("https://api.deezer.com/search/playlist", ["q": query, "limit": "15"]) else { return [] }
        return parseDeezerSearch(json: try await URLSession.shared.data(from: url).0)
    }

    static func parseDeezerSearch(json data: Data) -> [String] {
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (root?["data"] as? [[String: Any]] ?? []).compactMap { list in
            // Las de muchos cientos de canciones son cajones de sastre.
            guard let id = list["id"] as? Int, let count = list["nb_tracks"] as? Int, (minTracks...400).contains(count) else { return nil }
            return "\(id)"
        }
    }

    private static func readDeezer(_ id: String) async throws -> Source? {
        guard let url = address("https://api.deezer.com/playlist/\(id)", [:]) else { return nil }
        return parseDeezerList(json: try await URLSession.shared.data(from: url).0, id: id)
    }

    static func parseDeezerList(json data: Data, id: String) -> Source? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracks = (root["tracks"] as? [String: Any])?["data"] as? [[String: Any]] else { return nil }
        return Source(kind: .deezer, title: root["title"] as? String ?? "Lista de Deezer", url: "https://www.deezer.com/playlist/\(id)",
                      tracks: tracks.prefix(maxTracks).compactMap { track in
                          guard let title = (track["title"] as? String)?.nilIfEmpty else { return nil }
                          return Track(title: title, artist: (track["artist"] as? [String: Any])?["name"] as? String ?? "")
                      })
    }

    // MARK: - Wikipedia

    private static func wikipedia(_ query: String) async -> [Source] {
        guard !query.trimmed.isEmpty,
              let search = address("https://es.wikipedia.org/w/api.php", ["action": "query", "list": "search", "srsearch": query, "srlimit": "3", "format": "json"]),
              let (data, _) = try? await URLSession.shared.data(from: search),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = (root["query"] as? [String: Any])?["search"] as? [[String: Any]] else { return [] }
        var pages: [Source] = []
        for title in hits.compactMap({ $0["title"] as? String }) {
            guard let url = address("https://es.wikipedia.org/w/api.php", ["action": "query", "prop": "extracts", "explaintext": "1", "titles": title, "format": "json"]),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let page = ((root["query"] as? [String: Any])?["pages"] as? [String: [String: Any]])?.values.first,
                  let link = address("https://es.wikipedia.org/wiki/" + title.replacingOccurrences(of: " ", with: "_"), [:]) else { continue }
            let text = musicParagraphs(page["extract"] as? String ?? "")
            if !text.isEmpty { pages.append(Source(kind: .page, title: "Wikipedia: \(title)", url: link.absoluteString, text: text)) }
        }
        return pages
    }

    /// Solo los párrafos que hablan de canciones: un artículo entero puede ser larguísimo.
    static func musicParagraphs(_ text: String, limit: Int = 12_000) -> String {
        var result = ""
        for line in text.components(separatedBy: .newlines) where line.range(of: "canci[oó]n|tema|m[uú]sica|disco|[«\"“]", options: [.regularExpression, .caseInsensitive]) != nil {
            guard result.count + line.count < limit else { break }
            result += line.trimmed + "\n"
        }
        return result
    }

    private static func address(_ base: String, _ query: [String: String]) -> URL? {
        guard var components = URLComponents(string: base) ?? base.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(.init(charactersIn: ":"))).flatMap(URLComponents.init(string:)) else { return nil }
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return components.url
    }
}
