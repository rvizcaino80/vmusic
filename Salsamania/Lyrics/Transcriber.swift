import Foundation
import WhisperKit

struct Transcription {
    var words: [TimedWord]
    var language: String?
}

/// Etapa 2: palabras con tiempo de inicio y fin, sacadas del audio.
protocol Transcriber {
    /// - Parameters:
    ///   - vocalsOnly: el audio es la voz aislada; permite descartar lo transcrito en tramos de silencio.
    func transcribe(url: URL, duration: TimeInterval, language: String?, prompt: String?, vocalsOnly: Bool,
                    status: @escaping @Sendable (String) -> Void) async throws -> Transcription
}

/// Transcripción con WhisperKit (Core ML, en el propio Mac).
actor WhisperTranscriber: Transcriber {
    /// Variante comprimida de large-v3-turbo. Se baja una sola vez (632 MB) a la carpeta de datos de la app.
    static let model = "openai_whisper-large-v3-v20240930_turbo_632MB"
    static let modelsDirectory = Paths.appSupport.appendingPathComponent("Lyrics/models")
    /// Las palabras por debajo de esta probabilidad suelen ser inventadas.
    static let minimumProbability = 0.4
    /// Los modelos se sueltan de la memoria tras este tiempo sin uso.
    static let idleUnload: TimeInterval = 5 * 60

    private var kit: WhisperKit?
    private var lastUse = Date()
    private var unloadTask: Task<Void, Never>?

    private func loaded(status: @escaping @Sendable (String) -> Void) async throws -> WhisperKit {
        if let kit { return kit }
        try? FileManager.default.createDirectory(at: Self.modelsDirectory, withIntermediateDirectories: true)
        status("Descargando el modelo de transcripción…")
        let folder = try await WhisperKit.download(variant: Self.model, downloadBase: Self.modelsDirectory) { progress in
            status("Descargando el modelo de transcripción: \(Int(progress.fractionCompleted * 100)) %")
        }
        try Task.checkCancellation()
        // La primera carga compila el modelo para este Mac y tarda bastante más que las siguientes.
        status("Preparando el modelo de transcripción…")
        let config = WhisperKitConfig(model: Self.model, downloadBase: Self.modelsDirectory, modelFolder: folder.path,
                                      verbose: false, logLevel: .error, prewarm: false, load: true, download: false)
        let created = try await WhisperKit(config)
        kit = created
        return created
    }

    func transcribe(url: URL, duration: TimeInterval, language: String?, prompt: String?, vocalsOnly: Bool,
                    status: @escaping @Sendable (String) -> Void) async throws -> Transcription {
        let kit = try await loaded(status: status)
        lastUse = Date()
        defer { scheduleUnload() }

        var options = DecodingOptions(verbose: false, language: language, detectLanguage: language == nil,
                                      skipSpecialTokens: true, wordTimestamps: true, chunkingStrategy: .vad)
        // Las primeras líneas de la letra como contexto: mejora el vocabulario sin forzar el resultado.
        if let prompt, !prompt.isEmpty, let tokenizer = kit.tokenizer {
            let tokens = tokenizer.encode(text: " " + prompt).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            if !tokens.isEmpty { options.promptTokens = Array(tokens.suffix(120)) }
        }

        var words: [TimedWord] = []
        var detected = language
        let windows = Self.windows(duration: duration)
        for (index, window) in windows.enumerated() {
            try Task.checkCancellation()
            status(windows.count > 1 ? "Transcribiendo (\(index + 1) de \(windows.count))…" : "Transcribiendo…")
            let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: url.path, startTime: window.start, endTime: window.end)
            let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
            try Task.checkCancellation()
            if detected == nil { detected = results.first?.language }
            if options.language == nil, let detected { options.language = detected; options.detectLanguage = false }
            for segment in results.flatMap(\.segments) where segment.noSpeechProb <= 0.6 {
                for word in segment.words ?? [] {
                    let text = LyricsText.normalize(word.word)
                    let start = Double(word.start) + window.start, end = Double(word.end) + window.start
                    guard !text.isEmpty, Double(word.probability) >= Self.minimumProbability, end > start else { continue }
                    // En el solape entre ventanas cada mitad es de una ventana distinta.
                    if index > 0, start < window.start + Self.overlap / 2 { continue }
                    if index < windows.count - 1, start >= window.end - Self.overlap / 2 { continue }
                    // Con la voz aislada, lo transcrito donde no hay voz es inventado.
                    if vocalsOnly, Self.rms(samples, from: Double(word.start), to: Double(word.end)) < 0.004 { continue }
                    words.append(TimedWord(text: text, start: start, end: end, probability: Double(word.probability),
                                           raw: word.word.trimmingCharacters(in: .whitespaces)))
                }
            }
        }
        words.sort { $0.start < $1.start }
        return Transcription(words: words, language: detected)
    }

    static let overlap = 10.0

    /// Las pistas de más de 15 min se procesan en ventanas de 5 min con 10 s de solape, para acotar la memoria.
    static func windows(duration: TimeInterval) -> [(start: Double, end: Double)] {
        guard duration > 15 * 60 else { return [(0, max(duration, 1))] }
        var result: [(Double, Double)] = []
        var start = 0.0
        while start < duration - overlap {
            result.append((start, min(duration, start + 300)))
            start += 300 - overlap
        }
        return result
    }

    private static func rms(_ samples: [Float], from start: Double, to end: Double, sampleRate: Double = 16000) -> Float {
        let a = max(0, Int(start * sampleRate)), b = min(samples.count, Int(end * sampleRate))
        guard b > a else { return 0 }
        var sum: Float = 0
        for i in a..<b { sum += samples[i] * samples[i] }
        return (sum / Float(b - a)).squareRoot()
    }

    private func scheduleUnload() {
        unloadTask?.cancel()
        unloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.idleUnload * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.unloadIfIdle()
        }
    }

    private func unloadIfIdle() async {
        guard Date().timeIntervalSince(lastUse) >= Self.idleUnload - 1, let kit else { return }
        self.kit = nil
        await kit.unloadModels()
    }
}
