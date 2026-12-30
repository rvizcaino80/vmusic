import AVFoundation

/// Archivos que acompañan al video: «‹nombre› - capítulos.txt», para pegar en la descripción de YouTube, y «‹nombre›.srt», con las letras.
/// Nunca tocan el video: si fallan, solo se avisa.
struct SessionExports {
    private(set) var chapterText = ""
    private(set) var chapters = 0
    /// Canciones con letra en el .srt, de las que hay en los capítulos.
    private(set) var withLyrics = 0
    private(set) var songs = 0
    private(set) var failure: String?

    static func chaptersURL(_ video: URL) -> URL { sibling(video, " - capítulos.txt") }
    static func lyricsURL(_ video: URL) -> URL { sibling(video, ".srt") }

    private static func sibling(_ video: URL, _ suffix: String) -> URL {
        video.deletingLastPathComponent().appendingPathComponent(video.deletingPathExtension().lastPathComponent + suffix)
    }

    /// Ya existe el video o alguno de sus acompañantes.
    static func exists(_ video: URL) -> Bool {
        [video, chaptersURL(video), lyricsURL(video)].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// `seconds` es la duración final del video; sin ella se le pregunta al archivo.
    static func write(_ timeline: SessionTimeline, video: URL, seconds: Double?, cache: LyricsCache) async -> SessionExports {
        var result = SessionExports()
        var end = seconds
        if end == nil { end = try? await AVURLAsset(url: video).load(.duration).seconds }
        guard let end, end > 0 else {
            result.failure = "No se pudieron crear los capítulos ni las letras."
            return result
        }
        let chapters = timeline.chapters(end: end)
        result.chapters = chapters.count
        result.chapterText = timeline.chapterText(chapters)
        let main = Set(chapters.map(\.song))
        result.songs = main.count
        var lyrics: [Int64: SessionTimeline.Lyrics] = [:]
        for track in timeline.tracks {
            guard let hash = LyricsCache.fileHash(URL(fileURLWithPath: track.file)) else { continue }
            lyrics[track.id] = SessionTimeline.Lyrics(cache.load(hash)?.lyrics, offset: cache.offset(hash))
        }
        let cues = timeline.cues(lyrics: lyrics, end: end)
        result.withLyrics = main.intersection(cues.map(\.song)).count
        var failed: [String] = []
        if !chapters.isEmpty { save(result.chapterText, to: chaptersURL(video), "los capítulos", &failed) }
        if !cues.isEmpty { save(SessionTimeline.srt(cues), to: lyricsURL(video), "las letras", &failed) }
        if !failed.isEmpty { result.failure = "No se pudieron guardar \(failed.joined(separator: " ni ")): el video está completo." }
        return result
    }

    private static func save(_ text: String, to url: URL, _ what: String, _ failed: inout [String]) {
        do { try Data(text.utf8).write(to: url, options: .atomic) } catch {
            AudioLog.write("Grabación: no se pudo guardar \(url.lastPathComponent) · \(error.localizedDescription)")
            failed.append(what)
        }
    }

    /// Lo que se cuenta en el aviso del final.
    var note: String {
        var parts: [String] = []
        if chapters > 0, chapters < SessionTimeline.minChapters { parts.append("YouTube no mostrará capítulos: hacen falta al menos tres canciones.") }
        if songs > 0 { parts.append(withLyrics == 0 ? "Sin archivo de letras: ninguna canción tiene letra sincronizada." : "Letras de \(withLyrics) de \(songs) \(songs == 1 ? "canción" : "canciones").") }
        if let failure { parts.append(failure) }
        return parts.joined(separator: " ")
    }
}

/// Copia en disco de la línea de tiempo mientras se graba, por si la app se cierra de golpe.
enum TimelineBackup {
    private struct Content: Codable {
        let video: String
        let timeline: SessionTimeline
    }

    private static let url = Paths.appSupport.appendingPathComponent("recording-timeline.json")
    private static let queue = DispatchQueue(label: "salsamania.grabacion.lineadetiempo", qos: .utility)

    static func save(_ timeline: SessionTimeline, video: URL) {
        queue.async { try? JSONEncoder().encode(Content(video: video.path, timeline: timeline)).write(to: url, options: .atomic) }
    }

    static func load(video: URL) -> SessionTimeline? {
        queue.sync {
            guard let data = try? Data(contentsOf: url), let content = try? JSONDecoder().decode(Content.self, from: data), content.video == video.path else { return nil }
            return content.timeline
        }
    }

    static func clear() { queue.sync { try? FileManager.default.removeItem(at: url) } }
}
