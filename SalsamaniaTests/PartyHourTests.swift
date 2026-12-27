import AVFoundation
import XCTest
@testable import Salsamania

/// Decisiones de la Hora Loca. No usa `Mixer`: guardaría su cola en las preferencias de la app.
final class PartyHourTests: XCTestCase {
    private func song(_ id: Int64, bpm: Double? = nil, artist: Int64? = nil, duration: Int = 240) -> Song {
        Song(id: id, ytid: "y\(id)", folder: "m1", name: "Canción \(id)", duration: duration, start: nil, end: nil, speed: 0, durationOriginal: "",
             createdAt: Date(timeIntervalSince1970: 0), playCount: 0, cantante: nil, compositor: nil, note: nil, coverZoom: 0, bpm: bpm,
             artists: artist.map { [Artist(id: $0, name: "A\($0)")] } ?? [], tags: [])
    }

    /// 200 s flojos con un tramo fuerte de 100 a 160.
    private var peaks: [Float] { (0..<10_000).map { $0 >= 5_000 && $0 < 8_000 ? 0.9 : 0.3 } }

    func testTempoIsFoldedIntoOneRange() {
        XCTAssertEqual(PartyMix.tempo(180), 90)
        XCTAssertEqual(PartyMix.tempo(70), 140)
        XCTAssertEqual(PartyMix.tempo(128), 128)
        XCTAssertNil(PartyMix.tempo(nil))
        XCTAssertNil(PartyMix.tempo(0))
    }

    func testChooseFillsTheTimeWithoutRepeatingAndRisesInTempo() {
        let songs = (1...100).map { song(Int64($0), bpm: 80 + Double($0 % 70)) }
        let options = PartyMix.Options(minutes: 30, clipSeconds: 75, fade: 3)
        let chosen = PartyMix.choose(from: songs, played: [], options: options)
        XCTAssertEqual(chosen.count, 25) // 25 × 72 s = 30 min
        XCTAssertEqual(Set(chosen.map(\.id)).count, 25)
        let tempos = chosen.compactMap(\.bpm)
        XCTAssertEqual(tempos, tempos.sorted())
        // Salen de las 50 más rápidas.
        let limit = songs.compactMap(\.bpm).sorted(by: >)[49]
        XCTAssertTrue(tempos.allSatisfy { $0 >= limit })
    }

    func testPlayedSongsOnlyFillTheGap() {
        let songs = (1...10).map { song(Int64($0), bpm: 120) }
        let options = PartyMix.Options(minutes: 10, clipSeconds: 63, fade: 3) // 10 canciones de 60 s
        XCTAssertEqual(PartyMix.choose(from: songs, played: [1, 2], options: options).count, 10)
        let short = PartyMix.Options(minutes: 8, clipSeconds: 63, fade: 3)
        XCTAssertFalse(PartyMix.choose(from: songs, played: [1, 2], options: short).contains { $0.id <= 2 })
    }

    func testArrangeSeparatesArtists() {
        let result = PartyMix.arrange([song(1, bpm: 100, artist: 1), song(2, bpm: 101, artist: 1), song(3, bpm: 102, artist: 2)])
        XCTAssertEqual(result.map(\.id), [1, 3, 2])
    }

    func testSuggestFindsTheLoudPart() throws {
        let clip = try XCTUnwrap(PartyMix.suggest(peaks: peaks, length: 60))
        XCTAssertEqual(clip.start, 100, accuracy: 0.1)
        XCTAssertEqual(clip.length, 60, accuracy: 0.001)
    }

    func testSuggestRespectsMarksAndShortSongs() throws {
        let marked = try XCTUnwrap(PartyMix.suggest(peaks: peaks, from: 10, to: 90, length: 60))
        XCTAssertGreaterThanOrEqual(marked.start, 10)
        XCTAssertLessThanOrEqual(marked.end, 90)
        XCTAssertEqual(PartyMix.suggest(peaks: peaks, from: 10, to: 50, length: 60), SongClip(start: 10, end: 50))
        XCTAssertNil(PartyMix.suggest(peaks: [], length: 60))
    }

    func testManualClipWins() {
        var manual = song(1)
        manual.partyStart = 20
        manual.partyEnd = 70
        XCTAssertEqual(PartyMix.clip(for: manual, peaks: peaks, seconds: 60), SongClip(start: 20, end: 70))
        // Uno que ya no cabe en el audio se ignora.
        manual.partyStart = 195
        manual.partyEnd = 230
        XCTAssertEqual(PartyMix.clip(for: manual, peaks: peaks, seconds: 60)?.start ?? 0, 100, accuracy: 0.1)
    }

    func testClipSurvivesSaving() {
        XCTAssertEqual(SongClip(saved: SongClip(start: 5, end: 65, fade: 3).saved), SongClip(start: 5, end: 65, fade: 3))
        XCTAssertEqual(SongClip(saved: SongClip(start: 5, end: 65).saved), SongClip(start: 5, end: 65))
        XCTAssertNil(SongClip(saved: [65, 5]))
    }

    func testDeckPlaysOnlyTheClipWithItsOwnFade() throws {
        let engine = AVAudioEngine()
        let settings = AppSettings()
        let deck = Deck(name: "A", engine: engine, output: engine.mainMixerNode, settings: settings)
        var marked = song(1)
        marked.noCrossfade = true
        deck.load(marked, clip: SongClip(start: 20, end: 50, fade: 2))
        XCTAssertEqual(deck.crossfadeLength, 2)
        XCTAssertFalse(deck.endsWithoutCrossfade)
        // Sin mezcla propia usa la de Ajustes.
        deck.load(song(2), clip: SongClip(start: 20, end: 50))
        XCTAssertEqual(deck.crossfadeLength, settings.crossfaderTime)
        // Una carga normal no hereda el fragmento anterior.
        deck.load(song(3))
        XCTAssertNil(deck.clip)
    }
}
