import AVFoundation
import Foundation
import NaturalLanguage

struct LyricsRequest: Sendable {
    let songID: Int64
    let url: URL
    let title: String
    let artist: String
    /// Corregir los tiempos con transcripción (etapas 2 a 4). Sin esto solo se busca la letra.
    var autoCorrect = true
    /// Ignora la caché y procesa de nuevo.
    var force = false
    /// Guarda un `.lrc` junto al archivo de audio.
    var exportLRC = false
}

enum LyricsUpdate: Sendable {
    case status(String)
    /// Letra de LRCLIB tal cual, para mostrarla mientras se corrige.
    case provisional(SyncedLyrics, hash: String)
}

struct LyricsOutcome: Sendable {
    let hash: String
    let entry: LyricsCacheEntry
}

/// Orquesta la cascada de etapas, de la más barata a la más cara. Cada etapa mide su calidad
/// y solo se pasa a la siguiente si no alcanza el umbral. Una sola canción en proceso a la vez.
actor LyricsEngine {
    let cache: LyricsCache
    private let client = LRCLibClient()
    private let transcriber: Transcriber
    private let separator: VocalSeparator
    private let aligner: ForcedAligner
    private let thresholds: LyricsThresholds

    init(cache: LyricsCache, transcriber: Transcriber = WhisperTranscriber(), separator: VocalSeparator = DemucsSeparator(),
         aligner: ForcedAligner = ProcessAligner(), thresholds: LyricsThresholds = .standard) {
        self.cache = cache
        self.transcriber = transcriber
        self.separator = separator
        self.aligner = aligner
        self.thresholds = thresholds
    }

    /// Una entrada guardada vale mientras no haya algo mejor que intentar.
    static func needsWork(_ entry: LyricsCacheEntry, autoCorrect: Bool, now: Date = Date()) -> Bool {
        if entry.instrumental { return false }
        if entry.lyrics?.source == .userImported { return false }
        if entry.needsLookup { return true }
        // Si cambia el algoritmo, se reprocesan solo las pistas con origen peor que «corregida».
        if entry.pipelineVersion < LyricsCache.pipelineVersion, entry.lyrics?.source.isBelowCorrected ?? true { return true }
        if autoCorrect, !entry.correctionAttempted, entry.lyrics == nil || entry.lyrics?.source == .lrclibRaw { return true }
        // Sin letra: LRCLIB crece con el tiempo, se vuelve a mirar cada dos semanas.
        if entry.lyrics == nil, now.timeIntervalSince(entry.savedAt) > 14 * 86400 { return true }
        return false
    }

    func process(_ request: LyricsRequest, update: @escaping @Sendable (LyricsUpdate) -> Void) async throws -> LyricsOutcome {
        guard let hash = LyricsCache.fileHash(request.url) else { throw ToolError(message: "No se pudo leer el archivo de audio") }
        let cached = cache.load(hash)
        if !request.force, let cached, !Self.needsWork(cached, autoCorrect: request.autoCorrect) {
            return LyricsOutcome(hash: hash, entry: cached)
        }
        let duration = Self.duration(of: request.url)
        var rejections: [String] = []

        // MARK: Etapa 1 — LRCLIB
        update(.status("Buscando la letra…"))
        var candidates: [LRCLibTrack] = []
        var plain = cached?.plainLyrics
        var lookupFailed = false
        do {
            let exact = try await client.get(title: request.title, artist: request.artist, album: nil, duration: duration)
            if exact?.instrumental == true { return finish(hash, LyricsCacheEntry(instrumental: true), request) }
            if let exact, exact.hasSynced {
                candidates = [exact]
            } else {
                var found = try await client.search(title: LRCLibClient.normalizeTitle(request.title), artist: request.artist)
                if found.isEmpty, !request.artist.isEmpty {
                    // El artista de la biblioteca puede no coincidir con el de LRCLIB: la duración hace de filtro.
                    found = LRCLibClient.candidates(try await client.search(title: LRCLibClient.normalizeTitle(request.title), artist: ""),
                                                    duration: duration, tolerance: 3)
                }
                let near = LRCLibClient.candidates(found, duration: duration)
                candidates = Array(near.filter(\.hasSynced).prefix(3))
                if candidates.isEmpty, near.first?.instrumental == true { return finish(hash, LyricsCacheEntry(instrumental: true), request) }
                if let text = exact?.plainLyrics ?? near.first(where: \.hasPlain)?.plainLyrics, !text.trimmed.isEmpty { plain = text }
            }
        } catch {
            try Task.checkCancellation()
            // Sin conexión: se salta la etapa 1 y se repetirá la búsqueda más adelante.
            lookupFailed = true
            rejections.append("LRCLIB: \(error.localizedDescription)")
        }
        try Task.checkCancellation()

        let parsed = candidates.map { LRCParser.parse($0.syncedLyrics ?? "") }.filter { !$0.isEmpty }
        let raw = parsed.first.map { SyncedLyrics(lines: $0, source: .lrclibRaw, quality: nil) }
        if let raw { update(.provisional(raw, hash: hash)) }

        guard request.autoCorrect else {
            return finish(hash, LyricsCacheEntry(lyrics: raw, plainLyrics: plain, needsLookup: lookupFailed), request)
        }

        // MARK: Etapa 2 — voz y transcripción
        let referenceText = parsed.first?.map(\.text) ?? plain.map(LRCParser.parsePlain) ?? []
        let language = Self.language(of: referenceText.joined(separator: "\n"))
        var vocals: URL?
        if separator.isAvailable {
            update(.status("Aislando la voz…"))
            do {
                vocals = try await separator.separate(url: request.url, duration: duration)
            } catch {
                try Task.checkCancellation()
                rejections.append("separación: \(error.localizedDescription)")
            }
        }
        defer { if let vocals { try? FileManager.default.removeItem(at: vocals) } }
        let audio = vocals ?? request.url

        var words: [TimedWord] = []
        var spoken = language
        // Si la transcripción falla (sin red para bajar el modelo, por ejemplo), la corrección queda pendiente.
        var transcribed = true
        do {
            let prompt = referenceText.prefix(6).joined(separator: " ")
            let transcription = try await transcriber.transcribe(url: audio, duration: duration, language: language, prompt: prompt.isEmpty ? nil : prompt,
                                                                 vocalsOnly: vocals != nil) { update(.status($0)) }
            words = transcription.words
            spoken = language ?? transcription.language
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            transcribed = false
            rejections.append("transcripción: \(error.localizedDescription)")
        }
        try Task.checkCancellation()

        // MARK: Etapa 3 — corrección de tiempos
        var alignText = plain.map(LRCParser.parsePlain) ?? []
        // Números del intento de corrección rechazado: se guardan para poder ajustar los umbrales.
        var attempt: QualityReport?
        if !parsed.isEmpty {
            update(.status("Ajustando los tiempos…"))
            var best: (lines: [LyricLine], outcome: TimingCorrector.Outcome)?
            for lines in parsed {
                let outcome = TimingCorrector.correct(lines: lines, words: words, thresholds: thresholds)
                if best == nil || Self.isBetter(outcome, than: best!.outcome) { best = (lines, outcome) }
            }
            if let best {
                if case .accepted(var lyrics) = best.outcome.result {
                    let earlier = lyrics.quality?.rejections ?? []
                    lyrics.quality?.rejections = rejections + earlier
                    return finish(hash, LyricsCacheEntry(lyrics: lyrics, plainLyrics: plain, correctionAttempted: true), request)
                }
                rejections += best.outcome.report.rejections
                attempt = best.outcome.report
                alignText = best.lines.map(\.text)
            }
        }

        // MARK: Etapa 4 — forced alignment con el texto
        if !alignText.isEmpty {
            if aligner.isAvailable {
                update(.status("Alineando la letra con el audio…"))
                do {
                    let lines = try await aligner.align(audio: audio, lines: alignText, language: spoken, duration: duration)
                    let report = QualityReport(matchedRatio: 1, meanError: 0, slope: 1, intercept: 0, method: .none, resolvedBy: "alineación", rejections: rejections)
                    return finish(hash, LyricsCacheEntry(lyrics: SyncedLyrics(lines: lines, source: .forcedAlignment, quality: report),
                                                         plainLyrics: plain, correctionAttempted: true), request)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    rejections.append(error.localizedDescription)
                }
            } else {
                rejections.append("alineación: no disponible")
            }
            // Letra sin tiempos y sin alineador: los tiempos salen de emparejar el texto con lo transcrito.
            if parsed.isEmpty, let placed = TimingCorrector.placePlain(alignText, words: words, thresholds: thresholds) {
                var lyrics = placed
                lyrics.quality?.rejections = rejections
                return finish(hash, LyricsCacheEntry(lyrics: lyrics, plainLyrics: plain, correctionAttempted: true), request)
            }
        }

        // MARK: Lo mejor que haya
        var report = attempt ?? QualityReport(matchedRatio: 0, meanError: 0, slope: 1, intercept: 0, method: .none)
        report.method = .none
        report.rejections = rejections
        if let raw {
            // LRC sin corregir: la interfaz avisa de que la sincronización es aproximada.
            report.resolvedBy = "sin corregir"
            var lyrics = raw
            lyrics.quality = report
            return finish(hash, LyricsCacheEntry(lyrics: lyrics, plainLyrics: plain, needsLookup: lookupFailed, correctionAttempted: transcribed), request)
        }
        // Sin letra: transcripción desde cero. Con muy pocas palabras se da por pista sin voz.
        let lines = TimingCorrector.linesFromWords(words)
        guard words.count >= 12, lines.count >= 3 else {
            return finish(hash, LyricsCacheEntry(plainLyrics: plain, needsLookup: lookupFailed, correctionAttempted: transcribed), request)
        }
        report.resolvedBy = "transcripción"
        return finish(hash, LyricsCacheEntry(lyrics: SyncedLyrics(lines: lines, source: .whisperOnly, quality: report), plainLyrics: plain,
                                             needsLookup: lookupFailed, correctionAttempted: true), request)
    }

    /// Guarda una letra aportada por el usuario (un `.lrc` propio). No se reprocesa sola.
    func importLRC(_ text: String, for url: URL) throws -> LyricsOutcome {
        guard let hash = LyricsCache.fileHash(url) else { throw ToolError(message: "No se pudo leer el archivo de audio") }
        let lines = LRCParser.parse(text)
        guard !lines.isEmpty else { throw ToolError(message: "El archivo no tiene líneas con tiempo") }
        let entry = LyricsCacheEntry(lyrics: SyncedLyrics(lines: lines, source: .userImported, quality: nil), correctionAttempted: true)
        cache.save(entry, hash: hash)
        return LyricsOutcome(hash: hash, entry: entry)
    }

    private func finish(_ hash: String, _ entry: LyricsCacheEntry, _ request: LyricsRequest) -> LyricsOutcome {
        cache.save(entry, hash: hash)
        if request.exportLRC, let lyrics = entry.lyrics {
            let target = request.url.deletingPathExtension().appendingPathExtension("lrc")
            try? LRCParser.serialize(lyrics.lines, offset: cache.offset(hash)).write(to: target, atomically: true, encoding: .utf8)
        }
        // Registro: qué etapa resolvió cada pista y por qué se rechazaron las anteriores.
        let quality = entry.lyrics?.quality
        NSLog("Letra «%@»: %@ %@ %@", request.title, entry.instrumental ? "instrumental" : entry.lyrics?.source.rawValue ?? "sin letra",
              quality?.resolvedBy ?? "", quality?.rejections.joined(separator: "; ") ?? "")
        return LyricsOutcome(hash: hash, entry: entry)
    }

    /// Entre candidatos gana el aceptado; a igualdad, el de menor error y más líneas emparejadas.
    static func isBetter(_ a: TimingCorrector.Outcome, than b: TimingCorrector.Outcome) -> Bool {
        func accepted(_ outcome: TimingCorrector.Outcome) -> Bool { if case .accepted = outcome.result { return true } else { return false } }
        if accepted(a) != accepted(b) { return accepted(a) }
        if accepted(a) {
            // La lineal es más fiable que la de tramos.
            if a.report.method != b.report.method { return a.report.method == .linear }
            return a.report.meanError < b.report.meanError
        }
        return a.report.matchedRatio > b.report.matchedRatio
    }

    static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// Idioma predominante de la letra (código de dos letras). Con idiomas mezclados se fuerza el que domina.
    static func language(of text: String) -> String? {
        guard text.count >= 40 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return String(language.rawValue.prefix(2))
    }
}
