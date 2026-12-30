import AVFoundation
import ScreenCaptureKit
import VideoToolbox

/// Escribe en un MP4 (1920 × 1080, 30 cuadros por segundo) lo que se ve en la ventana y lo que suena en el motor.
///
/// - El reloj es el del audio: cada cuadro se coloca según las muestras que han sonado, así que no hay desfase que se
///   acumule en sesiones largas. Si el motor se detiene (cambio de salida), el hueco se rellena con silencio.
/// - Lo ya comprimido espera unos segundos en memoria antes de escribirse. Por eso al parar se puede recortar el
///   final y bajar el audio poco a poco sin volver a procesar el archivo.
/// - El archivo se escribe por fragmentos: si la app se cierra de golpe, se puede ver hasta unos segundos antes.
final class SessionRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    enum Failure: LocalizedError {
        case noPermission, windowMissing, tooShort, writing(String)

        var errorDescription: String? {
            switch self {
            case .noPermission: return "macOS no permite grabar la ventana"
            case .windowMissing: return "No se encontró la ventana de Salsamanía"
            case .tooShort: return "La grabación es demasiado corta"
            case .writing(let detail): return detail
            }
        }
    }

    struct Summary {
        var seconds = 0.0
        var frames = 0, repeated = 0, captured = 0
        /// Huecos del audio rellenados con silencio, y cuánto suman.
        var gaps = 0, silence = 0.0
        /// Diferencia total entre el reloj del audio y el del Mac, ya corregida.
        var drift = 0.0
    }

    /// Segundos comprimidos que esperan en memoria, y duración de la bajada del audio al final.
    static let hold = 8.0, fade = 3.0
    /// Lo que el sonido va por detrás de la posición que muestra la app: lo retiene el efecto de velocidad de los decks.
    private static let audioLag = 0.085
    /// Lo que tarda esa posición en verse en un cuadro. Medido comparando el sonido de un video con las canciones.
    private static let displayLag = 0.03
    /// Espera a que un cuadro llegue antes de necesitarlo.
    private static let margin = 0.04

    /// La grabación ya no puede seguir (disco lleno, captura detenida por el sistema…). Se llama una sola vez, en el hilo principal.
    var onFailure: ((Error) -> Void)?

    private let url: URL
    private let queue = DispatchQueue(label: "salsamania.grabacion", qos: .userInteractive)
    private let writer: AVAssetWriter
    private var video: AVAssetWriterInput?
    private let sound: AVAssetWriterInput
    private var encoder: VTCompressionSession?
    private var stream: SCStream?
    private var pacer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?

    private var frames: [(time: Double, image: CVPixelBuffer)] = []
    private var origin: Double?
    /// Hora del Mac y segundo del video del último bloque de audio.
    private var clock = (host: 0.0, media: 0.0) {
        didSet {
            lock.lock()
            sharedClock = clock
            lock.unlock()
        }
    }
    /// Copia del reloj que se puede leer desde otro hilo sin esperar a `queue`.
    private var sharedClock: (host: Double, media: Double)?
    private var samples: Int64 = 0
    private var slot = 0
    private var lastFrame = -1.0
    private var finishing = false
    private var failure: Error?
    private var summary = Summary()

    private static let rate = 44100.0
    private static let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    private var pendingAudio: [(start: Int64, buffer: AVAudioPCMBuffer)] = []
    private var pendingVideo: [CMSampleBuffer] = []
    private var written = 0.0
    /// Recién comprimido; lo deja el codificador desde su propio hilo.
    private var encoded: [CMSampleBuffer] = []
    private let lock = NSLock()

    init(url: URL) throws {
        self.url = url
        writer = try AVAssetWriter(url: url, fileType: .mp4)
        writer.movieFragmentInterval = CMTime(value: 5, timescale: 1)
        sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: RecordingLogic.audioBitRate,
        ])
        sound.expectsMediaDataInRealTime = true
        super.init()
    }

    // MARK: - Ventana

    /// Empieza a recibir la imagen de la ventana, sin guardar nada todavía.
    func prepare(window: NSWindow, titleBar: CGFloat, content: CGSize) async throws {
        let number = CGWindowID(await window.windowNumber)
        let shareable: SCShareableContent
        do {
            if #available(macOS 14.4, *) {
                // Solo lo de esta app: no necesita el permiso de grabación de pantalla.
                shareable = try await SCShareableContent.currentProcess
            } else {
                shareable = try await SCShareableContent.current
            }
        } catch {
            throw Failure.noPermission
        }
        guard let target = shareable.windows.first(where: { $0.windowID == number }) else { throw Failure.windowMissing }

        let config = SCStreamConfiguration()
        config.width = RecordingLogic.videoWidth
        config.height = RecordingLogic.videoHeight
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.itur_709
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 8
        config.showsCursor = false
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = true
        config.sourceRect = CGRect(x: 0, y: titleBar, width: content.width, height: content.height)
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func cancel() async {
        try? await stream?.stopCapture()
        stream = nil
        try? FileManager.default.removeItem(at: url)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { queue.async { self.fail(error) } }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = buffer.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        receive(image: image, time: buffer.presentationTimeStamp.seconds)
    }

    /// Cuadro nuevo, con su hora del reloj del Mac. Solo desde `queue`.
    private func receive(image: CVPixelBuffer, time: Double) {
        guard !finishing, let own = copy(image) else { return }
        if origin != nil { summary.captured += 1 }
        frames.append((time, own))
        while frames.count > 16 { frames.removeFirst() }
    }

    /// Para probar el grabador sin ventana.
    func feed(_ image: CVPixelBuffer, time: Double) { queue.sync { receive(image: image, time: time) } }

    /// Los cuadros del sistema se copian: retenerlos agota sus pocos búferes y la captura baja de ritmo.
    private func copy(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        if pool == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: CVPixelBufferGetPixelFormatType(source), kCVPixelBufferWidthKey: CVPixelBufferGetWidth(source),
                kCVPixelBufferHeightKey: CVPixelBufferGetHeight(source), kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let made else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(made, [])
        for plane in 0..<CVPixelBufferGetPlaneCount(source) {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane), let to = CVPixelBufferGetBaseAddressOfPlane(made, plane) else { continue }
            let a = CVPixelBufferGetBytesPerRowOfPlane(source, plane), b = CVPixelBufferGetBytesPerRowOfPlane(made, plane)
            for row in 0..<CVPixelBufferGetHeightOfPlane(source, plane) { memcpy(to + row * b, from + row * a, min(a, b)) }
        }
        CVPixelBufferUnlockBaseAddress(made, [])
        CVPixelBufferUnlockBaseAddress(source, .readOnly)
        CVBufferPropagateAttachments(source, made)
        return made
    }

    // MARK: - Empezar

    /// El video empieza en la hora `host` del reloj del Mac (`CACurrentMediaTime`).
    func begin(at host: Double) throws {
        try queue.sync {
            try makeEncoder()
            origin = host
            clock = (host, 0)
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            timer.schedule(deadline: .now(), repeating: 1 / Double(RecordingLogic.fps), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.pace() }
            timer.resume()
            pacer = timer
        }
    }

    private func makeEncoder() throws {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(RecordingLogic.videoWidth), height: Int32(RecordingLogic.videoHeight),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let session else { throw Failure.writing("El Mac no pudo preparar la compresión del video (\(status))") }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: RecordingLogic.videoBitRate,
            kVTCompressionPropertyKey_ExpectedFrameRate: RecordingLogic.fps,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: RecordingLogic.fps * 2,
            // Sin cuadros que dependan de los siguientes, el final se puede cortar en cualquier punto.
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary)
        encoder = session
    }

    /// Segundos grabados.
    var elapsed: Double { queue.sync { origin == nil ? 0 : max(0, media(at: CACurrentMediaTime())) } }

    private func media(at host: Double) -> Double { clock.media + host - clock.host }

    /// Segundo del video en que suena la posición que un deck muestra en la hora `host`. nil si el video no ha empezado.
    func soundTime(at host: Double) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return sharedClock.map { $0.media + host - $0.host + Self.audioLag + Self.displayLag }
    }

    // MARK: - Audio

    /// Bloque de lo que sale del motor. Se llama desde el hilo del tap.
    func audio(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        guard when.isHostTimeValid, let copy = Self.slice(buffer, from: 0) else { return }
        let host = AVAudioTime.seconds(forHostTime: when.hostTime)
        queue.async { self.receive(copy, host: host) }
    }

    private static func slice(_ buffer: AVAudioPCMBuffer, from first: Int, count: Int? = nil) -> AVAudioPCMBuffer? {
        let total = min(count ?? .max, Int(buffer.frameLength) - first)
        guard total > 0, buffer.format.channelCount == 2, let from = buffer.floatChannelData,
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)), let to = copy.floatChannelData else { return nil }
        copy.frameLength = AVAudioFrameCount(total)
        for channel in 0..<2 { to[channel].update(from: from[channel] + first, count: total) }
        return copy
    }

    private var nextHost: Double { clock.host + Double(samples) / Self.rate - clock.media }

    private func receive(_ buffer: AVAudioPCMBuffer, host: Double) {
        guard let origin, !finishing else { return }
        var block = buffer, host = host
        let gap = host - nextHost
        if gap > 0.02 {
            // Hueco: el motor se reinició o cambió la salida.
            if samples > 0 {
                summary.gaps += 1
                summary.silence += gap
            }
            addSilence(gap)
        } else if gap < -0.02 {
            // Bloque anterior al comienzo, o que pisa el silencio ya puesto.
            let skip = Int(-gap * Self.rate)
            guard let rest = Self.slice(buffer, from: skip) else { return }
            block = rest
            host += Double(skip) / Self.rate
        }
        clock = (host, Double(samples) / Self.rate)
        summary.drift = host - origin - clock.media
        pendingAudio.append((samples, block))
        samples += Int64(block.frameLength)
    }

    private func addSilence(_ seconds: Double) {
        var left = Int(seconds * Self.rate)
        while left > 0 {
            let count = min(left, Int(Self.rate))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(count)), let data = buffer.floatChannelData else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            for channel in 0..<2 { data[channel].update(repeating: 0, count: count) }
            pendingAudio.append((samples, buffer))
            samples += Int64(count)
            left -= count
        }
    }

    // MARK: - Ritmo

    private func pace() {
        guard origin != nil, !finishing else { return }
        let now = CACurrentMediaTime()
        // El motor lleva un rato sin entregar nada: el video sigue, en silencio.
        let late = now - nextHost
        if late > 1 {
            summary.gaps += 1
            summary.silence += late - 0.3
            addSilence(late - 0.3)
        }
        var budget = RecordingLogic.fps
        while budget > 0 {
            let due = clock.host + Double(slot) / Double(RecordingLogic.fps) - clock.media - Self.audioLag
            guard due + Self.audioLag + Self.margin <= now else { break }
            while frames.count > 1, frames[1].time <= due + 0.004 { frames.removeFirst() }
            guard let frame = frames.first, let encoder else { break }
            if frame.time == lastFrame { summary.repeated += 1 }
            lastFrame = frame.time
            let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: frame.image, presentationTimeStamp: CMTime(value: CMTimeValue(slot), timescale: CMTimeScale(RecordingLogic.fps)),
                                                         duration: CMTime(value: 1, timescale: CMTimeScale(RecordingLogic.fps)), frameProperties: nil, infoFlagsOut: nil) { [weak self] status, _, sample in
                guard let self, status == noErr, let sample else { return }
                self.lock.lock()
                self.encoded.append(sample)
                self.lock.unlock()
            }
            if status != noErr { return fail(Failure.writing("La compresión del video falló (\(status))")) }
            slot += 1
            budget -= 1
        }
        write(until: media(at: now) - Self.hold)
        // El disco lleva demasiado tiempo sin aceptar datos.
        if pendingVideo.count > RecordingLogic.fps * 90 { fail(Failure.writing("El disco no alcanza a guardar el video")) }
    }

    /// Pasa al archivo lo pendiente anterior a `time`, imagen y sonido intercalados. Lo que no quepa ahora espera.
    private func write(until time: Double) {
        lock.lock()
        pendingVideo += encoded
        encoded.removeAll(keepingCapacity: true)
        lock.unlock()
        guard failure == nil, video != nil || (pendingVideo.first?.presentationTimeStamp.seconds ?? .infinity) < time else { return }
        if video == nil, let first = pendingVideo.first {
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: first.formatDescription)
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            writer.add(sound)
            guard writer.startWriting() else { return fail(writer.error ?? Failure.writing("No se pudo crear el archivo")) }
            writer.startSession(atSourceTime: .zero)
            video = input
        }
        guard let video else { return }
        while true {
            let nextVideo = pendingVideo.first.map(\.presentationTimeStamp.seconds).flatMap { $0 < time ? $0 : nil }
            let nextAudio = pendingAudio.first.map { Double($0.start) / Self.rate }.flatMap { $0 < time ? $0 : nil }
            let canVideo = nextVideo != nil && video.isReadyForMoreMediaData
            let canAudio = nextAudio != nil && sound.isReadyForMoreMediaData
            let ok: Bool
            if canVideo, !canAudio || nextVideo! <= nextAudio! {
                ok = video.append(pendingVideo.removeFirst())
            } else if canAudio {
                let (start, buffer) = pendingAudio.removeFirst()
                guard let sample = Self.sample(buffer, at: start) else { continue }
                ok = sound.append(sample)
                written = Double(start + Int64(buffer.frameLength)) / Self.rate
            } else {
                break
            }
            if !ok { return fail(writer.error ?? Failure.writing("No se pudo escribir en el archivo")) }
        }
    }

    private static func sample(_ buffer: AVAudioPCMBuffer, at start: Int64) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: CMTime(value: start, timescale: CMTimeScale(rate)), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                             formatDescription: buffer.format.formatDescription, sampleCount: CMItemCount(buffer.frameLength),
                             sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                                                                        bufferList: buffer.audioBufferList) == noErr else { return nil }
        return sample
    }

    private func fail(_ error: Error) {
        guard failure == nil, !finishing else { return }
        failure = error
        pacer?.cancel()
        DispatchQueue.main.async { self.onFailure?(error) }
    }

    // MARK: - Terminar

    /// Se abre cuando el archivo ya está cerrado.
    private let closed = DispatchGroup()

    /// Espera, sin devolver el control, a que se cierre el archivo que se está guardando.
    @discardableResult
    func waitUntilClosed() -> Bool { closed.wait(timeout: .now() + 25) == .success }

    /// Cierra el archivo en la hora `host`, recortando lo posterior y bajando el audio en los últimos segundos.
    func finish(at host: Double) async throws -> Summary {
        closed.enter()
        defer { closed.leave() }
        let result: Result<Void, Error> = await withCheckedContinuation { done in
            queue.async { done.resume(returning: Result { try self.close(at: host) }) }
        }
        try? await stream?.stopCapture()
        stream = nil
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        if writer.status == .writing {
            await writer.finishWriting()
        } else if case .failure(Failure.tooShort) = result {
            try? FileManager.default.removeItem(at: url)
        }
        try result.get()
        if let error = writer.error { throw error }
        return summary
    }

    private func close(at host: Double) throws {
        finishing = true
        pacer?.cancel()
        // Un fallo de la captura deja lo grabado hasta ahí en buen estado; uno del archivo, no.
        if writer.status == .failed { throw writer.error ?? Failure.writing("No se pudo escribir en el archivo") }
        failure = nil
        guard let encoder else { throw Failure.tooShort }
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        lock.lock()
        pendingVideo += encoded
        encoded = []
        lock.unlock()
        let received = min(Double(slot) / Double(RecordingLogic.fps), Double(samples) / Self.rate)
        let end = RecordingLogic.end(stop: media(at: host), written: written, received: received)
        guard end >= 1, !pendingVideo.isEmpty || video != nil else { throw Failure.tooShort }
        pendingVideo.removeAll { $0.presentationTimeStamp.seconds >= end - 0.001 }
        let last = Int64(end * Self.rate), length = min(Self.fade, end - written, end / 2)
        pendingAudio = pendingAudio.compactMap { start, buffer in
            guard start < last, let kept = Self.slice(buffer, from: 0, count: Int(last - start)), let data = kept.floatChannelData else { return nil }
            for index in 0..<Int(kept.frameLength) {
                let gain = RecordingLogic.fadeGain(at: Double(start + Int64(index)) / Self.rate, end: end, length: length)
                data[0][index] *= gain
                data[1][index] *= gain
            }
            return (start, kept)
        }
        let limit = Date().addingTimeInterval(20)
        while !pendingVideo.isEmpty || !pendingAudio.isEmpty {
            write(until: .infinity)
            if writer.status == .failed { throw writer.error ?? Failure.writing("No se pudo escribir en el archivo") }
            if Date() > limit { throw Failure.writing("El disco no aceptó los últimos segundos") }
            if !pendingVideo.isEmpty || !pendingAudio.isEmpty { usleep(5000) }
        }
        writer.endSession(atSourceTime: CMTime(seconds: end, preferredTimescale: 90000))
        video?.markAsFinished()
        sound.markAsFinished()
        summary.seconds = end
        summary.frames = slot
    }
}
