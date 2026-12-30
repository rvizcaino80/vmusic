import XCTest
@testable import Salsamania

final class SessionTimelineTests: XCTestCase {
    /// Decks simulados: avanzan a 30 pasos por segundo, como los de verdad, e informan al registro.
    private struct Session {
        struct Deck { var song: Int64?; var position = 0.0; var rate = 1.0; var sounding = false }
        var decks = [Deck(), Deck()]
        private var steps = 0
        var time: Double { Double(steps) / 30 }
        var tracker = SessionTimeline.Tracker()
        /// Ruido de la lectura del reloj: la posición avanza por bloques de audio.
        var grain = 0.0

        mutating func play(_ deck: Int, _ song: Int64, at position: Double = 0, rate: Double = 1) {
            decks[deck] = Deck(song: song, position: position, rate: rate, sounding: true)
        }

        mutating func run(_ seconds: Double, each: ((inout Session) -> Void)? = nil) {
            for _ in 0..<Int((seconds * 30).rounded()) {
                observe()
                steps += 1
                for index in decks.indices where decks[index].sounding { decks[index].position += decks[index].rate / 30 }
                each?(&self)
            }
        }

        mutating func observe() {
            for (index, deck) in decks.enumerated() {
                let track = deck.song.map { SessionTimeline.Track(id: $0, title: "Canción \($0)", artists: "Artista \($0)", file: "/\($0).mp3") }
                let position = grain > 0 ? (deck.position / grain).rounded(.down) * grain : deck.position
                tracker.observe(deck: index, time: time, track: track, position: position, rate: deck.rate, sounding: deck.sounding)
            }
        }

        var timeline: SessionTimeline { tracker.timeline }
        func chapters() -> [String] { timeline.chapters(end: time).map { "\($0.time):\($0.song)" } }
    }

    private func lyrics(_ starts: [Double], length: Double? = 2, offset: Double = 0, source: LyricsSource = .lrclibCorrected) -> SessionTimeline.Lyrics? {
        let lines = starts.enumerated().map { index, start in LyricLine(id: index, start: start, end: length.map { start + $0 }, text: "línea \(Int(start))") }
        return SessionTimeline.Lyrics(SyncedLyrics(lines: lines, source: source), offset: offset)
    }

    private func cues(_ session: Session, _ lyrics: [Int64: SessionTimeline.Lyrics?], end: Double? = nil) -> [SessionTimeline.Cue] {
        session.timeline.cues(lyrics: lyrics.compactMapValues { $0 }, end: end ?? session.time)
    }

    private func assertStarts(_ cues: [SessionTimeline.Cue], _ expected: [Double], accuracy: Double = 0.05, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(cues.count, expected.count, "\(cues)", file: file, line: line)
        for (cue, time) in zip(cues, expected) { XCTAssertEqual(Double(cue.start) / 1000, time, accuracy: accuracy, cue.text, file: file, line: line) }
    }

    // MARK: Tiempos

    func testConstantSpeedNeedsOnlyTwoPoints() {
        var s = Session()
        s.play(0, 1, at: 10)
        s.run(300)
        XCTAssertEqual(s.timeline.spans.count, 1)
        XCTAssertEqual(s.timeline.spans[0].points.count, 2)
        assertStarts(cues(s, [1: lyrics([5, 20, 100])]), [10, 90])
    }

    func testSpeedChangesMoveTheLines() {
        var s = Session()
        s.play(0, 1)
        s.run(10)
        s.decks[0].rate = 1.25
        s.run(40)
        // La posición 35 suena en 10 + 25 / 1,25.
        XCTAssertEqual(s.timeline.spans.count, 1)
        assertStarts(cues(s, [1: lyrics([5, 35])]), [5, 30])
    }

    func testMatchedTempoReturningGradually() {
        var s = Session()
        s.grain = 512 / 44100
        s.play(0, 1, rate: 1.06)
        s.run(20)
        var expected = 0.0
        let from = s.time
        // Regreso lineal a la velocidad normal en 8 segundos.
        s.run(8) { $0.decks[0].rate = 1 + 0.06 * (1 - ($0.time - from) / 8) }
        s.decks[0].rate = 1
        expected = s.time + 60 - s.decks[0].position
        s.run(60)
        XCTAssertEqual(s.timeline.spans.count, 1)
        XCTAssertLessThan(s.timeline.spans[0].points.count, 40)
        assertStarts(cues(s, [1: lyrics([10.6, 60])]), [10, expected])
    }

    func testJumpsRepeatOrSkipLines() {
        var s = Session()
        s.play(0, 1)
        s.run(20)
        s.decks[0].position = 60
        s.run(10)
        s.decks[0].position = 5
        s.run(10)
        assertStarts(cues(s, [1: lyrics([10, 30, 62])]), [10, 22, 35])
        XCTAssertEqual(s.chapters(), ["0:1"])
    }

    func testPauseShiftsWhatFollowsAndHidesTheLine() {
        var s = Session()
        s.play(0, 1)
        s.run(11)
        s.decks[0].sounding = false
        s.run(30)
        s.decks[0].sounding = true
        s.run(20)
        let result = cues(s, [1: lyrics([10, 20])])
        // La línea en curso se corta en la pausa y termina después de reanudar.
        assertStarts(result, [10, 41, 50])
        XCTAssertEqual(Double(result[0].end) / 1000, 11, accuracy: 0.05)
        XCTAssertEqual(s.chapters(), ["0:1"])
    }

    func testStalledAudioKeepsTheClock() {
        var s = Session()
        s.play(0, 1)
        s.run(10)
        // El motor se queda parado 3 segundos sin que el deck se dé por pausado.
        s.run(3) { $0.decks[0].position = 10 }
        s.run(20)
        assertStarts(cues(s, [1: lyrics([5, 20])]), [5, 23], accuracy: 0.1)
    }

    // MARK: Mezcla

    private func mix() -> Session {
        var s = Session()
        s.play(0, 1)
        s.run(30)
        s.play(1, 2)
        s.run(8)
        s.decks[0] = .init()
        s.run(30)
        s.play(0, 3)
        s.run(8)
        s.decks[1] = .init()
        s.run(30)
        return s
    }

    func testMixStartsTheChapterWhenTheSongEnters() {
        XCTAssertEqual(mix().chapters(), ["0:1", "30:2", "68:3"])
    }

    func testMixChangesLyricsHalfway() {
        // La 1 canta en 31, 33 y 36; la 2, en 30,5, 34,5 y 37 del video.
        let result = cues(mix(), [1: lyrics([31, 32, 36], length: 1), 2: lyrics([0.5, 4.5, 7], length: 1)])
        XCTAssertEqual(result.map(\.song), [1, 1, 2, 2])
        assertStarts(result, [31, 32, 34.5, 37])
    }

    func testPauseDuringTheMixDoesNotAddChapters() {
        var s = Session()
        s.play(0, 1)
        s.run(30)
        s.play(1, 2)
        s.run(4)
        s.decks[0].sounding = false
        s.decks[1].sounding = false
        s.run(15)
        s.decks[0].sounding = true
        s.decks[1].sounding = true
        s.run(4)
        s.decks[0] = .init()
        s.run(30)
        XCTAssertEqual(s.chapters(), ["0:1", "30:2"])
    }

    func testCutAndSameSongAgain() {
        var s = Session()
        for song: Int64 in [1, 2, 1] {
            s.play(0, song)
            s.run(20)
            s.decks[0] = .init()
            s.run(1)
        }
        XCTAssertEqual(s.chapters(), ["0:1", "21:2", "42:1"])
    }

    // MARK: Capítulos

    func testShortStretchesJoinTheirNeighbour() {
        var s = Session()
        for (song, seconds) in [(1, 4.0), (2, 30), (3, 6), (2, 30), (4, 30), (5, 5)] as [(Int64, Double)] {
            s.play(0, song)
            s.run(seconds)
        }
        // La primera se une a la siguiente; la 3 queda dentro de la 2, que no se repite; la última, dentro de la 4.
        XCTAssertEqual(s.chapters(), ["0:2", "70:4"])
    }

    func testTrimmedEndRemovesWhatIsNotInTheVideo() {
        let s = mix()
        XCTAssertEqual(s.timeline.chapters(end: 72).map(\.song), [1, 2])
        XCTAssertEqual(s.timeline.chapters(end: 20).map(\.song), [1])
        let result = cues(s, [1: lyrics([5, 19, 25])], end: 20)
        XCTAssertEqual(result.map(\.end), [7000, 20000])
        XCTAssertTrue(s.timeline.chapters(end: 0.5).count == 1)
        XCTAssertEqual(SessionTimeline().chapters(end: 100), [])
    }

    func testChapterTextOverAnHour() {
        var s = Session()
        s.play(0, 1)
        s.run(3000)
        s.play(1, 2)
        s.decks[0] = .init()
        s.run(725)
        s.play(0, 3)
        s.decks[1] = .init()
        s.run(60)
        XCTAssertEqual(s.timeline.chapterText(s.timeline.chapters(end: s.time)),
                       "0:00 Canción 1 - Artista 1\n50:00 Canción 2 - Artista 2\n1:02:05 Canción 3 - Artista 3\n")
    }

    func testChapterNamesAreClean() {
        var tracker = SessionTimeline.Tracker()
        let track = SessionTimeline.Track(id: 1, title: "Tema <de>\nejemplo (live) [Official Video]", artists: "Orquesta  Inventada", file: "/a")
        for step in 0..<30 { tracker.observe(deck: 0, time: Double(step), track: track, position: Double(step), rate: 1, sounding: true) }
        XCTAssertEqual(tracker.timeline.chapterText(tracker.timeline.chapters(end: 29)), "0:00 Tema de ejemplo (live) - Orquesta Inventada\n")
        XCTAssertEqual(Metadata.cleanTitle("Ejemplo (Video Oficial)"), "Ejemplo")
        XCTAssertEqual(Metadata.cleanTitle("Ejemplo (remix)"), "Ejemplo (remix)")
    }

    // MARK: Letras

    func testManualOffsetAndApproximateLyrics() {
        var s = Session()
        s.play(0, 1, rate: 2)
        s.run(30)
        assertStarts(cues(s, [1: lyrics([10], offset: 4)]), [7])
        XCTAssertNil(lyrics([10], source: .lrclibRaw))
        XCTAssertNotNil(lyrics([10], offset: 0.5, source: .lrclibRaw))
        XCTAssertNotNil(lyrics([10], source: .whisperOnly))
        XCTAssertNil(SessionTimeline.Lyrics(nil, offset: 1))
    }

    func testLongInstrumentalDoesNotKeepTheLine() {
        var s = Session()
        s.play(0, 1)
        s.run(120)
        let known = cues(s, [1: lyrics([10, 80], length: 60)]), unknown = cues(s, [1: lyrics([10, 80], length: nil)])
        XCTAssertEqual(Double(known[0].end) / 1000, 20, accuracy: 0.05)
        XCTAssertLessThan(unknown[0].end, 14_000)
    }

    func testSRTIsValid() {
        var s = Session()
        s.grain = 1024 / 44100
        for song: Int64 in 1...12 {
            let deck = Int(song) % 2
            s.play(deck, song, rate: song % 3 == 0 ? 1.08 : 0.95)
            s.run(6)
            s.decks[1 - deck] = .init()
            s.run(40)
            s.decks[deck].position = song % 2 == 0 ? 10 : 90
            s.run(40)
        }
        let result = cues(s, Dictionary(uniqueKeysWithValues: (1...12).map { ($0, lyrics(stride(from: 0.3, to: 200, by: 1.7).map { $0 }, length: 3)) }))
        XCTAssertGreaterThan(result.count, 300)
        for (a, b) in zip(result, result.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
        for cue in result { XCTAssertGreaterThanOrEqual(cue.end - cue.start, 500) }
        let text = SessionTimeline.srt([.init(start: 3_723_004, end: 3_725_050, text: "¡Azúcar!", song: 1), .init(start: 3_725_050, end: 3_726_000, text: "Ñ", song: 1)])
        XCTAssertEqual(text, "1\n01:02:03,004 --> 01:02:05,050\n¡Azúcar!\n\n2\n01:02:05,050 --> 01:02:06,000\nÑ\n\n")
    }

    // MARK: Archivos

    func testFilesNextToTheVideo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("Fiesta 21.30.mp4"), song = folder.appendingPathComponent("1.mp3")
        try Data("video".utf8).write(to: video)
        try Data("audio".utf8).write(to: song)
        let cache = LyricsCache(directory: folder.appendingPathComponent("letras"))
        var tracker = SessionTimeline.Tracker()
        for step in 0..<40 {
            tracker.observe(deck: 0, time: Double(step), track: .init(id: 1, title: "A", artists: "B", file: song.path), position: Double(step), rate: 1, sounding: true)
        }
        // Sin letra no hay .srt, y se dice.
        var result = await SessionExports.write(tracker.timeline, video: video, seconds: 39, cache: cache)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Fiesta 21.30 - capítulos.txt"), encoding: .utf8), "0:00 A - B\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Fiesta 21.30.srt").path))
        XCTAssertTrue(result.note.contains("al menos tres") && result.note.contains("Sin archivo de letras"))

        let hash = try XCTUnwrap(LyricsCache.fileHash(song))
        cache.save(LyricsCacheEntry(lyrics: SyncedLyrics(lines: [LyricLine(id: 0, start: 3, end: 5, text: "Hola")], source: .userImported)), hash: hash)
        result = await SessionExports.write(tracker.timeline, video: video, seconds: 39, cache: cache)
        XCTAssertEqual(try String(contentsOf: SessionExports.lyricsURL(video), encoding: .utf8), "1\n00:00:03,000 --> 00:00:05,000\nHola\n\n")
        XCTAssertEqual(result.withLyrics, 1)
        XCTAssertEqual(try Data(contentsOf: video), Data("video".utf8))

        // Un nombre ya usado por cualquiera de los tres archivos no se pisa.
        try FileManager.default.removeItem(at: video)
        XCTAssertEqual(RecordingLogic.fileURL(folder: folder, name: "Fiesta 21.30", exists: SessionExports.exists).lastPathComponent, "Fiesta 21.30 2.mp4")

        // La copia en disco vuelve igual.
        let data = try JSONEncoder().encode(tracker.timeline)
        XCTAssertEqual(try JSONDecoder().decode(SessionTimeline.self, from: data), tracker.timeline)

        // Si no se puede escribir, se avisa y no se rompe nada.
        let failed = await SessionExports.write(tracker.timeline, video: URL(fileURLWithPath: "/no/existe.mp4"), seconds: 39, cache: cache)
        XCTAssertNotNil(failed.failure)
    }
}
