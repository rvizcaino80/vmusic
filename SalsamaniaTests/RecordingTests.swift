import XCTest
@testable import Salsamania

final class RecordingTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    func testWindowIsTheLargestExact16by9ThatFits() {
        // 13", 14" y 16", una pantalla externa y una vertical.
        for area in [CGSize(width: 1440, height: 875), .init(width: 1512, height: 944), .init(width: 1728, height: 1079), .init(width: 2560, height: 1415), .init(width: 1440, height: 2535)] {
            guard let size = RecordingLogic.contentSize(available: area, titleBar: 32) else { return XCTFail("\(area)") }
            XCTAssertEqual(size.width * 9, size.height * 16)
            XCTAssertLessThanOrEqual(size.width, area.width)
            XCTAssertLessThanOrEqual(size.height + 32, area.height)
            XCTAssertTrue(size.width + 16 > area.width || size.height + 9 + 32 > area.height, "Cabía una mayor en \(area)")
        }
    }

    func testTooSmallScreenIsRejected() {
        XCTAssertNil(RecordingLogic.contentSize(available: CGSize(width: 1024, height: 640), titleBar: 32))
        XCTAssertNil(RecordingLogic.contentSize(available: CGSize(width: 1920, height: 700), titleBar: 32))
    }

    func testWindowFrameStaysInsideTheArea() {
        let area = CGRect(x: -1512, y: 80, width: 1512, height: 850)
        let size = RecordingLogic.contentSize(available: area.size, titleBar: 32)!
        let frame = RecordingLogic.windowFrame(content: size, titleBar: 32, in: area)
        XCTAssertTrue(area.contains(frame))
        XCTAssertEqual(frame.height, size.height + 32)
        XCTAssertEqual(frame.maxY, area.maxY)
    }

    func testRecordingStartsWithTheRightDeck() {
        // Sonando una; en plena mezcla, la que entra; solo la última bajando.
        XCTAssertEqual(Mixer.deckToRewind([.ready, .playing], last: 0), 1)
        XCTAssertEqual(Mixer.deckToRewind([.fading, .playing], last: 1), 1)
        XCTAssertEqual(Mixer.deckToRewind([.playing, .fading], last: 0), 0)
        XCTAssertEqual(Mixer.deckToRewind([.fading, .loading], last: 0), 0)
        // En pausa o sin empezar: la misma que arrancaría con Reproducir.
        XCTAssertEqual(Mixer.deckToRewind([.ready, .paused], last: 1), 1)
        XCTAssertEqual(Mixer.deckToRewind([.ready, .ready], last: nil), 0)
        XCTAssertEqual(Mixer.deckToRewind([.ready, .empty], last: 1), 0)
        XCTAssertNil(Mixer.deckToRewind([.empty, .loading], last: 0))
    }

    func testDefaultName() {
        let date = Date(timeIntervalSince1970: 1_798_752_600)
        XCTAssertEqual(RecordingLogic.defaultName(session: "", date: date, timeZone: utc), "Salsamanía 2026-12-31 21.30")
        XCTAssertEqual(RecordingLogic.defaultName(session: "Fin de año", date: date, timeZone: utc), "Fin de año 2026-12-31 21.30")
    }

    func testFileNameIsCleanAndNeverOverwrites() {
        let folder = URL(fileURLWithPath: "/v")
        func name(_ text: String, taken: Set<String> = []) -> String {
            RecordingLogic.fileURL(folder: folder, name: text) { taken.contains($0.lastPathComponent) }.lastPathComponent
        }
        XCTAssertEqual(name("Fiesta 31/12: parte 1"), "Fiesta 31-12- parte 1.mp4")
        XCTAssertEqual(name("fiesta.mp4"), "fiesta.mp4")
        XCTAssertEqual(name("..oculto"), "oculto.mp4")
        XCTAssertEqual(name("  "), "Salsamanía.mp4")
        XCTAssertEqual(name("a", taken: ["a.mp4", "a 2.mp4"]), "a 3.mp4")
        XCTAssertLessThanOrEqual(name(String(repeating: "ñ", count: 400)).utf8.count, 255)
    }

    func testEndIsTheStopUnlessItWasAlreadyWritten() {
        XCTAssertEqual(RecordingLogic.end(stop: 60, written: 52, received: 61), 60)
        XCTAssertEqual(RecordingLogic.end(stop: 50, written: 52, received: 61), 52)
        XCTAssertEqual(RecordingLogic.end(stop: 70, written: 52, received: 61), 61)
    }

    func testFadeReachesSilenceAtTheEnd() {
        XCTAssertEqual(RecordingLogic.fadeGain(at: 10, end: 60, length: 3), 1)
        XCTAssertEqual(RecordingLogic.fadeGain(at: 57, end: 60, length: 3), 1)
        XCTAssertEqual(RecordingLogic.fadeGain(at: 58.5, end: 60, length: 3), 0.5, accuracy: 0.001)
        XCTAssertEqual(RecordingLogic.fadeGain(at: 60, end: 60, length: 3), 0)
        XCTAssertEqual(RecordingLogic.fadeGain(at: 61, end: 60, length: 3), 0)
    }

    func testMusicEndedOnlyWhenTheLastSongFinishedByItself() {
        XCTAssertTrue(RecordingLogic.musicEnded(sounding: false, decksEmpty: true, queueEmpty: true, sinceLastSongEnded: 1.5))
        // Todavía suena, hay otra cargada o en cola, se vació a mano, o hace rato que terminó.
        XCTAssertFalse(RecordingLogic.musicEnded(sounding: true, decksEmpty: true, queueEmpty: true, sinceLastSongEnded: 1.5))
        XCTAssertFalse(RecordingLogic.musicEnded(sounding: false, decksEmpty: false, queueEmpty: true, sinceLastSongEnded: 1.5))
        XCTAssertFalse(RecordingLogic.musicEnded(sounding: false, decksEmpty: true, queueEmpty: false, sinceLastSongEnded: 1.5))
        XCTAssertFalse(RecordingLogic.musicEnded(sounding: false, decksEmpty: true, queueEmpty: true, sinceLastSongEnded: nil))
        XCTAssertFalse(RecordingLogic.musicEnded(sounding: false, decksEmpty: true, queueEmpty: true, sinceLastSongEnded: 30))
    }

    func testSpaceAndClock() {
        // Unos 3,7 GB por hora.
        XCTAssertEqual(RecordingLogic.seconds(forBytes: 3_715_200_000), 3600, accuracy: 1)
        XCTAssertEqual(RecordingLogic.describe(space: RecordingLogic.minFreeToContinue), "0 min")
        XCTAssertEqual(RecordingLogic.describe(space: RecordingLogic.minFreeToContinue + 9_300_000_000), "2 h 30 min")
        XCTAssertEqual(RecordingLogic.clock(65), "1:05")
        XCTAssertEqual(RecordingLogic.clock(3753), "1:02:33")
    }
}
