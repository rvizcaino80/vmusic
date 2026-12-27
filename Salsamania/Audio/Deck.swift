import AVFoundation
import AppKit

/// Algo que se mueve con la reproducción de un deck sin pasar por SwiftUI.
protocol DeckFollower: AnyObject {
    func deckMoved(to position: Double)
}

/// Un deck de reproducción. Los tiempos son siempre segundos del archivo original.
@Observable
final class Deck {
    enum Status: Int {
        case empty = 10, loading = 20, ready = 30, playing = 40, paused = 50, fading = 60

        var isSounding: Bool { self == .playing || self == .fading }
        var isLoadedIdle: Bool { self == .ready || self == .paused }
    }

    let name: String
    private(set) var status: Status = .empty { didSet { positionChanged() } }
    private(set) var song: Song? { didSet { positionChanged() } }
    /// Posición en segundos del archivo. Cambia 30 veces por segundo y por eso no se observa: una vista que la
    /// leyera obligaría a recalcular la ventana entera en cada avance. Para pintarla hay tres caminos:
    /// `DeckFollower` (capas que se mueven sin pasar por SwiftUI), `remaining` y `shownRemaining` (una vez por
    /// segundo) y `fadeProgress` / `secondsUntilFade` (en cada avance, pero solo durante la mezcla y justo antes).
    @ObservationIgnored private(set) var position: Double = 0 { didSet { positionChanged() } }
    /// Segundos enteros que faltan hasta la marca de fin, tal como se muestran.
    private(set) var shownRemaining = 0
    /// Lo mismo en segundos reales (cuenta la velocidad) y sin el crossfade: lo que falta para la siguiente.
    private(set) var shownUntilNext = 0
    /// Faltan `fadeNotice` segundos o menos para que empiece la mezcla.
    private(set) var isNearFade = false
    /// Cambia en cada avance, solo mientras algo animado por SwiftUI depende de él.
    private var fadeTick = 0
    @ObservationIgnored private let followers = NSHashTable<AnyObject>.weakObjects()
    /// Segundos antes de la mezcla en que empieza el anticipo del borde del otro deck.
    static let fadeNotice: Double = 4
    private(set) var duration: Double = 0 { didSet { positionChanged() } }
    private(set) var peaks: [Float] = []
    private(set) var speedAdded = 0
    private(set) var cover: NSImage?
    private(set) var loadError: String?

    // Eventos hacia el controlador de mezcla.
    @ObservationIgnored var onLoaded: (() -> Void)?
    /// Dice si la canción que va a entrar por el otro deck está marcada para arrancar sin crossfade.
    @ObservationIgnored var nextStartsWithoutCrossfade: (() -> Bool)?
    @ObservationIgnored var onFading: (() -> Void)?
    @ObservationIgnored var onFinished: ((Song) -> Void)?
    @ObservationIgnored var onStopped: (() -> Void)?
    @ObservationIgnored var onFirstPlay: ((Song) -> Void)?
    @ObservationIgnored var onSpeedChanged: ((Song, Int) -> Void)?
    /// La canción no se pudo cargar (archivo borrado o dañado).
    @ObservationIgnored var onLoadFailed: ((Song) -> Void)?
    /// El motor de audio no arrancó (p. ej. se desconectó la salida).
    @ObservationIgnored var onAudioError: (() -> Void)?

    @ObservationIgnored private let engine: AVAudioEngine
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private let timePitch = AVAudioUnitTimePitch()
    /// Mezclador de entrada del deck: convierte el formato de cada archivo (44,1 o 48 kHz, mono o estéreo)
    /// al formato fijo del resto de la cadena. Así, al cargar una canción de otro formato solo se
    /// reconecta el reproductor a este mezclador, y no el tramo que llega a la salida.
    @ObservationIgnored private let inputMixer = AVAudioMixerNode()
    /// Sube o baja la canción cargada para nivelarla con las demás («volumen parejo»). Se usa solo su
    /// ganancia general, que admite subir además de bajar; su banda de ecualización queda desactivada.
    @ObservationIgnored private let levelStage = AVAudioUnitEQ(numberOfBands: 1)
    /// Decibelios que el volumen parejo aplica a la canción cargada (0 = sin cambio).
    private(set) var levelGain = 0.0
    /// Formato fijo desde el mezclador de entrada hasta la salida.
    @ObservationIgnored private let chainFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    @ObservationIgnored private var file: AVAudioFile?
    @ObservationIgnored private var connectedFormat: AVAudioFormat?
    @ObservationIgnored private var segmentStart: AVAudioFramePosition = 0
    @ObservationIgnored private var heldFrame: AVAudioFramePosition = 0
    @ObservationIgnored private var loadToken = 0
    @ObservationIgnored private var countedPlay = false
    @ObservationIgnored private var ignoreMarks = false
    /// Fragmento de Hora Loca con que se cargó la canción (nil si suena como siempre). Manda sobre las marcas.
    private(set) var clip: SongClip? { didSet { positionChanged() } }
    @ObservationIgnored private var fadeStartSec: Double?
    @ObservationIgnored private var fadeEndAt: Double = 0
    @ObservationIgnored private var fadeLength: Double = 1
    @ObservationIgnored private var baseVolume: Float = 1
    @ObservationIgnored var duckMultiplier: Float = 1 { didSet { applyVolume() } }
    /// Atenuación de la música mientras suena un efecto de ambiente (1 = sin atenuar).
    @ObservationIgnored var effectsMultiplier: Float = 1 { didSet { if effectsMultiplier != oldValue { applyVolume() } } }
    /// Ajuste de velocidad activo por el tempo igualado (1 = ninguno). Lo lee el indicador del deck.
    private(set) var syncFactor = 1.0
    @ObservationIgnored private var syncGlideFrom = 1.0
    @ObservationIgnored private var syncGlideDuration = 8.0
    @ObservationIgnored private var syncGlideStart: Date?
    /// Medición de la velocidad real de reproducción para el registro de diagnóstico (`AudioLog`).
    @ObservationIgnored private var speedCheck: (start: Date, frame: AVAudioFramePosition, rate: Double)?
    @ObservationIgnored private var speedChecked = false

    /// `output` es el nodo al que entrega el deck: la entrada común de la salida principal.
    init(name: String, engine: AVAudioEngine, output: AVAudioNode, settings: AppSettings) {
        self.name = name
        self.engine = engine
        self.settings = settings
        engine.attach(player)
        engine.attach(inputMixer)
        engine.attach(timePitch)
        engine.attach(levelStage)
        // Esta parte de la cadena se conecta una sola vez, antes de que el motor arranque, y no se vuelve a tocar.
        engine.connect(inputMixer, to: timePitch, format: chainFormat)
        engine.connect(timePitch, to: levelStage, format: chainFormat)
        engine.connect(levelStage, to: output, format: chainFormat)
    }

    // MARK: - Marcas

    var startMark: Double {
        if let clip { return min(clip.start, max(0, duration - 0.01)) }
        return ignoreMarks ? 0 : min(song?.start ?? 0, max(0, duration - 0.01))
    }

    var hasManualEnd: Bool {
        if let clip { return clip.end < duration - 0.25 }
        guard !ignoreMarks, let end = song?.end else { return false }
        return end > 0 && end < duration - 0.25
    }

    var endMark: Double { hasManualEnd ? (clip?.end ?? song?.end ?? duration) : duration }

    /// Velocidad propia de la canción (ajuste guardado más la velocidad base), sin la sincronía de mezcla.
    var naturalRate: Double { min(1.8, max(0.5, 1 + Double(speedAdded + settings.baseSpeed) / 100)) }

    /// Velocidad a la que suena ahora mismo.
    var rate: Double { min(1.8, max(0.5, naturalRate * syncFactor)) }

    /// Durante la mezcla, acerca el tempo al de la canción que sale (1 = sin cambio).
    func setTempoSync(_ factor: Double) {
        syncFactor = factor
        syncGlideStart = nil
        applyRate()
    }

    /// Vuelve poco a poco a la velocidad propia de la canción.
    func releaseTempoSync(over seconds: Double) {
        guard syncFactor != 1 else { return }
        syncGlideFrom = syncFactor
        syncGlideDuration = max(0.5, seconds)
        syncGlideStart = Date()
    }

    /// Segundos reales que faltan para la marca de fin, a la velocidad actual.
    var remaining: Double {
        _ = shownUntilNext
        return realRemaining
    }

    private var realRemaining: Double {
        guard song != nil, status != .empty, status != .loading else { return 0 }
        return max(0, (endMark - position) / rate)
    }

    // MARK: - Avance

    /// Avisa a `follower` en cada cambio de posición. No lo retiene.
    func addFollower(_ follower: DeckFollower) { followers.add(follower) }
    func removeFollower(_ follower: DeckFollower) { followers.remove(follower) }

    private func positionChanged() {
        // Solo se publica lo que cambia a la vista: escribir el mismo valor también avisaría a las vistas.
        let left = Song.wholeSeconds(endMark - position)
        if left != shownRemaining { shownRemaining = left }
        let next = Song.wholeSeconds(realRemaining - crossfadeLength)
        if next != shownUntilNext { shownUntilNext = next }
        let near = (untilFade ?? .infinity) <= Self.fadeNotice
        if near != isNearFade { isNearFade = near }
        if near || status == .fading { fadeTick &+= 1 }
        for follower in followers.allObjects { (follower as? DeckFollower)?.deckMoved(to: position) }
    }

    var canEject: Bool { song != nil && !status.isSounding && status != .loading }
    var canSeek: Bool { status == .playing || status == .paused }

    // MARK: - Carga

    func load(_ song: Song, ignoreMarks: Bool = false, clip: SongClip? = nil) {
        unload(notify: false)
        loadToken += 1
        let token = loadToken
        self.song = song
        self.ignoreMarks = ignoreMarks
        self.clip = clip
        speedAdded = song.speed
        status = .loading
        loadError = nil
        cover = CoverStore.shared.thumbnail(ytid: song.ytid)
        let url = song.fileURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let opened = try? AVAudioFile(forReading: url)
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                guard let opened else {
                    // Igual que la app original: un error de carga no salta de canción.
                    NSLog("No se pudo cargar \(url.path)")
                    self.loadError = "No se pudo cargar el audio"
                    self.song = nil
                    self.cover = nil
                    self.status = .empty
                    self.onLoadFailed?(song)
                    return
                }
                self.finishLoad(file: opened, song: song, token: token)
            }
        }
    }

    private func finishLoad(file: AVAudioFile, song: Song, token: Int) {
        self.file = file
        let format = file.processingFormat
        if connectedFormat != format {
            // Solo cambia la entrada del deck. Antes se desconectaba también el tramo hasta la salida con el
            // motor en marcha, y eso metía un ruido en lo que estuviera sonando por el otro deck.
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: inputMixer, format: format)
            connectedFormat = format
            AudioLog.write("Deck \(name): reconectado al formato \(AudioLog.describe(format))")
        }
        duration = Double(file.length) / format.sampleRate
        heldFrame = frame(for: startMark)
        position = startMark
        countedPlay = false
        fadeStartSec = nil
        baseVolume = 1
        applyVolume()
        applyLevel()
        applyRate()
        speedCheck = nil
        speedChecked = false
        status = .ready
        AudioLog.write("Deck \(name): cargada \(diagnostics())")
        onLoaded?()

        let manualEnd = hasManualEnd
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let peaks = AudioAnalysis.peaks(for: song)
            let fade = manualEnd ? nil : AudioAnalysis.fadeStart(url: song.fileURL)
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                self.peaks = peaks
                self.fadeStartSec = fade
            }
        }
    }

    private func unload(notify: Bool) {
        loadToken += 1
        player.stop()
        // Se vacía lo que el cambio de velocidad tuviera retenido, para que no asome después un resto de esta canción.
        timePitch.reset()
        file = nil
        song = nil
        clip = nil
        peaks = []
        cover = nil
        position = 0
        duration = 0
        speedAdded = 0
        syncFactor = 1
        syncGlideStart = nil
        status = .empty
        if notify { onStopped?() }
    }

    /// Descarga el deck (clic en el CD). El controlador lo rellenará con la siguiente de la cola.
    func eject() {
        guard canEject else { return }
        unload(notify: true)
    }

    /// Vacía el deck en cualquier estado (sonando, cargando…) sin avisar ni contar la canción como reproducida.
    func clear() {
        guard status != .empty else { return }
        unload(notify: false)
    }

    /// Quita la canción sin avisar, para intercambios manuales.
    /// Con `evenLoading` también vale una canción que aún se está cargando.
    func takeSong(evenLoading: Bool = false) -> (song: Song, ignoreMarks: Bool, clip: SongClip?)? {
        guard let song, status.isLoadedIdle || (evenLoading && status == .loading) else { return nil }
        let result = (song, ignoreMarks, clip)
        unload(notify: false)
        return result
    }

    // MARK: - Transporte

    private func frame(for seconds: Double) -> AVAudioFramePosition {
        guard let file else { return 0 }
        return min(max(0, AVAudioFramePosition(seconds * file.processingFormat.sampleRate)), file.length)
    }

    private func currentFrame() -> AVAudioFramePosition {
        guard player.isPlaying, let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return heldFrame }
        return segmentStart + max(0, playerTime.sampleTime)
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file else { return }
        player.stop()
        segmentStart = frame
        heldFrame = frame
        speedCheck = nil
        let count = file.length - frame
        guard count > 0 else { return }
        player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(count), at: nil)
    }

    /// Arranca el reproductor anclado a su propio reloj. Con la velocidad cambiada, el reproductor va por
    /// detrás del efecto de tempo y su reloj corre a otro ritmo que el del motor: `play()` a secas lo ancla
    /// al del motor, y tras un salto la posición quedaba desfasada (más cuanto más tiempo llevara abierto)
    /// o, a velocidad lenta, el audio tardaba en volver.
    private func startPlayer() {
        if let now = player.lastRenderTime, now.isSampleTimeValid {
            player.play(at: AVAudioTime(sampleTime: now.sampleTime, atRate: now.sampleRate))
        } else {
            player.play()
        }
    }

    /// Arranca el motor si hace falta. Sin motor no se puede llamar a `player.play()`.
    private func ensureEngine() -> Bool {
        if engine.isRunning { return true }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            NSLog("No se pudo iniciar el motor de audio: \(error.localizedDescription)")
        }
        if !engine.isRunning { onAudioError?() }
        return engine.isRunning
    }

    func play() {
        guard status.isLoadedIdle, let song, ensureEngine() else { return }
        schedule(from: heldFrame)
        startPlayer()
        status = .playing
        AudioLog.write("Deck \(name): reproduce \(diagnostics())")
        if !countedPlay {
            countedPlay = true
            onFirstPlay?(song)
        }
    }

    /// Pausa. Si estaba en pleno crossfade, al reanudar vuelve a entrar en él.
    func pause() {
        guard status.isSounding else { return }
        heldFrame = currentFrame()
        player.stop()
        baseVolume = 1
        applyVolume()
        status = .paused
    }

    func seek(to seconds: Double) {
        guard canSeek, file != nil else { return }
        let target = frame(for: min(max(0, seconds), max(0, duration - 0.05)))
        if status == .playing, ensureEngine() {
            schedule(from: target)
            startPlayer()
        } else {
            heldFrame = target
        }
        position = Double(target) / (file?.processingFormat.sampleRate ?? 44100)
    }

    /// Salto relativo desde el teclado; no entra en los últimos 10 s antes del final.
    func seekBy(_ delta: Double) {
        guard canSeek else { return }
        let limit = max(startMark, endMark - 10)
        if delta > 0 && position >= limit { return }
        seek(to: min(max(startMark, position + delta), limit))
    }

    func restart() {
        guard canSeek else { return }
        seek(to: startMark)
    }

    /// Corte seco: termina la canción y arranca el otro deck.
    func next() {
        guard status.isSounding, let song else { return }
        onFinished?(song)
        unload(notify: false)
        onStopped?()
        onFading?()
    }

    /// Empieza ya el mismo crossfade que haría al llegar al final, con la duración configurada.
    func fadeNow() {
        guard status == .playing else { return }
        fadeLength = max(0.1, configuredFade)
        fadeEndAt = min(endMark, position + fadeLength * rate)
        status = .fading
        onFading?()
    }

    /// Cambia el fragmento de la canción cargada, si todavía no ha empezado a sonar.
    func updateClip(_ updated: SongClip) {
        guard clip != nil, status == .ready || status == .loading else { return }
        clip = updated
        if status == .ready {
            heldFrame = frame(for: startMark)
            position = startMark
        }
    }

    func refreshCover() {
        cover = song.flatMap { CoverStore.shared.thumbnail(ytid: $0.ytid) }
    }

    /// Tras un cambio de dispositivo o reinicio del motor, retoma donde iba.
    func recoverAfterEngineRestart() {
        guard status.isSounding else { return }
        guard engine.isRunning else {
            // Sin salida de audio: se queda en pausa en el punto donde iba.
            heldFrame = frame(for: position)
            baseVolume = 1
            applyVolume()
            status = .paused
            onAudioError?()
            return
        }
        schedule(from: frame(for: position))
        startPlayer()
        speedChecked = false
        AudioLog.write("Deck \(name): retoma tras reinicio del motor \(diagnostics())")
    }

    // MARK: - Velocidad y volumen

    /// El tempo igualado está actuando: la velocidad la lleva la mezcla y el control manual queda bloqueado.
    var isTempoSynced: Bool { abs(syncFactor - 1) >= 0.001 }

    func changeSpeed(by delta: Int) {
        // Bloqueado también para el teclado (⌘Z) mientras dura el tempo igualado.
        guard !isTempoSynced else { return }
        guard let song, status != .empty, status != .loading else { return }
        let value = min(50, max(-50, speedAdded + delta))
        guard value != speedAdded else { return }
        speedAdded = value
        applyRate()
        onSpeedChanged?(song, value)
    }

    func resetSpeed() { changeSpeed(by: -speedAdded) }

    func applyRate() {
        let r = rate
        if Float(r) != timePitch.rate { speedCheck = nil }
        timePitch.rate = Float(r)
        timePitch.bypass = abs(r - 1) < 0.001
    }

    private func applyVolume() {
        player.volume = baseVolume * duckMultiplier * effectsMultiplier
    }

    /// Ajusta la ganancia del volumen parejo a la canción cargada. Una canción sin medir suena tal cual.
    func applyLevel() {
        levelGain = settings.evenVolume ? Loudness.gainDB(for: song?.loudness) : 0
        levelStage.globalGain = Float(levelGain)
    }

    func updateSong(_ updated: Song) {
        guard let song, song.id == updated.id else { return }
        var merged = updated
        // Las marcas de un deck que está sonando no cambian a mitad de canción.
        if status.isSounding {
            merged.start = song.start
            merged.end = song.end
        }
        self.song = merged
        cover = CoverStore.shared.thumbnail(ytid: merged.ytid)
        // Si el volumen se mide mientras la canción suena, no se cambia a mitad: se aplicará la próxima vez.
        if !status.isSounding { applyLevel() }
        if !status.isSounding && status != .loading && (!ignoreMarks || clip != nil) && status == .ready {
            heldFrame = frame(for: startMark)
            position = startMark
        }
    }

    /// La canción cargada llega a su final sin mezclarse: porque está marcada para terminar sin crossfade
    /// o porque la que entra está marcada para arrancar sin él.
    /// Un fragmento de Hora Loca termina a mitad de canción: su propia marca no cuenta.
    var endsWithoutCrossfade: Bool { (clip == nil && song?.noCrossfade == true) || nextStartsWithoutCrossfade?() == true }

    /// Duración de la mezcla: la del fragmento de Hora Loca o, si no tiene, la de Ajustes.
    private var configuredFade: Double { clip?.fade ?? settings.crossfaderTime }

    /// Duración del crossfade con que termina la canción cargada: la de Ajustes, o 0 si termina sin crossfade.
    var crossfadeLength: Double { endsWithoutCrossfade ? 0 : configuredFade }

    /// Avance del crossfade de salida (0…1) mientras este deck se está apagando; nil si no está mezclando.
    var fadeProgress: Double? {
        guard status == .fading, fadeLength > 0 else { return nil }
        _ = fadeTick
        return min(1, max(0, 1 - (fadeEndAt - position) / rate / fadeLength))
    }

    /// Segundos reales que faltan para que este deck empiece a mezclar hacia el otro (mientras suena).
    /// Usa las mismas reglas que `tick()`: el crossfade antes del final o el punto de mezcla adelantado.
    /// Una vista que lo lea se refresca al entrar en los últimos `fadeNotice` segundos y, desde ahí, en cada avance.
    var secondsUntilFade: Double? {
        if isNearFade { _ = fadeTick }
        return untilFade
    }

    private var untilFade: Double? {
        guard status == .playing, song != nil else { return nil }
        let r = rate
        let end = endMark
        let crossfade = crossfadeLength
        var seconds = (end - position) / r - crossfade
        if !endsWithoutCrossfade, let fade = fadeStartSec {
            seconds = min(seconds, (min(fade, end - max(0.1, crossfade) * r) - position) / r)
        }
        return max(0, seconds)
    }

    // MARK: - Reloj

    /// Llamado ~30 veces por segundo. Aplica el crossfade y detecta el final.
    func tick() {
        guard status.isSounding, let file, let song else { return }
        position = Double(currentFrame()) / file.processingFormat.sampleRate
        if let start = syncGlideStart {
            // Regreso gradual a la velocidad propia tras la mezcla.
            let progress = min(1, Date().timeIntervalSince(start) / syncGlideDuration)
            syncFactor = syncGlideFrom + (1 - syncGlideFrom) * progress
            if progress >= 1 {
                syncFactor = 1
                syncGlideStart = nil
            }
            applyRate()
        }
        checkRealSpeed(file: file)
        let crossfade = crossfadeLength
        let r = rate

        if status == .playing {
            let end = endMark
            var trigger = (end - position) / r <= crossfade
            // Sin crossfade tampoco cuenta el punto de mezcla adelantado: la canción llega a su final.
            if !trigger, !endsWithoutCrossfade, let fade = fadeStartSec, position >= min(fade, end - max(0.1, crossfade) * r) {
                trigger = true
            }
            if trigger {
                fadeLength = max(0.1, crossfade)
                fadeEndAt = min(end, position + fadeLength * r)
                status = .fading
                onFading?()
            } else {
                if baseVolume != 1 {
                    baseVolume = 1
                    applyVolume()
                }
                return
            }
        }

        // Fade lineal del deck saliente; el entrante arranca a volumen completo.
        let left = (fadeEndAt - position) / r
        baseVolume = Float(min(1, max(0, left / fadeLength)))
        applyVolume()
        if position >= fadeEndAt || position >= duration - 0.05 {
            onFinished?(song)
            unload(notify: true)
        }
    }

    // MARK: - Diagnóstico

    /// Estado de formatos y velocidad para el registro.
    private func diagnostics() -> String {
        let song = song.map { "#\($0.id) \"\($0.name)\" (\($0.fileURL.lastPathComponent))" } ?? "—"
        let mixerIn = engine.outputConnectionPoints(for: player, outputBus: 0).first.map { inputMixer.inputFormat(forBus: $0.bus) }
        return "\(song) · archivo \(AudioLog.describe(file?.fileFormat)) · lectura \(AudioLog.describe(file?.processingFormat))"
            + " · reproductor \(AudioLog.describe(player.outputFormat(forBus: 0))) · entrada mezclador \(AudioLog.describe(mixerIn))"
            + " · salida dispositivo \(AudioLog.describe(engine.outputNode.outputFormat(forBus: 0)))"
            + " · volumen parejo \((self.song?.loudness).map { String(format: "%.1f LUFS", $0) } ?? "sin medir") \(String(format: "%+.1f dB", levelGain))"
            + " · velocidad \(String(format: "%.3f", rate)) (pitch \(String(format: "%.3f", timePitch.rate))\(timePitch.bypass ? ", sin efecto" : ""))"
    }

    /// Tras unos segundos sonando a velocidad estable, compara cuánto avanzó el archivo con lo esperado.
    /// Si una canción suena más aguda/rápida por un problema de formato, aquí sale un cociente distinto de 1.
    private func checkRealSpeed(file: AVAudioFile) {
        guard status == .playing, !speedChecked, syncGlideStart == nil, player.isPlaying else { return }
        let frame = currentFrame()
        guard let check = speedCheck, check.rate == rate else {
            speedCheck = (Date(), frame, rate)
            return
        }
        let elapsed = Date().timeIntervalSince(check.start)
        guard elapsed >= 8 else { return }
        speedChecked = true
        let advanced = Double(frame - check.frame) / file.processingFormat.sampleRate
        let ratio = advanced / elapsed / check.rate
        let verdict = abs(ratio - 1) > 0.03 ? "ANÓMALA" : "normal"
        AudioLog.write("Deck \(name): velocidad real \(verdict) · avanzó \(String(format: "%.2f", advanced)) s de audio en \(String(format: "%.2f", elapsed)) s"
            + " · cociente \(String(format: "%.3f", ratio)) (1 = correcto) · \(diagnostics())")
    }
}
