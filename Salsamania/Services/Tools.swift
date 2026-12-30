import AVFoundation
import Foundation

struct ToolError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Ejecución de los binarios incluidos (yt-dlp, ffmpeg, aacgain).
enum Tools {
    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    static func require(_ name: String) throws -> URL {
        guard let url = Paths.binary(name) else { throw ToolError(message: "Falta el programa \(name)") }
        return url
    }

    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval = 300) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                let binDir = executable.deletingLastPathComponent().path
                env["PATH"] = "\(binDir):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                process.environment = env
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                var outData = Data(), errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                group.enter()
                DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                do {
                    try process.run()
                } catch {
                    // Se cierran los extremos de escritura para que los lectores terminen.
                    try? out.fileHandleForWriting.close()
                    try? err.fileHandleForWriting.close()
                    continuation.resume(throwing: ToolError(message: "No se pudo ejecutar \(executable.lastPathComponent): \(error.localizedDescription)"))
                    return
                }
                var timedOut = false
                let killer = DispatchWorkItem {
                    timedOut = true
                    process.terminate()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                process.waitUntilExit()
                killer.cancel()
                group.wait()
                if timedOut {
                    continuation.resume(throwing: ToolError(message: "La operación excedió el tiempo límite"))
                    return
                }
                continuation.resume(returning: Output(status: process.terminationStatus,
                                                      stdout: String(decoding: outData, as: UTF8.self),
                                                      stderr: String(decoding: errData, as: UTF8.self)))
            }
        }
    }

    static func audioDuration(_ url: URL) -> Int? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        return Int((Double(file.length) / file.processingFormat.sampleRate).rounded())
    }

    static func randomFolder() -> String { "m\(Int.random(in: 0..<100))" }

    /// Escribe las etiquetas ID3 de la canción en su MP3 (sin recodificar).
    static func writeID3(_ song: Song) async {
        guard let ffmpeg = Paths.binary("ffmpeg"), FileManager.default.fileExists(atPath: song.fileURL.path) else { return }
        var artist = song.artistNames
        if let c = song.cantante { artist += artist.isEmpty ? c : " con \(c)" }
        let tags = song.tags.filter { $0.id != Tag.recentID }.map(\.name)
        let year = Calendar(identifier: .gregorian).component(.year, from: song.createdAt)
        var meta: [String: String] = [
            "title": song.name, "artist": artist, "album_artist": artist,
            "track": String(song.id), "date": String(year),
            "comment": "vmusic_song_id=\(song.id); ytid=\(song.ytid); folder=\(song.folder); cantante=\(song.cantante ?? ""); tags=\(tags.joined(separator: "|"))",
        ]
        if let c = song.compositor { meta["composer"] = c }
        if let genre = tags.first { meta["genre"] = genre }
        let tmp = song.fileURL.deletingLastPathComponent().appendingPathComponent(".\(song.ytid).tagging.mp3")
        var args = ["-y", "-hide_banner", "-loglevel", "error", "-i", song.fileURL.path, "-map", "0:a:0", "-map_metadata", "-1",
                    "-map_chapters", "-1", "-c", "copy", "-id3v2_version", "3", "-write_id3v1", "1"]
        for (k, v) in meta.sorted(by: { $0.key < $1.key }) { args += ["-metadata", "\(k)=\(v)"] }
        args.append(tmp.path)
        guard let result = try? await run(ffmpeg, args, timeout: 60), result.status == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            return
        }
        _ = try? FileManager.default.replaceItemAt(song.fileURL, withItemAt: tmp)
    }
}

/// Búsqueda de portadas para canciones que no tienen.
enum CoverResolver {
    static func fetch(_ url: URL) async -> (data: Data, ext: String)? {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Salsamania/2.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let mime = response.mimeType ?? ""
        if mime.hasPrefix("image/") {
            let ext = mime.replacingOccurrences(of: "image/", with: "").replacingOccurrences(of: "jpeg", with: "jpg")
            return (data, ext)
        }
        // Página web: se usa su imagen og:image.
        guard mime.contains("html"), let html = String(data: data, encoding: .utf8),
              let image = Metadata.metaContent(html, property: "og:image"), let imageURL = URL(string: image), imageURL != url else { return nil }
        return await fetch(imageURL)
    }

    /// Portada automática: carátula del álbum (canciones antiguas de Apple Music) o miniatura de YouTube.
    static func automatic(for song: Song) async -> (data: Data, ext: String)? {
        if !song.ytid.isEmpty, song.ytid.allSatisfy(\.isNumber) {
            guard let lookup = URL(string: "https://itunes.apple.com/lookup?id=\(song.ytid)&country=co"),
                  let (data, _) = try? await URLSession.shared.data(from: lookup),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let first = (json["results"] as? [[String: Any]])?.first,
                  let art = first["artworkUrl100"] as? String,
                  let url = URL(string: art.replacingOccurrences(of: "100x100", with: "600x600")) else { return nil }
            return await fetch(url)
        }
        guard song.ytid.count == 11 else { return nil }
        return await youtubeMusic(videoID: song.ytid)
    }

    /// Dirección de la página de YouTube Music cuya imagen es la carátula cuadrada del álbum.
    static func youtubeMusicPage(videoID: String) -> URL? {
        URL(string: "https://music.youtube.com/watch?v=\(videoID)&list=RDAMVM\(videoID)")
    }

    /// Dirección de la carátula cuadrada publicada por YouTube Music para ese vídeo.
    static func youtubeMusicCoverURL(videoID: String) async -> URL? {
        guard let page = youtubeMusicPage(videoID: videoID) else { return nil }
        var request = URLRequest(url: page, timeoutInterval: 20)
        request.setValue("Salsamania/2.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request), let html = String(data: data, encoding: .utf8),
              let image = Metadata.metaContent(html, property: "og:image") else { return nil }
        // La imagen original mide 3000 px; se pide a 800.
        let sized = image.contains("googleusercontent.com") && !image.contains("=") ? image + "=w800-h800" : image
        return URL(string: sized)
    }

    /// Portada de YouTube: la carátula de YouTube Music. La miniatura del vídeo (con franjas negras) solo es el último recurso.
    static func youtubeMusic(videoID: String) async -> (data: Data, ext: String)? {
        if let url = await youtubeMusicCoverURL(videoID: videoID), let cover = await fetch(url) { return cover }
        guard let fallback = URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg") else { return nil }
        return await fetch(fallback)
    }
}

/// Lectura de metadatos de YouTube / YouTube Music.
enum Metadata {
    struct Info {
        var title: String
        var artists: [String]
        var thumbnail: URL?
    }

    /// Título sin las coletillas de los videos: «(Official Video)», «[Letra]», «(4K)»…
    static func cleanTitle(_ title: String) -> String {
        let noise = "\\s*[\\(\\[][^\\)\\]]*\\b(?:official|oficial|video|vídeo|audio|lyrics?|letra|visualizer|hd|hq|4k)\\b[^\\)\\]]*[\\)\\]]"
        return title.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive]).nilIfEmpty ?? title.trimmed
    }

    static func metaContent(_ html: String, property: String) -> String? {
        let pattern = "<meta[^>]+(?:property|name)=[\"']\(NSRegularExpression.escapedPattern(for: property))[\"'][^>]*content=[\"']([^\"']+)[\"']"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[range]).replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Extrae el id de vídeo de enlaces de YouTube, YouTube Music o youtu.be.
    static func videoID(from text: String) -> String? {
        guard let components = URLComponents(string: text.trimmed), let host = components.host?.lowercased() else { return nil }
        var candidate: String?
        if host.hasSuffix("youtu.be") {
            candidate = components.path.split(separator: "/").first.map(String.init)
        } else if host.hasSuffix("youtube.com") {
            if let v = components.queryItems?.first(where: { $0.name == "v" })?.value {
                candidate = v
            } else {
                let parts = components.path.split(separator: "/").map(String.init)
                if let i = parts.firstIndex(where: { ["embed", "v", "shorts", "live"].contains($0) }), i + 1 < parts.count { candidate = parts[i + 1] }
            }
        }
        guard let id = candidate, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return id
    }

    static func capitalizeFirst(_ text: String) -> String {
        let t = text.trimmed
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// Artistas de la biblioteca cuyo nombre lleva un separador («Wisin y Yandel»): no se parten.
    /// Lo actualiza la biblioteca al cargar.
    static var knownGroups: [String] = []

    /// Separa "A, B & C feat. D" en nombres individuales y quita el sufijo "- Topic".
    /// Los dúos y grupos que ya existen como artista se respetan enteros.
    static func splitArtists(_ raw: String) -> [String] {
        var cleaned = raw.replacingOccurrences(of: "\\s*-\\s*Topic\\s*$", with: "", options: [.regularExpression, .caseInsensitive])
        // Los grupos conocidos se cambian por una marca antes de partir y se devuelven con su nombre en la biblioteca.
        var groups: [String] = []
        for name in knownGroups.sorted(by: { $0.count > $1.count }) {
            guard let range = cleaned.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            cleaned.replaceSubrange(range, with: "\u{1E}\(groups.count)\u{1E}")
            groups.append(name)
        }
        let parts = splitParts(cleaned).map { part in
            groups.indices.reduce(part) { $0.replacingOccurrences(of: "\u{1E}\($1)\u{1E}", with: groups[$1]) }
        }
        var seen = Set<String>()
        return parts.filter { seen.insert($0.normalizedForSearch).inserted }
    }

    /// Parte por comas, «&», «y», «feat.»… «y», «&» y «and» no parten un nombre de orquesta:
    /// «Fruko y sus Tesos», «Willie Colón y su Orquesta».
    static func splitParts(_ text: String) -> [String] {
        let band = "(?!\\s*(?:sus?|his|her|their)\\b)"
        let separators = "\\s*(?:,|;|/|&\(band)|\\+|\\s+y\\s+\(band)|\\s+and\\s+\(band)|\\s+feat\\.?\\s+|\\s+featuring\\s+|\\s+ft\\.?\\s+|\\s+x\\s+)\\s*"
        return text.replacingOccurrences(of: separators, with: "\u{1F}", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\u{1F}").map { String($0).trimmed }.filter { !$0.isEmpty }
    }

    static func fetch(videoID: String) async -> Info? {
        guard var components = URLComponents(string: "https://www.youtube.com/oembed") else { return nil }
        components.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoID)"), URLQueryItem(name: "format", value: "json")]
        guard let url = components.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // La portada sale de YouTube Music (cuadrada); la miniatura del vídeo trae franjas negras.
        let cover = await CoverResolver.youtubeMusicCoverURL(videoID: videoID)
        return Info(title: capitalizeFirst(json["title"] as? String ?? ""),
                    artists: splitArtists(json["author_name"] as? String ?? ""),
                    thumbnail: cover ?? (json["thumbnail_url"] as? String).flatMap(URL.init(string:)))
    }
}

/// Coincidencia aproximada de nombres de artista con los de la biblioteca.
enum ArtistMatcher {
    private static func normalize(_ name: String) -> String {
        var s = " " + name.normalizedForSearch + " "
        for token in [" & ", " + ", " and ", " x "] { s = s.replacingOccurrences(of: token, with: " y ") }
        s = s.replacingOccurrences(of: "\\b(feat|ft|featuring)\\.?\\b", with: " ", options: .regularExpression)
        return s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private static func score(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        if a.count >= 4, b.count >= 4, a.contains(b) || b.contains(a) { return 0.92 }
        let ta = a.split(separator: " "), tb = b.split(separator: " ")
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        let common = Set(ta).intersection(Set(tb)).count
        var value = Double(common) / Double(max(ta.count, tb.count))
        if ta.first == tb.first { value += 0.08 }
        if tb.count == 1 && ta.count > 1 { value -= 0.12 }
        return value
    }

    /// Devuelve el artista coincidente y si la coincidencia es exacta.
    static func match(_ name: String, in artists: [Artist]) -> (artist: Artist, exact: Bool)? {
        let plain = name.trimmed.lowercased()
        if let exact = artists.first(where: { $0.name.trimmed.lowercased() == plain }) { return (exact, true) }
        let target = normalize(name)
        guard !target.isEmpty else { return nil }
        let best = artists.map { ($0, score(target, normalize($0.name))) }.max { $0.1 < $1.1 }
        guard let best, best.1 >= 0.95 else { return nil }
        return (best.0, best.1 >= 1)
    }
}
