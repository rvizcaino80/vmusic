import Foundation
import UserNotifications

struct DownloadRequest {
    var videoID: String
    var title: String
    var cantante: String?
    var compositor: String?
    var note: String?
    var artistIDs: [Int64]
    var tagIDs: [Int64]
    var coverURL: URL?
    /// Playlist a la que se agrega la canción al terminar de descargarse.
    var playlist: PlaylistTarget? = nil
    /// Ajustes que llegan con una canción compartida y se aplican en cuanto queda guardada.
    var extras: SongExtras? = nil
}

/// Trabajo hecho sobre una canción que viaja con ella al compartirla.
struct SongExtras {
    var start: Double?
    var end: Double?
    var speed = 0
    var noCrossfade = false
    var noCrossfadeIn = false
}

/// Playlist de destino de una descarga y el orden original de la lista de YouTube (identificadores de video).
struct PlaylistTarget {
    var id: Int64
    var order: [String]
}

struct DownloadTask: Identifiable {
    enum State: Equatable {
        case queued, downloading, saving, done
        case failed(String)
    }

    let id = UUID()
    let videoID: String
    let title: String
    var state: State = .queued
    /// Lo que se pidió descargar, para poder reintentar.
    var request: DownloadRequest?
    var startedAt: Date?
    /// Reintento pendiente por un bloqueo temporal de YouTube (nil si no está esperando).
    var blockRetry: YouTubeBlock.Retry?

    var isActive: Bool { state == .queued || state == .downloading || state == .saving }
    var isRunning: Bool { state == .downloading || state == .saving }
}

/// Descargas de YouTube / YouTube Music e importación de MP3 locales.
@Observable
final class DownloadManager {
    private(set) var tasks: [DownloadTask] = []
    /// Al abrir el panel Descargar, mostrar la pestaña de descargas (se pide tras encolar una tanda).
    var revealList = false
    /// Duración media de las descargas terminadas en esta sesión, para estimar lo que falta.
    private(set) var averageSeconds: Double?
    @ObservationIgnored private var finishedCount = 0
    @ObservationIgnored weak var model: AppModel?

    var activeCount: Int { tasks.filter(\.isActive).count }
    var queuedCount: Int { tasks.filter { $0.state == .queued }.count }
    var runningCount: Int { tasks.filter(\.isRunning).count }
    var doneCount: Int { tasks.filter { $0.state == .done }.count }
    var failedCount: Int { tasks.filter { if case .failed = $0.state { return true } else { return false } }.count }

    /// Tiempo estimado para terminar lo que está en curso y en espera (nil si aún no hay con qué calcular).
    var estimatedRemaining: Double? {
        guard let averageSeconds, activeCount > 0 else { return nil }
        return Double(activeCount) * averageSeconds / Double(Self.maxConcurrent)
    }

    /// Quita una descarga de la lista. Si estaba en espera, ya no se descarga.
    func dismiss(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        tasks.removeAll { $0.id == id }
        // La que esperaba para reintentar ocupaba un hueco.
        pump()
    }

    /// Cancela todas las que están en espera. Las que ya se están descargando terminan.
    func cancelQueued() {
        waiting.removeAll()
        tasks.removeAll { $0.state == .queued }
    }

    /// Quita de la lista solo las completadas. Las que esperan o se están descargando no se tocan.
    func clearDone() {
        tasks = tasks.filter { task in
            if case .done = task.state { return false }
            return true
        }
        // Por si alguna descarga en espera se hubiera quedado sin arrancar.
        pump()
    }

    /// Vuelve a poner en cola una descarga fallida.
    func retry(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), case .failed = tasks[index].state, let request = tasks[index].request else { return }
        if (try? model?.db.songExists(ytid: request.videoID)) == true {
            tasks[index].state = .failed("Esa canción ya está en la biblioteca")
            return
        }
        tasks[index].state = .queued
        waiting.append((id, request))
        pump()
    }

    func retryFailed() {
        for task in tasks { if case .failed = task.state { retry(task.id) } }
    }

    private func update(_ id: UUID, _ state: DownloadTask.State) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].state = state
    }

    // MARK: - Descarga

    /// Descargas simultáneas como máximo; el resto espera en cola.
    private static let maxConcurrent = 2
    @ObservationIgnored private var waiting: [(id: UUID, request: DownloadRequest)] = []

    func start(_ request: DownloadRequest) {
        guard let model else { return }
        let alreadyRunning = tasks.contains { $0.videoID == request.videoID && $0.isActive }
        let task = DownloadTask(videoID: request.videoID, title: request.title, request: request)
        tasks.insert(task, at: 0)
        if alreadyRunning {
            update(task.id, .failed("Esa canción ya se está descargando"))
            return
        }
        if (try? model.db.songExists(ytid: request.videoID)) == true {
            update(task.id, .failed("Esa canción ya está en la biblioteca"))
            return
        }
        waiting.append((task.id, request))
        pump()
    }

    /// Arranca las descargas en espera mientras haya hueco.
    private func pump() {
        while tasks.filter(\.isRunning).count < Self.maxConcurrent, !waiting.isEmpty {
            let next = waiting.removeFirst()
            // Pudo cerrarse desde la lista antes de empezar.
            guard let task = tasks.first(where: { $0.id == next.id }) else { continue }
            update(task.id, .downloading)
            if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index].startedAt = Date() }
            run(task, next.request)
        }
    }

    private func run(_ task: DownloadTask, _ request: DownloadRequest) {
        guard let model else { return }
        Task { @MainActor in
            var downloaded: URL?
            var saved = false
            do {
                let folder = Tools.randomFolder()
                let dest = try await Self.download(videoID: request.videoID, folder: folder) { @MainActor retry in
                    // Se quitó de la lista mientras esperaba: no se reintenta.
                    guard let index = self.tasks.firstIndex(where: { $0.id == task.id }) else { throw CancellationError() }
                    self.tasks[index].blockRetry = retry
                    // La espera no cuenta para estimar lo que tarda una descarga.
                    if retry == nil { self.tasks[index].startedAt = Date() }
                }
                downloaded = dest
                update(task.id, .saving)
                guard let duration = Tools.audioDuration(dest) else { throw ToolError(message: "No se pudo leer la duración del mp3") }
                let id = try model.db.insertSong(ytid: request.videoID, folder: folder, name: request.title, duration: duration,
                                                 cantante: request.cantante, compositor: request.compositor, note: request.note,
                                                 artistIDs: request.artistIDs, tagIDs: request.tagIDs)
                saved = true
                if let extras = request.extras {
                    // Las marcas no pueden quedar fuera de lo que dura el archivo descargado.
                    let limit = Double(duration)
                    let start = extras.start.flatMap { $0 < limit ? $0 : nil }
                    let end = extras.end.flatMap { $0 <= limit && $0 > (start ?? 0) ? $0 : nil }
                    if start != nil || end != nil { try? model.db.updateMarkers(id: id, start: start, end: end) }
                    if extras.speed != 0 { try? model.db.saveSpeed(id: id, speed: extras.speed) }
                    if extras.noCrossfade { try? model.db.setNoCrossfade(id: id, value: true) }
                    if extras.noCrossfadeIn { try? model.db.setNoCrossfadeIn(id: id, value: true) }
                }
                if let target = request.playlist { addToPlaylist(songID: id, videoID: request.videoID, target: target) }
                var cover: (data: Data, ext: String)?
                if let coverURL = request.coverURL { cover = await CoverResolver.fetch(coverURL) }
                if cover == nil { cover = await CoverResolver.youtubeMusic(videoID: request.videoID) }
                if let cover { CoverStore.shared.save(data: cover.data, ytid: request.videoID, ext: cover.ext) }
                model.library.reload(refreshRecent: true)
                if let song = model.library.song(id) {
                    await Tools.writeID3(song)
                    model.analyzer.analyze(song)
                }
                update(task.id, .done)
                // Las terminadas se quedan en la lista de descargas hasta que se quiten desde ahí.
                if let started = tasks.first(where: { $0.id == task.id })?.startedAt {
                    let seconds = Date().timeIntervalSince(started)
                    finishedCount += 1
                    averageSeconds = ((averageSeconds ?? seconds) * Double(finishedCount - 1) + seconds) / Double(finishedCount)
                }
                // Con una tanda grande no se avisa de cada canción, solo al terminar todas.
                if activeCount == 0 {
                    notify(title: doneCount > 1 ? "Descargas completadas" : "Descarga completada", body: doneCount > 1 ? "\(doneCount) canciones" : request.title)
                }
            } catch {
                // Si no llegó a guardarse en la biblioteca, no se deja el MP3 suelto en la carpeta de música.
                if !saved, let downloaded { try? FileManager.default.removeItem(at: downloaded) }
                update(task.id, .failed(error.localizedDescription))
            }
            pump()
        }
    }

    /// Dónde va una canción recién descargada dentro de la playlist: justo después de la canción más
    /// cercana que la precede en la lista original y ya está en la playlist; si no hay ninguna, al principio.
    static func placing(_ songID: Int64, videoID: String, order: [String], in current: [Int64], songIDFor: (String) -> Int64?) -> [Int64] {
        guard !current.contains(songID) else { return current }
        var result = current
        let position = order.firstIndex(of: videoID) ?? order.count
        for previous in order[..<position].reversed() {
            if let id = songIDFor(previous), let index = result.lastIndex(of: id) {
                result.insert(songID, at: index + 1)
                return result
            }
        }
        // Sin anteriores: delante de la primera posterior que ya esté, o al final si la playlist tenía otras canciones.
        for later in order.dropFirst(position + 1) {
            if let id = songIDFor(later), let index = result.firstIndex(of: id) {
                result.insert(songID, at: index)
                return result
            }
        }
        result.append(songID)
        return result
    }

    private func addToPlaylist(songID: Int64, videoID: String, target: PlaylistTarget) {
        guard let model else { return }
        do {
            // Pudo borrarse la playlist mientras se descargaba.
            guard try model.db.playlistExists(id: target.id) else { return }
            let current = try model.db.playlistSongIDs(id: target.id)
            let updated = Self.placing(songID, videoID: videoID, order: target.order, in: current) { try? model.db.songID(ytid: $0) }
            try model.db.setPlaylistSongs(id: target.id, songIDs: updated)
            model.reloadPlaylists()
        } catch {
            model.report(error)
        }
    }

    /// Solo IPv4: en redes con IPv6 anunciado pero sin salida, yt-dlp se quedaba esperando sin dar error.
    private static let networkArgs = ["--force-ipv4"]

    /// Baja con yt-dlp el audio original de un vídeo a la carpeta de trabajo y devuelve el archivo.
    /// Si YouTube la bloquea, espera y reintenta (ver `YouTubeBlock`).
    private static func fetchSource(videoID: String, into work: URL, ytdlp: URL, ffmpeg: URL, delays: [TimeInterval] = YouTubeBlock.delays,
                                    onRetry: (YouTubeBlock.Retry?) async throws -> Void = { _ in }) async throws -> URL {
        try await YouTubeBlock.retrying(delays: delays, onRetry: onRetry) {
            try await fetchSourceOnce(videoID: videoID, into: work, ytdlp: ytdlp, ffmpeg: ffmpeg)
        }
    }

    private static func fetchSourceOnce(videoID: String, into work: URL, ytdlp: URL, ffmpeg: URL) async throws -> URL {
        var args = ["--no-playlist"] + networkArgs
        if let deno = Paths.binary("deno") { args += ["--js-runtimes", "deno:\(deno.path)"] }
        // Caché propia y vacía en cada descarga: con una compartida y `--rm-cache-dir`, dos descargas
        // simultáneas intentaban borrarla a la vez y una de ellas fallaba.
        args += ["-f", "bestaudio/best", "-o", work.appendingPathComponent("%(id)s.%(ext)s").path,
                 "--cache-dir", work.appendingPathComponent("cache").path, "-i",
                 "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path, "https://www.youtube.com/watch?v=\(videoID)"]
        let result = try await Tools.run(ytdlp, args)
        guard let source = (try? FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil))?
            .first(where: { $0.lastPathComponent.hasPrefix(videoID) && $0.pathExtension != "part" }) else {
            throw YouTubeBlock.error(stderr: result.stderr, limit: 400, fallback: "No se pudo descargar el audio")
        }
        return source
    }

    /// Minutos de audio que se conservan al bajar el sonido de un efecto.
    static let effectMinutes = 10

    /// Baja el audio de un vídeo para usarlo como sonido de un efecto: tal cual, sin recortar silencios ni
    /// tocar la ganancia (el recorte lo hace el usuario con las marcas). Devuelve un archivo temporal M4A
    /// que el llamador debe borrar; de vídeos largos se queda con los primeros minutos.
    static func downloadEffectAudio(videoID: String) async throws -> URL {
        let fm = FileManager.default
        let ytdlp = try Tools.require("yt-dlp")
        let ffmpeg = try Tools.require("ffmpeg")
        let work = fm.temporaryDirectory.appendingPathComponent("salsamania-fx-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        // El panel de efectos espera el resultado: un solo reintento, el más corto.
        let source = try await fetchSource(videoID: videoID, into: work, ytdlp: ytdlp, ffmpeg: ffmpeg, delays: Array(YouTubeBlock.delays.prefix(1)))
        let dest = fm.temporaryDirectory.appendingPathComponent("salsamania-fx-\(UUID().uuidString).m4a")
        let convert = try await Tools.run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", source.path, "-vn",
                                                   "-t", String(effectMinutes * 60), "-c:a", "aac", "-b:a", "192k", dest.path])
        guard convert.status == 0, fm.fileExists(atPath: dest.path) else {
            try? fm.removeItem(at: dest)
            throw ToolError(message: "No se pudo convertir el audio: \(String(convert.stderr.trimmed.suffix(300)))")
        }
        return dest
    }

    /// Descarga el audio, lo convierte a MP3 192k recortando silencios y normaliza la ganancia.
    static func download(videoID: String, folder: String, saveAs name: String? = nil,
                         onRetry: (YouTubeBlock.Retry?) async throws -> Void = { _ in }) async throws -> URL {
        let fm = FileManager.default
        let ytdlp = try Tools.require("yt-dlp")
        let ffmpeg = try Tools.require("ffmpeg")
        let work = fm.temporaryDirectory.appendingPathComponent("salsamania-dl-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let source = try await fetchSource(videoID: videoID, into: work, ytdlp: ytdlp, ffmpeg: ffmpeg, onRetry: onRetry)

        let folderURL = Paths.musicDir.appendingPathComponent(folder)
        try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let dest = folderURL.appendingPathComponent("\(name ?? videoID).mp3")
        let trim = "areverse,atrim=start=0.2,silenceremove=start_periods=1:start_silence=0.1:start_threshold=0.02"
        let convert = try await Tools.run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", source.path, "-vn", "-b:a", "192k", "-af", "\(trim),\(trim)", dest.path])
        guard convert.status == 0, fm.fileExists(atPath: dest.path) else {
            try? fm.removeItem(at: dest)
            throw ToolError(message: "No se pudo convertir el audio: \(String(convert.stderr.trimmed.suffix(300)))")
        }
        // Normalización de ganancia por pista, sin clipping. Se espera a que termine antes de seguir.
        if let aacgain = Paths.binary("aacgain") { _ = try? await Tools.run(aacgain, ["-r", "-k", dest.path], timeout: 120) }
        return dest
    }

    // MARK: - Playlists

    struct PlaylistEntry: Identifiable, Equatable {
        let id: String
        var title: String
        var uploader: String
        var seconds: Int
    }

    /// Identificador de playlist de un enlace de YouTube o YouTube Music (parámetro `list`).
    static func playlistID(from text: String) -> String? {
        guard let components = URLComponents(string: text.trimmed), let host = components.host?.lowercased(),
              host.hasSuffix("youtube.com") || host.hasSuffix("youtu.be"),
              let list = components.queryItems?.first(where: { $0.name == "list" })?.value, !list.isEmpty else { return nil }
        // Las listas "RD…" son mezclas automáticas de YouTube: no tienen contenido fijo que descargar.
        // La excepción son las "RDCLAK…", que son las playlists que publica YouTube Music y sí son fijas.
        if list.hasPrefix("RD") && !list.hasPrefix("RDCLAK") { return nil }
        return list
    }

    /// Interpreta la salida JSON de `yt-dlp --flat-playlist --dump-single-json`.
    static func parsePlaylist(json data: Data) -> (title: String, entries: [PlaylistEntry])? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["entries"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        let entries: [PlaylistEntry] = raw.compactMap { item in
            guard let id = item["id"] as? String, id.count == 11, seen.insert(id).inserted else { return nil }
            let title = (item["title"] as? String ?? "").trimmed
            // Vídeos privados o eliminados no se pueden descargar.
            guard !title.isEmpty, title != "[Private video]", title != "[Deleted video]" else { return nil }
            let uploader = (item["uploader"] as? String) ?? (item["channel"] as? String) ?? ""
            return PlaylistEntry(id: id, title: Metadata.capitalizeFirst(title), uploader: uploader, seconds: Int((item["duration"] as? Double) ?? 0))
        }
        return (root["title"] as? String ?? "Playlist", entries)
    }

    /// Lee las canciones de una playlist sin descargar nada.
    /// Con `allowEmpty`, una playlist recién creada y sin canciones no es un error.
    func fetchPlaylist(listID: String, allowEmpty: Bool = false) async throws -> (title: String, entries: [PlaylistEntry]) {
        let ytdlp = try Tools.require("yt-dlp")
        var args = ["--flat-playlist", "--dump-single-json", "--no-warnings"] + Self.networkArgs
        if let deno = Paths.binary("deno") { args += ["--js-runtimes", "deno:\(deno.path)"] }
        args.append("https://www.youtube.com/playlist?list=\(listID)")
        let result = try await Tools.run(ytdlp, args, timeout: 120)
        guard let parsed = Self.parsePlaylist(json: Data(result.stdout.utf8)), allowEmpty || !parsed.entries.isEmpty else {
            throw YouTubeBlock.error(stderr: result.stderr, limit: 300, fallback: "No se pudo leer la playlist")
        }
        return parsed
    }

    // MARK: - Importar MP3 local

    func importMP3(file: URL, name: String, cantante: String?, compositor: String?, artistIDs: [Int64], tagIDs: [Int64]) async throws -> Int64 {
        guard let model else { throw ToolError(message: "La app no está lista") }
        let fm = FileManager.default
        let ytid = "\(Int(Date().timeIntervalSince1970 * 1000))\(String(Int.random(in: 0..<Int(pow(36.0, 6))), radix: 36))"
        let folder = Tools.randomFolder()
        let folderURL = Paths.musicDir.appendingPathComponent(folder)
        try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let dest = folderURL.appendingPathComponent("\(ytid).mp3")
        var converted = false
        if let ffmpeg = Paths.binary("ffmpeg"),
           let result = try? await Tools.run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", file.path, "-vn", "-b:a", "192k", dest.path]) {
            converted = result.status == 0 && fm.fileExists(atPath: dest.path)
        }
        if !converted {
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: file, to: dest)
        }
        guard let duration = Tools.audioDuration(dest) else {
            try? fm.removeItem(at: dest)
            throw ToolError(message: "No se pudo leer la duración del mp3")
        }
        let id: Int64
        do {
            id = try model.db.insertSong(ytid: ytid, folder: folder, name: name, duration: duration, cantante: cantante,
                                         compositor: compositor, note: nil, artistIDs: artistIDs, tagIDs: tagIDs)
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        model.library.reload(refreshRecent: true)
        if let song = model.library.song(id) { await Tools.writeID3(song) }
        return id
    }

    // MARK: - Reparar canciones sin archivo

    /// Vuelve a crear el archivo de audio de una canción descargándolo de un vídeo de YouTube.
    func restoreAudio(for song: Song, fromVideo videoID: String) async throws {
        _ = try await Self.download(videoID: videoID, folder: song.folder, saveAs: song.ytid)
        await finishRestore(song)
    }

    /// Vuelve a crear el archivo de audio de una canción a partir de un archivo local.
    func restoreAudio(for song: Song, fromFile file: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: song.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var converted = false
        if let ffmpeg = Paths.binary("ffmpeg"),
           let result = try? await Tools.run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", file.path, "-vn", "-b:a", "192k", song.fileURL.path]) {
            converted = result.status == 0 && fm.fileExists(atPath: song.fileURL.path)
        }
        if !converted {
            try? fm.removeItem(at: song.fileURL)
            try fm.copyItem(at: file, to: song.fileURL)
        }
        guard Tools.audioDuration(song.fileURL) != nil else {
            try? fm.removeItem(at: song.fileURL)
            throw ToolError(message: "Ese archivo no es un audio válido")
        }
        await finishRestore(song)
    }

    @MainActor private func finishRestore(_ song: Song) async {
        // La onda guardada era de otro archivo.
        try? FileManager.default.removeItem(at: Paths.peaks.appendingPathComponent("\(song.ytid).bin"))
        await Tools.writeID3(song)
        model?.library.checkFiles()
        // El volumen medido también era del archivo anterior.
        if let model {
            try? model.db.saveLoudness(id: song.id, loudness: nil)
            model.library.patch(song.id) { $0.loudness = nil }
            if let updated = model.library.song(song.id) {
                model.mixer.songUpdated(updated)
                model.analyzer.analyze(updated)
            }
        }
    }

    // MARK: - Cambiar canciones de Apple Music por YouTube Music

    /// Sustituye el audio de una canción de Apple Music por el de un vídeo de YouTube Music. La canción
    /// conserva su información (nombre, artistas, etiquetas, reproducciones, playlists, portada) y pasa a
    /// identificarse por ese vídeo. El MP3 anterior va a la Papelera.
    @MainActor func replaceWithYouTube(_ song: Song, videoID: String) async throws {
        guard let model else { throw ToolError(message: "La app no está lista") }
        if let other = try model.db.songID(ytid: videoID), other != song.id {
            let name = model.library.song(other)?.name ?? "otra canción"
            throw ToolError(message: "Ese vídeo ya está en la biblioteca como «\(name)»")
        }
        let fm = FileManager.default
        let oldFile = song.fileURL
        let dest = try await Self.download(videoID: videoID, folder: song.folder)
        guard let duration = Tools.audioDuration(dest) else {
            try? fm.removeItem(at: dest)
            throw ToolError(message: "No se pudo leer la duración del mp3")
        }
        // Las marcas no pueden quedar fuera de lo que dura el audio nuevo.
        let limit = Double(duration)
        let start = song.start.flatMap { $0 < limit ? $0 : nil }
        let end = song.end.flatMap { $0 <= limit && $0 > (start ?? 0) ? $0 : nil }
        do {
            try model.db.replaceSource(id: song.id, ytid: videoID, duration: duration, start: start, end: end)
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        // Se conserva la portada que tenía; si no tenía, se usa la de YouTube Music.
        if let oldCover = CoverStore.shared.url(ytid: song.ytid), let data = try? Data(contentsOf: oldCover) {
            CoverStore.shared.save(data: data, ytid: videoID, ext: oldCover.pathExtension)
            CoverStore.shared.remove(ytid: song.ytid)
        } else if let cover = await CoverResolver.youtubeMusic(videoID: videoID) {
            CoverStore.shared.save(data: cover.data, ytid: videoID, ext: cover.ext)
        }
        try? fm.removeItem(at: Paths.peaks.appendingPathComponent("\(song.ytid).bin"))
        if fm.fileExists(atPath: oldFile.path) { try? fm.trashItem(at: oldFile, resultingItemURL: nil) }
        model.library.patch(song.id) {
            $0.ytid = videoID
            $0.duration = duration
            $0.durationOriginal = Song.format(seconds: limit)
            $0.start = start
            $0.end = end
            $0.loudness = nil
            $0.partyStart = nil
            $0.partyEnd = nil
        }
        if let updated = model.library.song(song.id) {
            await Tools.writeID3(updated)
            model.analyzer.analyze(updated)
        }
        model.library.checkFiles()
    }

    // MARK: - Notificaciones

    private func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
