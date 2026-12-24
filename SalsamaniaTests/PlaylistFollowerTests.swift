import XCTest
@testable import Salsamania

final class PlaylistFollowerTests: XCTestCase {
    private func plan(_ ids: [String], handled: Set<String> = [], attempts: [String: Int] = [:], states: [String: DownloadTask.State] = [:], library: Set<String> = []) -> PlaylistFollower.Plan {
        PlaylistFollower.plan(ids: ids, handled: handled, attempts: attempts, states: states) { library.contains($0) }
    }

    func testOnlyNewSongsStartInPlaylistOrder() {
        let result = plan(["a", "b", "c", "d"], handled: ["a"], library: ["c"])
        XCTAssertEqual(result.start, ["b", "d"])
        XCTAssertEqual(result.handled, ["a", "c"])
        XCTAssertEqual(result.retry, [])
    }

    /// Una canción borrada de la biblioteca después de descargarse no vuelve sola.
    func testDeletedSongDoesNotComeBack() {
        let first = plan(["a"], attempts: ["a": 1], states: ["a": .done])
        XCTAssertEqual(first.handled, ["a"])
        XCTAssertEqual(plan(["a"], handled: first.handled).start, [])
    }

    func testActiveDownloadsAreLeftAlone() {
        for state in [DownloadTask.State.queued, .downloading, .saving] {
            XCTAssertEqual(plan(["a"], attempts: ["a": 1], states: ["a": state]), PlaylistFollower.Plan())
        }
    }

    func testFailedDownloadsRetryAFewTimes() {
        XCTAssertEqual(plan(["a"], attempts: ["a": 1], states: ["a": .failed("x")]).retry, ["a"])
        let last = plan(["a"], attempts: ["a": PlaylistFollower.maxAttempts], states: ["a": .failed("x")])
        XCTAssertEqual(last, PlaylistFollower.Plan())
    }

    /// Quitar una descarga de la lista significa que no se quiere.
    func testDismissedDownloadIsNotRequestedAgain() {
        let result = plan(["a"], attempts: ["a": 1])
        XCTAssertEqual(result.start, [])
        XCTAssertEqual(result.handled, ["a"])
    }

    func testDescribe() {
        let known: (String) -> Bool = { $0 == "Héctor Lavoe" }
        func check(_ title: String, _ uploader: String, _ expected: String, _ artists: [String], line: UInt = #line) {
            let result = PlaylistFollower.describe(title: title, uploader: uploader, isKnown: known)
            XCTAssertEqual(result.title, expected, line: line)
            XCTAssertEqual(result.artists, artists, line: line)
        }
        check("Trampolín", "El Gran Combo de Puerto Rico", "Trampolín", ["El Gran Combo de Puerto Rico"])
        check("Aguanilé", "Héctor Lavoe - Topic", "Aguanilé", ["Héctor Lavoe"])
        check("Héctor Lavoe - El cantante (Video Oficial)", "Canal Salsa", "El cantante", ["Héctor Lavoe"])
        check("El cantante - Héctor Lavoe", "Canal Salsa", "El cantante", ["Héctor Lavoe"])
        check("Oscar D'León - Llorarás [Official Audio]", "Oscar D'León", "Llorarás", ["Oscar D'León"])
        // Sin saber cuál es el artista no se parte.
        check("Uno - Dos", "Canal Salsa", "Uno - Dos", ["Canal Salsa"])
        check("Lluvia (en vivo)", "", "Lluvia (en vivo)", ["Artista desconocido"])
    }

    func testStateSurvivesReopening() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("follow-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(PlaylistFollower(file: file).followed)
        let saved = FollowedPlaylist(listID: "PLx", title: "Para Salsamanía", tagIDs: [3], handled: ["a", "b"])
        try JSONEncoder().encode(saved).write(to: file)
        let reopened = PlaylistFollower(file: file)
        XCTAssertEqual(reopened.followed, saved)
        reopened.stop()
        XCTAssertNil(PlaylistFollower(file: file).followed)
    }

    /// Una revisión siempre dice qué encontró.
    func testSummary() {
        XCTAssertTrue(PlaylistFollower.summarize(total: 0, new: 0, retried: 0).contains("vacía"))
        XCTAssertEqual(PlaylistFollower.summarize(total: 1, new: 0, retried: 0), "No hay canciones nuevas en la playlist.")
        XCTAssertEqual(PlaylistFollower.summarize(total: 3, new: 1, retried: 0), "1 canción nueva: se está descargando.")
        XCTAssertEqual(PlaylistFollower.summarize(total: 5, new: 2, retried: 1), "2 canciones nuevas: se están descargando. Se reintenta 1 que había fallado.")
    }

    func testEntryStatus() {
        XCTAssertEqual(PlaylistFollower.status(inLibrary: true, task: .done, handled: true), .inLibrary)
        XCTAssertEqual(PlaylistFollower.status(inLibrary: false, task: .queued, handled: false), .waiting)
        XCTAssertEqual(PlaylistFollower.status(inLibrary: false, task: .saving, handled: false), .downloading)
        XCTAssertEqual(PlaylistFollower.status(inLibrary: false, task: .failed("x"), handled: false), .failed("x"))
        XCTAssertEqual(PlaylistFollower.status(inLibrary: false, task: nil, handled: true), .skipped)
        XCTAssertEqual(PlaylistFollower.status(inLibrary: false, task: nil, handled: false), .pending)
    }

    func testErrorsAreExplained() {
        XCTAssertTrue(PlaylistFollower.explain("ERROR: YouTube said: The playlist does not exist.").contains("No listada"))
        XCTAssertEqual(PlaylistFollower.explain("otro"), "otro")
    }
}
