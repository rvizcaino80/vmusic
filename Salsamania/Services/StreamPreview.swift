import AVFoundation

/// Escucha de un vídeo de YouTube sin descargarlo, para comprobar un resultado antes de decidir.
/// Suena por la salida secundaria (la de pre-escucha) si hay una elegida en Ajustes.
@Observable
final class StreamPreview {
    /// Vídeo que está sonando.
    private(set) var playingID: String?
    /// Vídeo cuyo audio se está preparando (tarda unos segundos).
    private(set) var loadingID: String?

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var generation = 0
    /// Direcciones de audio ya obtenidas. Siguen sirviendo unas horas, así que volver a escuchar es inmediato.
    @ObservationIgnored private var resolved: [String: (url: URL, at: Date)] = [:]
    /// Consultas en marcha, para no lanzar dos veces la misma.
    @ObservationIgnored private var pending: [String: Task<URL, Error>] = [:]
    private static let validity: TimeInterval = 3 * 3600
    @ObservationIgnored var outputDeviceUID: () -> String = { "" }
    @ObservationIgnored var onError: ((String) -> Void)?

    /// Dirección del audio de un vídeo: la recordada, la que ya se está pidiendo, o una consulta nueva.
    @MainActor
    private func address(of videoID: String) async throws -> URL {
        if let hit = resolved[videoID], Date().timeIntervalSince(hit.at) < Self.validity { return hit.url }
        if let running = pending[videoID] { return try await running.value }
        let task = Task { try await Self.audioURL(videoID: videoID) }
        pending[videoID] = task
        defer { pending[videoID] = nil }
        let url = try await task.value
        resolved[videoID] = (url, Date())
        return url
    }

    /// Pide por adelantado el audio de un vídeo, sin reproducirlo: cuando se pulse «Escuchar» ya estará listo.
    func prepare(_ videoID: String) {
        Task { @MainActor in _ = try? await self.address(of: videoID) }
    }

    /// Empieza a sonar ese vídeo; si ya suena o se está preparando, lo detiene.
    func toggle(_ videoID: String) {
        if playingID == videoID || loadingID == videoID {
            stop()
            return
        }
        stop()
        loadingID = videoID
        generation += 1
        let current = generation
        Task { @MainActor in
            do {
                let url = try await self.address(of: videoID)
                // Pudo pulsarse otra fila o cerrarse el panel mientras se preparaba.
                guard current == generation else { return }
                let player = AVPlayer(url: url)
                let device = outputDeviceUID()
                if !device.isEmpty { player.audioOutputDeviceUniqueID = device }
                endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in
                    self?.stop()
                }
                self.player = player
                loadingID = nil
                playingID = videoID
                player.play()
            } catch {
                guard current == generation else { return }
                loadingID = nil
                onError?(error.localizedDescription)
            }
        }
    }

    func stop() {
        generation += 1
        player?.pause()
        player = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        playingID = nil
        loadingID = nil
    }

    /// Dirección directa del audio de un vídeo, sin descargarlo.
    private static func audioURL(videoID: String) async throws -> URL {
        let ytdlp = try Tools.require("yt-dlp")
        var args = ["-f", "bestaudio[ext=m4a]/bestaudio", "-g", "--no-warnings", "--no-playlist"]
        if let deno = Paths.binary("deno") { args += ["--js-runtimes", "deno:\(deno.path)"] }
        args.append("https://www.youtube.com/watch?v=\(videoID)")
        let result = try await Tools.run(ytdlp, args, timeout: 60)
        guard let line = result.stdout.split(whereSeparator: \.isNewline).first, let url = URL(string: String(line)), url.scheme?.hasPrefix("http") == true else {
            let detail = result.stderr.trimmed
            throw ToolError(message: detail.isEmpty ? "No se pudo preparar el audio para escucharlo" : String(detail.suffix(200)))
        }
        return url
    }
}
