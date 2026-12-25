import XCTest
@testable import Salsamania

/// Letras sincronizadas: parser de LRC, corrección de tiempos y reglas de la caché. Sin red ni audio.
final class LyricsTests: XCTestCase {
    // MARK: LRC

    func testParserAppliesOffsetAndExpandsMultipleMarks() {
        let lrc = """
        [ar:Artista]
        [offset:+500]
        [00:10.00]Primera línea
        [00:12.50][01:30.00]Coro repetido
        [00:20.00]
        [00:15.123]Tercera <00:15.50>con <00:16.00>marcas

        texto suelto
        """
        let lines = LRCParser.parse(lrc)
        XCTAssertEqual(lines.map(\.text), ["Primera línea", "Coro repetido", "Tercera con marcas", "Coro repetido"])
        XCTAssertEqual(lines[0].start, 9.5, accuracy: 0.001)
        XCTAssertEqual(lines[3].start, 89.5, accuracy: 0.001)
        XCTAssertEqual(lines.map(\.id), [0, 1, 2, 3])
    }

    func testParserRoundTrip() {
        let lines = LRCParser.parse("[00:01.50]Uno\n[01:02.03]Dos\n")
        let again = LRCParser.parse(LRCParser.serialize(lines))
        XCTAssertEqual(again.map(\.text), ["Uno", "Dos"])
        XCTAssertEqual(again[1].start, 62.03, accuracy: 0.011)
        XCTAssertEqual(LRCParser.parse(LRCParser.serialize(lines, offset: 0.5))[0].start, 2.0, accuracy: 0.011)
    }

    func testNormalization() {
        XCTAssertEqual(LyricsText.tokens("¡Qué rico, mamá! (bis)"), ["que", "rico", "mama", "bis"])
        XCTAssertGreaterThanOrEqual(LyricsText.similarity("corazon", "corason"), 0.75)
        XCTAssertLessThan(LyricsText.similarity("amor", "mar"), 0.75)
    }

    func testTitleNormalization() {
        XCTAssertEqual(LRCLibClient.normalizeTitle("Pedro Navaja (Remastered 2011)"), "Pedro Navaja")
        XCTAssertEqual(LRCLibClient.normalizeTitle("Idilio - Radio Edit"), "Idilio")
        XCTAssertEqual(LRCLibClient.normalizeTitle("La Vida Es Un Carnaval feat. Alguien"), "La Vida Es Un Carnaval")
        XCTAssertEqual(LRCLibClient.normalizeTitle("Llorarás"), "Llorarás")
    }

    func testCandidatesByDuration() {
        let tracks = [LRCLibTrack(id: 1, duration: 200), LRCLibTrack(id: 2, duration: 251), LRCLibTrack(id: 3, duration: 244), LRCLibTrack(id: 4, duration: nil)]
        XCTAssertEqual(LRCLibClient.candidates(tracks, duration: 245).map(\.id), [3, 2])
    }

    // MARK: Corrección de tiempos

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    /// Canción de mentira con coro repetido: textos, tiempos reales y lo que «oye» el transcriptor
    /// (pierde un 8 % de las palabras y entiende mal otro 8 %).
    private func song() -> (texts: [String], truth: [Double], words: [TimedWord]) {
        var rng = Generator(state: 42)
        let vocabulary = "amor corazon noche baila ritmo sabor calle luna fuego vida canto tambor negra rumba cielo mar dulce pena llanto risa camino tiempo sueno beso piel"
            .split(separator: " ").map(String.init)
        func line() -> String { (0..<Int.random(in: 4...7, using: &rng)).map { _ in vocabulary.randomElement(using: &rng)! }.joined(separator: " ") }
        let chorus = (0..<4).map { _ in line() }
        var texts: [String] = []
        for _ in 0..<4 { texts += (0..<6).map { _ in line() } + chorus }
        var truth: [Double] = []
        var time = 12.0
        for text in texts {
            truth.append(time)
            time += Double(text.split(separator: " ").count) * 0.45 + Double.random(in: 0.5...2.0, using: &rng)
        }
        var words: [TimedWord] = []
        for (text, start) in zip(texts, truth) {
            for (index, word) in text.split(separator: " ").enumerated() {
                let chance = Double.random(in: 0...1, using: &rng)
                if chance < 0.08 { continue }
                let heard = chance < 0.16 ? "xx" + word : String(word)
                let at = start + Double(index) * 0.45 + Double.random(in: -0.08...0.08, using: &rng)
                words.append(TimedWord(text: heard, start: at, end: at + 0.35, probability: 0.9, raw: heard))
            }
        }
        return (texts, truth, words)
    }

    private func lines(_ texts: [String], _ starts: [Double]) -> [LyricLine] {
        zip(texts, starts).enumerated().map { LyricLine(id: $0.offset, start: $0.element.1, end: nil, text: $0.element.0, confidence: nil) }
    }

    private func assertCorrected(_ input: [LyricLine], words: [TimedWord], truth: [Double], method: CorrectionMethod, file: StaticString = #filePath, line: UInt = #line) {
        guard case .accepted(let lyrics) = TimingCorrector.correct(lines: input, words: words).result else {
            return XCTFail("La corrección debía aceptarse", file: file, line: line)
        }
        XCTAssertEqual(lyrics.quality?.method, method, file: file, line: line)
        XCTAssertEqual(lyrics.source, .lrclibCorrected, file: file, line: line)
        let mean = zip(lyrics.lines, truth).map { abs($0.start - $1) }.reduce(0, +) / Double(truth.count)
        XCTAssertLessThan(mean, 0.3, file: file, line: line)
        for item in lyrics.lines { if let end = item.end { XCTAssertGreaterThanOrEqual(end, item.start, file: file, line: line) } }
    }

    func testShiftedLRCIsCorrectedLinearly() {
        let (texts, truth, words) = song()
        assertCorrected(lines(texts, truth.map { $0 + 3 }), words: words, truth: truth, method: .linear)
        // Un desfase mayor que la banda de búsqueda también se encuentra.
        assertCorrected(lines(texts, truth.map { $0 + 45 }), words: words, truth: truth, method: .linear)
    }

    func testStretchedLRCIsCorrectedLinearly() {
        let (texts, truth, words) = song()
        assertCorrected(lines(texts, truth.map { $0 * 1.03 }), words: words, truth: truth, method: .linear)
    }

    func testMissingVerseIsCorrectedPiecewise() {
        let (texts, truth, words) = song()
        // Al LRC le falta un verso entero y todo lo que sigue va 18 s adelantado: es otra versión de la canción.
        let cut = 14..<19
        var cutTexts = texts, want = truth
        cutTexts.removeSubrange(cut)
        want.removeSubrange(cut)
        let gap = truth[19] - truth[14]
        let times = want.enumerated().map { $0.offset >= 14 ? $0.element - gap + 2 : $0.element + 2 }
        assertCorrected(lines(cutTexts, times), words: words, truth: want, method: .dtw)
    }

    func testOtherSongIsRejected() {
        let (_, truth, words) = song()
        let other = (0..<30).map { _ in "house night dance tonight feeling" }
        let outcome = TimingCorrector.correct(lines: lines(other, Array(truth.prefix(30))), words: words)
        guard case .rejected(let reason, _) = outcome.result else { return XCTFail("Debía rechazarse") }
        XCTAssertFalse(reason.isEmpty)
    }

    func testPlainLyricsGetTimesFromTranscription() throws {
        let (texts, truth, words) = song()
        let placed = try XCTUnwrap(TimingCorrector.placePlain(texts, words: words))
        XCTAssertEqual(placed.source, .forcedAlignment)
        let mean = zip(placed.lines, truth).map { abs($0.start - $1) }.reduce(0, +) / Double(truth.count)
        XCTAssertLessThan(mean, 0.5)
    }

    func testWordsGroupIntoLines() {
        let (_, _, words) = song()
        let grouped = TimingCorrector.linesFromWords(words)
        XCTAssertGreaterThan(grouped.count, 20)
        XCTAssertTrue(grouped.allSatisfy { $0.text.split(separator: " ").count <= 8 })
        XCTAssertEqual(grouped.map(\.start), grouped.map(\.start).sorted())
    }

    func testTheilSenIgnoresBadAnchors() throws {
        var anchors = (0..<20).map { TimingCorrector.Anchor(line: $0, x: Double($0) * 10, y: Double($0) * 10 * 1.02 + 4) }
        anchors[5] = TimingCorrector.Anchor(line: 5, x: 50, y: 300)
        anchors[12] = TimingCorrector.Anchor(line: 12, x: 120, y: 2)
        let fit = try XCTUnwrap(TimingCorrector.fitLine(anchors))
        XCTAssertEqual(fit.slope, 1.02, accuracy: 0.002)
        XCTAssertEqual(fit.intercept, 4, accuracy: 0.2)
        XCTAssertEqual(TimingCorrector.monotonic(anchors).count, 18)
    }

    func testStretchedFirstWordDoesNotMoveTheLine() {
        // El transcriptor adelanta 9 s la primera palabra de una línea (la estira dentro del tramo instrumental).
        let texts = (0..<12).map { "linea\($0) uno dos tres cuatro" }
        let truth = (0..<12).map { 10 + Double($0) * 5 }
        var words: [TimedWord] = []
        for (index, text) in texts.enumerated() {
            for (position, word) in text.split(separator: " ").enumerated() {
                var at = truth[index] + Double(position) * 0.4
                if index == 6, position == 0 { at -= 9 }
                words.append(TimedWord(text: String(word), start: at, end: at + 0.3, probability: 0.9))
            }
        }
        guard case .accepted(let lyrics) = TimingCorrector.correct(lines: lines(texts, truth.map { $0 + 2 }), words: words).result else {
            return XCTFail("Debía aceptarse")
        }
        XCTAssertEqual(lyrics.quality?.method, .linear)
        XCTAssertEqual(lyrics.lines[6].start, truth[6], accuracy: 0.3)
        XCTAssertEqual(lyrics.quality?.meanError ?? 1, 0, accuracy: 0.15)
    }

    func testLocalOutliersAreDroppedButStepsAreKept() {
        // Un salto de 20 s a mitad (otra versión de la canción) no es un error; un ancla suelta a 5 s, sí.
        var anchors = (0..<20).map { TimingCorrector.Anchor(line: $0, x: Double($0) * 5, y: Double($0) * 5 + ($0 >= 10 ? 20 : 0)) }
        anchors[4].y += 5
        let kept = TimingCorrector.dropLocalOutliers(anchors, limit: 1)
        XCTAssertEqual(kept.count, 19)
        XCTAssertFalse(kept.contains { $0.line == 4 })
    }

    // MARK: Línea activa y caché

    func testActiveLine() {
        let items = lines(["a", "b", "c"], [10, 20, 30])
        XCTAssertNil(LyricsStore.activeLine(in: items, at: 9.9))
        XCTAssertEqual(LyricsStore.activeLine(in: items, at: 10), 0)
        XCTAssertEqual(LyricsStore.activeLine(in: items, at: 29.99), 1)
        XCTAssertEqual(LyricsStore.activeLine(in: items, at: 500), 2)
        XCTAssertNil(LyricsStore.activeLine(in: [], at: 5))
    }

    func testCacheKeepsOffsetApartFromLyrics() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("letras-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LyricsCache(directory: directory)
        let entry = LyricsCacheEntry(lyrics: SyncedLyrics(lines: lines(["a"], [1]), source: .lrclibRaw, quality: nil))
        cache.save(entry, hash: "abc")
        cache.setOffset(-0.5, hash: "abc")
        XCTAssertEqual(cache.load("abc")?.lyrics, entry.lyrics)
        // Reprocesar (borrar y volver a guardar) no pierde el ajuste manual.
        cache.remove("abc")
        XCTAssertNil(cache.load("abc"))
        XCTAssertEqual(LyricsCache(directory: directory).offset("abc"), -0.5)
    }

    func testCacheReprocessingRules() {
        let raw = SyncedLyrics(lines: lines(["a"], [1]), source: .lrclibRaw, quality: nil)
        let corrected = SyncedLyrics(lines: lines(["a"], [1]), source: .lrclibCorrected, quality: nil)
        XCTAssertTrue(LyricsEngine.needsWork(LyricsCacheEntry(lyrics: raw), autoCorrect: true))
        XCTAssertFalse(LyricsEngine.needsWork(LyricsCacheEntry(lyrics: raw), autoCorrect: false))
        XCTAssertFalse(LyricsEngine.needsWork(LyricsCacheEntry(lyrics: raw, correctionAttempted: true), autoCorrect: true))
        XCTAssertFalse(LyricsEngine.needsWork(LyricsCacheEntry(lyrics: corrected, correctionAttempted: true), autoCorrect: true))
        XCTAssertFalse(LyricsEngine.needsWork(LyricsCacheEntry(instrumental: true), autoCorrect: true))
        XCTAssertTrue(LyricsEngine.needsWork(LyricsCacheEntry(lyrics: raw, needsLookup: true, correctionAttempted: true), autoCorrect: true))
        // Al cambiar el algoritmo solo se reprocesa lo que quedó peor que «corregida».
        XCTAssertTrue(LyricsEngine.needsWork(LyricsCacheEntry(pipelineVersion: 0, lyrics: raw, correctionAttempted: true), autoCorrect: true))
        XCTAssertFalse(LyricsEngine.needsWork(LyricsCacheEntry(pipelineVersion: 0, lyrics: corrected, correctionAttempted: true), autoCorrect: true))
    }

    func testAlignerOutputValidation() throws {
        typealias Response = ProcessAligner.Response
        let good = try JSONDecoder().decode(Response.self, from: Data(#"{"ok":true,"lines":[{"index":0,"start":1,"end":2,"words":[{"w":"a","s":1,"e":2,"p":0.9}]},{"index":1,"start":3,"end":4,"words":[{"w":"b","s":3,"e":4,"p":0.1}]}]}"#.utf8))
        let lines = try ProcessAligner.validate(good, lines: ["A", "B"], duration: 10)
        XCTAssertEqual(lines.map(\.start), [1, 3])
        XCTAssertEqual(lines[1].confidence, 0.3)
        let unordered = try JSONDecoder().decode(Response.self, from: Data(#"{"ok":true,"lines":[{"index":0,"start":5,"end":6},{"index":1,"start":3,"end":4}]}"#.utf8))
        XCTAssertThrowsError(try ProcessAligner.validate(unordered, lines: ["A", "B"], duration: 10))
    }

    func testLongTracksAreSplitIntoWindows() {
        XCTAssertEqual(WhisperTranscriber.windows(duration: 240).count, 1)
        let windows = WhisperTranscriber.windows(duration: 20 * 60)
        XCTAssertEqual(windows.count, 5)
        XCTAssertEqual(windows[1].start, 290, accuracy: 0.001)
        XCTAssertEqual(windows.last?.end ?? 0, 1200, accuracy: 0.001)
    }

    // MARK: - Letra en el deck

    func testDeckLineHidesDuringLongPauses() {
        let lines = [LyricLine(id: 0, start: 10, end: 12, text: "a", confidence: nil), LyricLine(id: 1, start: 30, end: nil, text: "b", confidence: nil)]
        XCTAssertNil(DeckLyricLine.visibleLine(lines, at: 9.9))
        XCTAssertEqual(DeckLyricLine.visibleLine(lines, at: 10), 0)
        XCTAssertEqual(DeckLyricLine.visibleLine(lines, at: 15.9), 0)
        XCTAssertNil(DeckLyricLine.visibleLine(lines, at: 16.1))
        XCTAssertEqual(DeckLyricLine.visibleLine(lines, at: 30), 1)
        XCTAssertNil(DeckLyricLine.visibleLine([], at: 5))
    }

    func testDeckLineProgress() {
        let lines = [LyricLine(id: 0, start: 10, end: 12, text: "a", confidence: nil), LyricLine(id: 1, start: 30, end: nil, text: "b", confidence: nil)]
        XCTAssertEqual(DeckLyricLine.progress(lines, 0, 9), 0)
        XCTAssertEqual(DeckLyricLine.progress(lines, 0, 11), 0.5, accuracy: 0.001)
        XCTAssertEqual(DeckLyricLine.progress(lines, 0, 20), 1)
        // La última, sin fin medido, dura 6 s.
        XCTAssertEqual(DeckLyricLine.progress(lines, 1, 33), 0.5, accuracy: 0.001)
    }
}
