import AVFoundation
import XCTest
@testable import Salsamania

/// Reglas de «Arrancar sin crossfade» y «Terminar sin crossfade». No usa `Mixer`: guardaría su cola en las preferencias de la app.
final class CrossfadeTests: XCTestCase {
    private func song(_ id: Int64, endsClean: Bool = false) -> Song {
        Song(id: id, ytid: "y\(id)", folder: "m1", name: "Canción \(id)", duration: 200, start: nil, end: nil, speed: 0, durationOriginal: "",
             createdAt: Date(timeIntervalSince1970: 0), playCount: 0, cantante: nil, compositor: nil, note: nil, coverZoom: 0,
             noCrossfade: endsClean, artists: [], tags: [])
    }

    func testEitherSongCanCancelTheCrossfade() {
        let engine = AVAudioEngine()
        let settings = AppSettings()
        let deck = Deck(name: "A", engine: engine, output: engine.mainMixerNode, settings: settings)
        var nextStartsClean = false
        deck.nextStartsWithoutCrossfade = { nextStartsClean }

        deck.load(song(1))
        XCTAssertFalse(deck.endsWithoutCrossfade)
        XCTAssertEqual(deck.crossfadeLength, settings.crossfaderTime)

        // La que entra está marcada: la que suena llega a su final.
        nextStartsClean = true
        XCTAssertTrue(deck.endsWithoutCrossfade)
        XCTAssertEqual(deck.crossfadeLength, 0)

        // La que sale está marcada: da igual la siguiente.
        nextStartsClean = false
        deck.load(song(2, endsClean: true))
        XCTAssertEqual(deck.crossfadeLength, 0)
    }
}
