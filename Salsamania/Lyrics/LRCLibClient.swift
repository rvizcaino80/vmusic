import Foundation

struct LRCLibTrack: Decodable, Equatable {
    var id: Int?
    var trackName: String?
    var artistName: String?
    var albumName: String?
    var duration: Double?
    var instrumental: Bool?
    var plainLyrics: String?
    var syncedLyrics: String?

    var hasSynced: Bool { !(syncedLyrics ?? "").trimmed.isEmpty }
    var hasPlain: Bool { !(plainLyrics ?? "").trimmed.isEmpty }
}

/// Etapa 1: busca letras en LRCLIB (https://lrclib.net). No requiere clave.
final class LRCLibClient {
    private let session: URLSession
    private let base = URL(string: "https://lrclib.net")!

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.httpMaximumConnectionsPerHost = 2
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        config.httpAdditionalHeaders = ["User-Agent": "Salsamania/\(version)"]
        session = URLSession(configuration: config)
    }

    /// Coincidencia exacta; el servidor tolera ±2 s de diferencia en la duración. nil si no existe.
    func get(title: String, artist: String, album: String?, duration: TimeInterval) async throws -> LRCLibTrack? {
        var items = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist),
                     URLQueryItem(name: "duration", value: String(Int(duration.rounded())))]
        if let album, !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        guard let data = try await request("/api/get", items) else { return nil }
        return try JSONDecoder().decode(LRCLibTrack.self, from: data)
    }

    func search(title: String, artist: String) async throws -> [LRCLibTrack] {
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
        guard let data = try await request("/api/search", items) else { return [] }
        return try JSONDecoder().decode([LRCLibTrack].self, from: data)
    }

    /// nil cuando el servidor responde 404. Un único reintento, tras 2 s, ante errores 5xx.
    private func request(_ path: String, _ items: [URLQueryItem]) async throws -> Data? {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = items
        guard let url = components.url else { throw ToolError(message: "Búsqueda de letra no válida") }
        for attempt in 0..<2 {
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return nil }
            if (200..<300).contains(status) { return data }
            if status >= 500, attempt == 0 {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            throw ToolError(message: "LRCLIB respondió \(status)")
        }
        return nil
    }

    /// Quita del título lo que cambia de una edición a otra: «(Remastered 2011)», «- Radio Edit», «feat. …».
    static func normalizeTitle(_ title: String) -> String {
        var text = title
        let noise = "remaster|remasterizad|radio edit|edit|version|versión|en vivo|live|bonus|single|album|álbum|mono|stereo|explicit|deluxe|feat|ft\\.|con "
        let patterns = [
            "\\s*[\\(\\[][^\\)\\]]*(?:\(noise))[^\\)\\]]*[\\)\\]]",
            "\\s+-\\s+[^-]*(?:\(noise))[^-]*$",
            "\\s+(?:feat\\.?|ft\\.?|featuring)\\s+.*$",
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let cleaned = text.trimmed
        return cleaned.isEmpty ? title.trimmed : cleaned
    }

    /// Candidatos del respaldo: fuera los que difieren más de 10 s, y primero los de duración más cercana.
    static func candidates(_ tracks: [LRCLibTrack], duration: TimeInterval, tolerance: TimeInterval = 10) -> [LRCLibTrack] {
        tracks.filter { abs(($0.duration ?? .infinity) - duration) <= tolerance }
            .sorted { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
    }
}
