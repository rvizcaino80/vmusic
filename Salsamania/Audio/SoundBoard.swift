import AVFoundation

/// Efectos de ambiente: sonidos cortos que suenan encima de la música, por la salida principal.
/// Varios efectos pueden sonar a la vez, cada uno en su propia voz.
/// El usuario crea los suyos con un nombre, un emoji o una letra y un archivo de audio (MP3 o WAV).
/// La app trae dos de fábrica, que se instalan una sola vez y se pueden editar o quitar como cualquier otro.
@Observable
final class SoundBoard {
    struct Pad: Identifiable, Equatable {
        let id: String
        var emoji: String
        var name: String
        /// Portada de la tarjeta: un emoji o una letra (se guarda en `emoji` por compatibilidad).
        /// Nombre del archivo dentro de la carpeta de efectos.
        var file: String
        /// Volumen propio del efecto (0…1), que se multiplica por el volumen general.
        var volume: Double = 1
        /// Recorte del sonido, en segundos del archivo: desde dónde empieza y hasta dónde llega (nil = sin recortar).
        var start: Double?
        var end: Double?
        /// Vídeo de YouTube del que salió el sonido (nil si vino de un archivo). Permite compartirlo en una tarjeta.
        var video: String?
    }

    /// Duración máxima de un efecto al sonar, en segundos.
    static let maxSeconds = 30.0

    /// Tecla que lanza el efecto de cada posición: 1…9 y 0 para la décima.
    static func keyLabel(at index: Int) -> String? {
        index < 9 ? String(index + 1) : index == 9 ? "0" : nil
    }

    /// Efectos en el orden del panel. Los diez primeros se lanzan con las teclas numéricas.
    private(set) var pads: [Pad] = []
    /// Reproducción en curso de un efecto: cuándo empezó y cuánto dura, para dibujar su avance.
    struct Playback: Equatable {
        let startedAt: Date
        let duration: Double
    }

    /// Efectos que están sonando ahora, por id.
    private(set) var playing: [String: Playback] = [:]
    /// Volumen general de los efectos (0…1).
    var masterVolume: Double = 0.9 {
        didSet {
            UserDefaults.standard.set(masterVolume, forKey: Self.volumeKey)
            applyVolume()
        }
    }

    /// Baja la música mientras suena algún efecto.
    var duckMusic = false { didSet { UserDefaults.standard.set(duckMusic, forKey: Self.duckKey) } }
    /// Cuánto baja la música (0.1…0.9 de su volumen).
    var duckAmount: Double = 0.4 { didSet { UserDefaults.standard.set(duckAmount, forKey: Self.duckAmountKey) } }
    /// Volumen al que debe quedar la música ahora mismo (1 = sin atenuar).
    var musicLevel: Float { duckMusic && !playing.isEmpty ? Float(1 - min(0.9, max(0, duckAmount))) : 1 }

    @ObservationIgnored private let engine: AVAudioEngine
    /// Voces fijas, conectadas desde el arranque para no tocar el grafo de audio mientras suena la música.
    @ObservationIgnored private let voices: [AVAudioPlayerNode] = (0..<SoundBoard.voiceCount).map { _ in AVAudioPlayerNode() }
    /// Efecto que ocupa cada voz (nil si está libre).
    @ObservationIgnored private var owners: [String?] = Array(repeating: nil, count: SoundBoard.voiceCount)
    /// Cambia cada vez que una voz arranca o se corta, para descartar avisos de fin que ya no corresponden.
    @ObservationIgnored private var tokens: [Int] = Array(repeating: 0, count: SoundBoard.voiceCount)
    @ObservationIgnored private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    @ObservationIgnored private var cache: [String: AVAudioPCMBuffer] = [:]
    @ObservationIgnored var ensureRunning: (() -> Bool)?

    /// Máximo de efectos sonando a la vez.
    static let voiceCount = 8
    private static let storageKey = "effects.pads"
    private static let volumeKey = "effects.volume"
    private static let duckKey = "effects.duck"
    private static let factoryKey = "effects.factoryInstalled"
    private static let duckAmountKey = "effects.duckAmount"
    private static var folder: URL {
        let url = Paths.appSupport.appendingPathComponent("effects")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `output` es el nodo al que entregan los efectos: la entrada común de la salida principal.
    init(engine: AVAudioEngine, output: AVAudioNode) {
        self.engine = engine
        for voice in voices {
            engine.attach(voice)
            engine.connect(voice, to: output, format: format)
        }
        if let saved = UserDefaults.standard.object(forKey: Self.volumeKey) as? Double { masterVolume = min(1, max(0, saved)) }
        duckMusic = UserDefaults.standard.bool(forKey: Self.duckKey)
        if let saved = UserDefaults.standard.object(forKey: Self.duckAmountKey) as? Double { duckAmount = min(0.9, max(0.1, saved)) }
        let saved = UserDefaults.standard.array(forKey: Self.storageKey) as? [[String: String]] ?? []
        pads = saved.compactMap { item in
            guard let id = item["id"], let name = item["name"], let emoji = item["emoji"], let file = item["file"] else { return nil }
            let volume = item["volume"].flatMap(Double.init).map { min(1, max(0, $0)) } ?? 1
            return Pad(id: id, emoji: emoji, name: name, file: file, volume: volume,
                       start: item["start"].flatMap(Double.init), end: item["end"].flatMap(Double.init), video: item["video"])
        }
        applyVolume()
        installFactoryPads()
    }

    /// Efectos que vienen con la app: portada, nombre y archivo dentro del paquete.
    private static let factory: [(emoji: String, name: String, resource: String)] = [
        ("🍻", "Cerveza", "efecto-cerveza"),
        ("🕺🏼", "Toma salsa", "efecto-toma-salsa"),
    ]

    /// Instala los efectos de fábrica la primera vez. Si ya había efectos propios no se añade nada,
    /// y si después se quitan no vuelven a aparecer.
    private func installFactoryPads() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.factoryKey) else { return }
        defaults.set(true, forKey: Self.factoryKey)
        guard pads.isEmpty else { return }
        for item in Self.factory {
            guard let url = Bundle.main.url(forResource: item.resource, withExtension: "wav") else { continue }
            try? add(name: item.name, emoji: item.emoji, file: url)
        }
    }

    /// Volumen de cada voz: el general por el del efecto que la ocupa.
    private func applyVolume() {
        for (index, owner) in owners.enumerated() {
            guard let owner else { continue }
            let own = pads.first { $0.id == owner }?.volume ?? 1
            voices[index].volume = Float(masterVolume * own)
        }
    }

    private func persist() {
        let items = pads.map { pad -> [String: String] in
            var item = ["id": pad.id, "name": pad.name, "emoji": pad.emoji, "file": pad.file, "volume": String(pad.volume)]
            if let start = pad.start { item["start"] = String(start) }
            if let end = pad.end { item["end"] = String(end) }
            if let video = pad.video { item["video"] = video }
            return item
        }
        UserDefaults.standard.set(items, forKey: Self.storageKey)
    }

    // MARK: - Gestión

    /// Copia el archivo a la carpeta de efectos y comprueba que se puede leer como audio.
    private func importFile(_ source: URL) throws -> String {
        let name = UUID().uuidString + "." + (source.pathExtension.isEmpty ? "mp3" : source.pathExtension.lowercased())
        let destination = Self.folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: destination)
        guard load(destination) != nil else {
            try? FileManager.default.removeItem(at: destination)
            throw ToolError(message: "Ese archivo no se puede leer como audio")
        }
        return name
    }

    /// Crea un efecto nuevo con su sonido. Devuelve su identificador.
    @discardableResult
    func add(name: String, emoji: String, file source: URL, volume: Double = 1, video: String? = nil,
             start: Double? = nil, end: Double? = nil) throws -> String {
        let stored = try importFile(source)
        let id = UUID().uuidString
        pads.append(Pad(id: id, emoji: emoji, name: name.trimmed, file: stored, volume: min(1, max(0, volume)), start: start, end: end, video: video))
        persist()
        return id
    }

    /// Archivo de sonido de un efecto, dentro de la carpeta de la app.
    func fileURL(for pad: Pad) -> URL { Self.folder.appendingPathComponent(pad.file) }

    /// Guarda el recorte de un efecto (nil = desde el principio / hasta el final del archivo).
    func setMarks(_ id: String, start: Double?, end: Double?) {
        guard let index = pads.firstIndex(where: { $0.id == id }) else { return }
        stop(id)
        pads[index].start = start
        pads[index].end = end
        cache[id] = nil
        persist()
    }

    /// Cambia nombre, emoji y, si se da, el sonido de un efecto existente.
    func update(_ id: String, name: String, emoji: String, file source: URL?, volume: Double? = nil, video: String? = nil) throws {
        guard let index = pads.firstIndex(where: { $0.id == id }) else { return }
        if let source {
            stop(id)
            let stored = try importFile(source)
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(pads[index].file))
            pads[index].file = stored
            // El recorte era del sonido anterior.
            pads[index].start = nil
            pads[index].end = nil
            pads[index].video = video
            cache[id] = nil
        }
        pads[index].name = name.trimmed
        pads[index].emoji = emoji
        if let volume { pads[index].volume = min(1, max(0, volume)) }
        applyVolume()
        persist()
    }

    func remove(_ id: String) {
        guard let index = pads.firstIndex(where: { $0.id == id }) else { return }
        stop(id)
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(pads[index].file))
        pads.remove(at: index)
        cache[id] = nil
        persist()
    }

    func move(_ id: String, by delta: Int) {
        guard let index = pads.firstIndex(where: { $0.id == id }), pads.indices.contains(index + delta) else { return }
        pads.swapAt(index, index + delta)
        persist()
    }

    // MARK: - Reproducción

    /// Lanza el efecto de una posición (teclas numéricas).
    func trigger(index: Int) {
        guard pads.indices.contains(index) else { return }
        trigger(pads[index])
    }

    /// Reproduce el efecto encima de los que ya suenan; si se pulsa uno que está sonando, lo corta.
    func trigger(_ pad: Pad) {
        if playing[pad.id] != nil {
            stop(pad.id)
            return
        }
        guard ensureRunning?() ?? engine.isRunning, let buffer = buffer(for: pad) else { return }
        // Voz libre; si todas están ocupadas, se corta el efecto que lleva más tiempo sonando.
        let index: Int
        if let free = owners.firstIndex(where: { $0 == nil }) {
            index = free
        } else if let oldest = playing.min(by: { $0.value.startedAt < $1.value.startedAt })?.key, let taken = owners.firstIndex(of: oldest) {
            stop(oldest)
            index = taken
        } else {
            return
        }
        tokens[index] += 1
        let current = tokens[index]
        let voice = voices[index]
        voice.stop()
        voice.scheduleBuffer(buffer, at: nil, options: .interrupts) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.tokens[index] == current else { return }
                self.owners[index] = nil
                self.playing[pad.id] = nil
            }
        }
        owners[index] = pad.id
        playing[pad.id] = Playback(startedAt: Date(), duration: Double(buffer.frameLength) / format.sampleRate)
        voice.volume = Float(masterVolume * pad.volume)
        voice.play()
    }

    /// Corta un efecto.
    func stop(_ id: String) {
        guard let index = owners.firstIndex(of: id) else { return }
        tokens[index] += 1
        voices[index].stop()
        owners[index] = nil
        playing[id] = nil
    }

    /// Corta todos los efectos.
    func stop() {
        for index in voices.indices {
            tokens[index] += 1
            voices[index].stop()
            owners[index] = nil
        }
        playing = [:]
    }

    // MARK: - Sonidos

    private func buffer(for pad: Pad) -> AVAudioPCMBuffer? {
        if let hit = cache[pad.id] { return hit }
        let result = load(Self.folder.appendingPathComponent(pad.file), start: pad.start, end: pad.end)
        cache[pad.id] = result
        return result
    }

    /// Lee un archivo propio, solo el tramo entre las marcas, y lo convierte al formato del reproductor (máx. 30 s).
    private func load(_ url: URL, start: Double? = nil, end: Double? = nil) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let source = file.processingFormat
        let first = min(file.length, AVAudioFramePosition(max(0, start ?? 0) * source.sampleRate))
        let last = min(file.length, end.map { AVAudioFramePosition(max(0, $0) * source.sampleRate) } ?? file.length)
        let frames = AVAudioFrameCount(min(Double(max(0, last - first)), source.sampleRate * Self.maxSeconds))
        file.framePosition = first
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames), (try? file.read(into: input, frameCount: frames)) != nil else { return nil }
        Self.normalize(input)
        // Un corte en mitad de la onda suena como un chasquido: se suaviza con un fundido de 5 ms en el borde recortado.
        Self.soften(input, head: first > 0, tail: last < file.length)
        if source == format { return input }
        guard let converter = AVAudioConverter(from: source, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * format.sampleRate / source.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return input
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }

    /// Sube el volumen de un sonido grabado bajo hasta que su pico más alto queda casi al máximo.
    /// Solo sube, nunca baja, y como mucho 24 dB para no convertir en ruido un tramo casi en silencio.
    private static func normalize(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let total = Int(buffer.frameLength), count = Int(buffer.format.channelCount)
        var peak: Float = 0
        for channel in 0..<count {
            let samples = channels[channel]
            for i in 0..<total { peak = max(peak, abs(samples[i])) }
        }
        guard peak > 0.0005 else { return }
        let gain = min(16, 0.97 / peak)
        guard gain > 1.05 else { return }
        for channel in 0..<count {
            let samples = channels[channel]
            for i in 0..<total { samples[i] *= gain }
        }
    }

    private static func soften(_ buffer: AVAudioPCMBuffer, head: Bool, tail: Bool) {
        guard head || tail, let channels = buffer.floatChannelData else { return }
        let total = Int(buffer.frameLength)
        let ramp = min(total / 2, Int(buffer.format.sampleRate * 0.005))
        guard ramp > 1 else { return }
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = channels[channel]
            for i in 0..<ramp {
                let gain = Float(i) / Float(ramp)
                if head { samples[i] *= gain }
                if tail { samples[total - 1 - i] *= gain }
            }
        }
    }
}
