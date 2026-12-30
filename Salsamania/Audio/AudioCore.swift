import AVFoundation
import AppKit
import CoreAudio

/// Reproductor de pre-escucha (audífonos). También lo usa el editor de onda.
@Observable
final class PreviewPlayer {
    private(set) var songID: Int64?
    private(set) var isPlaying = false
    private(set) var position: Double = 0
    /// Duración del archivo y punto desde el que empezó a sonar (para dibujar el progreso).
    private(set) var duration: Double = 0
    private(set) var startPosition: Double = 0
    /// Identifica quién lanzó el preview (fila de biblioteca, cola, deck, editor).
    private(set) var source = ""

    @ObservationIgnored var onActiveChanged: (() -> Void)?
    /// La pre-escucha llegó sola a su final (fin del archivo o punto de parada). Recibe quién la lanzó.
    @ObservationIgnored var onReachedEnd: ((String) -> Void)?
    @ObservationIgnored private let output: OutputEngine
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private var file: AVAudioFile?
    @ObservationIgnored private var format: AVAudioFormat?
    @ObservationIgnored private var segmentStart: AVAudioFramePosition = 0
    @ObservationIgnored private var stopAt: Double?
    /// Segundos de fundido lineal antes de `stopAt` (0 = sin fundido).
    @ObservationIgnored private var fadeOut: Double = 0

    init(output: OutputEngine) {
        self.output = output
        output.engine.attach(player)
    }

    /// `ratio` (0…1) elige el punto de inicio como fracción de la duración; si no, `from`.
    /// `fadeOut` apaga el sonido de forma lineal en los últimos segundos antes de `stopAt`, igual que
    /// hace un deck al mezclar: sirve para oír cómo quedará el final de la canción.
    func start(song: Song, source: String, ratio: Double? = nil, from: Double? = nil, stopAt: Double? = nil, fadeOut: Double = 0) {
        start(url: song.fileURL, songID: song.id, source: source, ratio: ratio, from: from ?? song.start ?? 0, stopAt: stopAt, fadeOut: fadeOut)
    }

    /// Igual, para cualquier archivo de audio (por ejemplo el sonido de un efecto, que no es una canción).
    func start(url: URL, songID: Int64?, source: String, ratio: Double? = nil, from: Double = 0, stopAt: Double? = nil, fadeOut: Double = 0) {
        stop()
        guard let file = try? AVAudioFile(forReading: url) else {
            NSSound.beep()
            return
        }
        let fmt = file.processingFormat
        if format != fmt {
            output.engine.disconnectNodeOutput(player)
            output.engine.connect(player, to: output.engine.mainMixerNode, format: fmt)
            format = fmt
        }
        let duration = Double(file.length) / fmt.sampleRate
        var startSec = from
        if let ratio, ratio > 0, ratio < 1 { startSec = ratio * duration }
        let frame = min(max(0, AVAudioFramePosition(startSec * fmt.sampleRate)), file.length - 1)
        guard file.length - frame > 0 else { return }
        output.start()
        guard output.engine.isRunning else {
            NSSound.beep()
            return
        }
        self.fadeOut = stopAt == nil ? 0 : max(0, fadeOut)
        player.volume = fadeVolume(at: startSec, stopAt: stopAt)
        player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(file.length - frame), at: nil)
        player.play()
        self.file = file
        self.segmentStart = frame
        self.stopAt = stopAt
        self.songID = songID
        self.source = source
        self.position = startSec
        self.duration = duration
        self.startPosition = Double(frame) / fmt.sampleRate
        isPlaying = true
        onActiveChanged?()
    }

    func stop() {
        guard isPlaying || songID != nil else { return }
        player.stop()
        player.volume = 1
        fadeOut = 0
        file = nil
        songID = nil
        source = ""
        isPlaying = false
        onActiveChanged?()
    }

    private func fadeVolume(at position: Double, stopAt: Double?) -> Float {
        guard let stopAt, fadeOut > 0 else { return 1 }
        return Float(min(1, max(0, (stopAt - position) / fadeOut)))
    }

    func tick() {
        guard isPlaying, let file, let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return }
        let rate = file.processingFormat.sampleRate
        position = Double(segmentStart + max(0, playerTime.sampleTime)) / rate
        if fadeOut > 0 { player.volume = fadeVolume(at: position, stopAt: stopAt) }
        if position >= Double(file.length) / rate - 0.02 || (stopAt.map { position >= $0 } ?? false) {
            let finished = source
            stop()
            onReachedEnd?(finished)
        }
    }
}

/// Punto por el que pasa todo lo que sale por la salida principal (decks y efectos) antes de llegar al
/// mezclador del motor. Termina en un limitador: cuando la suma de dos decks y un efecto, o una canción
/// subida por el volumen parejo, pasa del máximo, la contiene en vez de dejar que sature.
/// Trabaja siempre en el mismo formato, así que los cambios de dispositivo de salida no le afectan.
final class MasterBus {
    /// Donde se conectan los decks y los efectos.
    let input = AVAudioMixerNode()
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))

    init(engine: AVAudioEngine) {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        engine.attach(input)
        engine.attach(limiter)
        engine.connect(input, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
    }

    /// Copia de lo que sale del limitador, antes del volumen y del silencio de la app (para grabar). No cambia lo que se oye.
    func installTap(_ block: @escaping AVAudioNodeTapBlock) { limiter.installTap(onBus: 0, bufferSize: 2048, format: nil, block: block) }
    func removeTap() { limiter.removeTap(onBus: 0) }

    var limiterEnabled: Bool {
        get { !limiter.bypass }
        set { limiter.bypass = !newValue }
    }
}

/// Motores de audio, decks y dispositivos de salida.
@Observable
final class AudioCore {
    let deckA: Deck
    let deckB: Deck
    let preview: PreviewPlayer
    let effects: SoundBoard
    private(set) var devices: [OutputDevice] = []
    let bluetooth = BluetoothOutputs()
    /// Volumen propio de Salsamanía (0…1): música y efectos de la salida principal. No toca el volumen del Mac
    /// ni la pre-escucha. Se puede mover desde la barra de mezcla y desde el control remoto.
    var volume: Double = 1 {
        didSet {
            UserDefaults.standard.set(volume, forKey: AudioCore.volumeKey)
            // Mover el volumen quita el silencio, como en cualquier reproductor.
            if isMuted, volume != oldValue { isMuted = false }
            applyVolume()
        }
    }

    /// Sube o baja el volumen un paso (atajos ↑/↓ y menú), ajustado a múltiplos del paso y sin salir de 0…1.
    func stepVolume(by step: Double) {
        let size = abs(step)
        guard size > 0 else { return }
        volume = min(1, max(0, ((volume + step) / size).rounded() * size))
    }

    /// Silencio: corta la salida principal sin perder el volumen elegido. No se guarda: la app siempre abre con sonido.
    var isMuted = false { didSet { applyVolume() } }

    private static let volumeKey = "audio.volume"
    @ObservationIgnored private var muted = false
    @ObservationIgnored private let main = OutputEngine()
    @ObservationIgnored private let cue = OutputEngine()
    @ObservationIgnored private let bus: MasterBus
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var timer: Timer?
    /// Se llama unas 30 veces por segundo, con la posición de los decks recién actualizada.
    @ObservationIgnored var onTick: (() -> Void)?
    @ObservationIgnored private var deviceChangeToken = 0
    /// Cuánto baja la salida entera por la pre-escucha mientras se graba.
    @ObservationIgnored private var previewDucking: Float = 1
    @ObservationIgnored private var isRecording = false

    init(settings: AppSettings) {
        self.settings = settings
        bus = MasterBus(engine: main.engine)
        bus.limiterEnabled = settings.outputLimiter
        deckA = Deck(name: "A", engine: main.engine, output: bus.input, settings: settings)
        deckB = Deck(name: "B", engine: main.engine, output: bus.input, settings: settings)
        preview = PreviewPlayer(output: cue)
        effects = SoundBoard(engine: main.engine, output: bus.input)
        effects.ensureRunning = { [main] in
            main.start()
            return main.engine.isRunning
        }
        main.onReconfigured = { [weak self] in
            self?.deckA.recoverAfterEngineRestart()
            self?.deckB.recoverAfterEngineRestart()
        }
        preview.onActiveChanged = { [weak self] in self?.updateDucking() }
        if let saved = UserDefaults.standard.object(forKey: AudioCore.volumeKey) as? Double { volume = min(1, max(0, saved)) }
        applyVolume()
        applyDevices()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.deckA.tick()
            self.deckB.tick()
            self.preview.tick()
            self.stepEffectsDucking()
            self.onTick?()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        observeDevices()
    }

    /// Reacciona a dispositivos que se conectan o desconectan y a cambios de la salida predeterminada.
    private func observeDevices() {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
                self?.devicesChanged()
            }
        }
    }

    func startRecording(_ receive: @escaping AVAudioNodeTapBlock) {
        guard !isRecording else { return }
        isRecording = true
        bus.installTap(receive)
        main.start()
        updateDucking()
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        bus.removeTap()
        updateDucking()
    }

    private func devicesChanged() {
        // CoreAudio avisa varias veces seguidas; se aplica una sola vez cuando se calma.
        deviceChangeToken += 1
        let token = deviceChangeToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.deviceChangeToken == token else { return }
            self.applyDevices()
        }
    }

    var decks: [Deck] { [deckA, deckB] }

    /// Retraso entre lo que los decks entregan y lo que se oye (para sincronizar la letra).
    var outputLatency: Double { main.engine.outputNode.presentationLatency }

    func refreshDevices() { devices = AudioDevices.outputs() }

    func applyDevices() {
        refreshDevices()
        // Con música sonando no se cambia de salida mientras el dispositivo actual siga conectado.
        main.setDevice(uid: settings.deckDeviceUID, keepCurrent: decks.contains { $0.status.isSounding })
        cue.setDevice(uid: settings.previewDeviceUID, keepCurrent: preview.isPlaying)
        updateDucking()
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        applyVolume()
    }

    /// La ganancia va con el cuadrado del deslizador: así la mitad del recorrido suena a «la mitad», y no casi igual que el máximo.
    private func applyVolume() {
        let level = min(1, max(0, volume))
        main.engine.mainMixerNode.outputVolume = muted || isMuted ? 0 : Float(level * level) * previewDucking
    }

    func applyBaseSpeed() { decks.forEach { $0.applyRate() } }

    /// Aplica los ajustes de volumen parejo y limitador.
    func applyLevels() {
        decks.forEach { $0.applyLevel() }
        if bus.limiterEnabled != settings.outputLimiter { bus.limiterEnabled = settings.outputLimiter }
    }

    /// Acerca poco a poco el volumen de la música al nivel que piden los efectos:
    /// baja en unos 0,15 s cuando arranca un efecto y vuelve en unos 0,6 s cuando termina.
    private func stepEffectsDucking() {
        let target = effects.musicLevel
        let current = deckA.effectsMultiplier
        guard current != target else { return }
        let step: Float = target < current ? 1.0 / (0.15 * 30) : 1.0 / (0.6 * 30)
        let next = target < current ? max(target, current - step) : min(target, current + step)
        decks.forEach { $0.effectsMultiplier = next }
    }

    /// Si el preview sale por el mismo dispositivo que los decks, estos bajan a 0.2.
    private func updateDucking() {
        let shared = main.deviceID != nil && main.deviceID == cue.deviceID
        let multiplier: Float = (preview.isPlaying && shared) ? 0.2 : 1
        // Grabando, la música baja después del punto del que sale el video: así la pre-escucha no se nota en él.
        decks.forEach { $0.duckMultiplier = isRecording ? 1 : multiplier }
        previewDucking = isRecording ? multiplier : 1
        applyVolume()
    }
}

/// Contador que cambia cada vez que se guarda o se quita una portada. Las miniaturas lo observan
/// para volver a leerse: se piden por ytid y, sin esto, se quedaban con la imagen anterior.
@Observable
final class CoverRevision {
    static let shared = CoverRevision()
    private(set) var value = 0

    func bump() {
        if Thread.isMainThread { value += 1 } else { DispatchQueue.main.async { self.value += 1 } }
    }
}

/// Portadas guardadas en disco por ytid.
final class CoverStore {
    static let shared = CoverStore()
    private let cache = NSCache<NSString, NSImage>()
    private let thumbnails = NSCache<NSString, NSImage>()
    private let extensions = ["jpg", "jpeg", "png", "webp", "gif", "avif"]

    func url(ytid: String) -> URL? {
        for ext in extensions {
            let url = Paths.covers.appendingPathComponent("\(ytid).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    func image(ytid: String) -> NSImage? {
        if let hit = cache.object(forKey: ytid as NSString) { return hit }
        guard let url = url(ytid: ytid), let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: ytid as NSString)
        return image
    }

    func hasCover(ytid: String) -> Bool { url(ytid: ytid) != nil }

    /// Versión reducida (máx. 512 px) para el CD giratorio: rotar la imagen original es costoso.
    func thumbnail(ytid: String) -> NSImage? {
        if let hit = thumbnails.object(forKey: ytid as NSString) { return hit }
        guard let url = url(ytid: ytid), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return image(ytid: ytid) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 512]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return image(ytid: ytid) }
        let result = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails.setObject(result, forKey: ytid as NSString)
        return result
    }

    /// Guarda la imagen como portada de la canción, reemplazando la anterior.
    @discardableResult
    func save(data: Data, ytid: String, ext: String) -> Bool {
        guard NSImage(data: data) != nil else { return false }
        for e in extensions { try? FileManager.default.removeItem(at: Paths.covers.appendingPathComponent("\(ytid).\(e)")) }
        let safeExt = extensions.contains(ext.lowercased()) ? ext.lowercased() : "jpg"
        do {
            try data.write(to: Paths.covers.appendingPathComponent("\(ytid).\(safeExt)"))
            cache.removeObject(forKey: ytid as NSString)
            thumbnails.removeObject(forKey: ytid as NSString)
            CoverRevision.shared.bump()
            return true
        } catch {
            return false
        }
    }

    func remove(ytid: String) {
        for e in extensions { try? FileManager.default.removeItem(at: Paths.covers.appendingPathComponent("\(ytid).\(e)")) }
        cache.removeObject(forKey: ytid as NSString)
        thumbnails.removeObject(forKey: ytid as NSString)
        CoverRevision.shared.bump()
    }
}
