import XCTest
@testable import Salsamania

final class DuplicatesTests: XCTestCase {
    private func song(_ id: Int64, _ name: String, _ artists: [String], seconds: Int = 200, ytid: String? = nil) -> Song {
        Song(id: id, ytid: ytid ?? "y\(id)", folder: "m1", name: name, duration: seconds, start: nil, end: nil, speed: 0, durationOriginal: "",
             createdAt: Date(timeIntervalSince1970: 0), playCount: 0, cantante: nil, compositor: nil, note: nil, coverZoom: 0,
             artists: artists.enumerated().map { Artist(id: id * 10 + Int64($0.offset), name: $0.element) }, tags: [])
    }

    func testSameTitleAndSharedArtist() {
        let songs = [song(1, "Cómo lo hacen", ["Frankie Ruiz"]), song(2, "Como lo hacen", ["Tommy Olivencia", "Frankie Ruiz"]),
                     song(3, "Llorarás", ["Oscar D'León"])]
        XCTAssertEqual(Duplicates.find(songs), [[1, 2]])
    }

    /// El título solo no basta, aunque duren lo mismo.
    func testDifferentArtistsAreNotDuplicates() {
        XCTAssertEqual(Duplicates.find([song(1, "La quiero a morir", ["Sergio Vargas"]), song(2, "La quiero a morir", ["D.L.G."])]), [])
    }

    func testTyposAndNotesInParentheses() {
        XCTAssertEqual(Duplicates.find([song(1, "Sabré olvidar", ["Joe Arroyo"]), song(2, "Sabre olvídarr (Video oficial)", ["Joe Arroyo"])]), [[1, 2]])
        XCTAssertEqual(Duplicates.find([song(1, "El virao", ["Los Cantantes"]), song(2, "El venao", ["Los Cantantes"])]), [])
    }

    func testVersionsAndPartsAreDifferent() {
        let songs = [song(1, "Anacaona", ["Fania"]), song(2, "Anacaona (live)", ["Fania"]), song(3, "Anacaona (en vivo)", ["Fania"]),
                     song(4, "Mosaico parte 1", ["Billo"]), song(5, "Mosaico parte 2", ["Billo"])]
        XCTAssertEqual(Duplicates.find(songs), [[2, 3]])
    }

    func testSameVideoAndMissingArtist() {
        XCTAssertEqual(Duplicates.find([song(1, "Una", ["A"], ytid: "x"), song(2, "Otra", ["B"], ytid: "x")]), [[1, 2]])
        XCTAssertEqual(Duplicates.find([song(1, "Gitana", [], seconds: 200), song(2, "Gitana", ["Willie Colón"], seconds: 202)]), [[1, 2]])
        XCTAssertEqual(Duplicates.find([song(1, "Gitana", [], seconds: 200), song(2, "Gitana", ["Willie Colón"], seconds: 400)]), [])
    }

    func testIgnoredPairs() {
        let songs = [song(1, "Gitana", ["Willie Colón"]), song(2, "Gitana", ["Willie Colón"])]
        XCTAssertEqual(Duplicates.find(songs, ignored: [Duplicates.pairKey(2, 1)]), [])
        // Una tercera sí vuelve a proponerse.
        XCTAssertEqual(Duplicates.find(songs + [song(3, "Gitana", ["Willie Colón"])], ignored: [Duplicates.pairKey(1, 2)]), [[1, 2, 3]])
    }

    /// Al quitar la repetida, la conservada hereda playlists, etiquetas, reproducciones e historial.
    func testMergeKeepsPlaylistsTagsAndPlays() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let db = try SQLiteDB(path: url.path)
        for sql in ["CREATE TABLE Songs (id INTEGER PRIMARY KEY, playCount INTEGER, updatedAt TEXT)",
                    "CREATE TABLE SongTags (songId INTEGER REFERENCES Songs(id) ON DELETE CASCADE, tagId INTEGER, createdAt TEXT, updatedAt TEXT, UNIQUE(songId, tagId))",
                    "CREATE TABLE PlaylistSongs (playlistId INTEGER, songId INTEGER REFERENCES Songs(id) ON DELETE CASCADE, \"order\" INTEGER, updatedAt TEXT)",
                    "CREATE TABLE PlayHistory (songId INTEGER REFERENCES Songs(id) ON DELETE CASCADE)",
                    "INSERT INTO Songs VALUES (1, 3, ''), (2, 2, '')",
                    "INSERT INTO SongTags VALUES (1, 10, '', ''), (2, 10, '', ''), (2, 20, '', ''), (2, \(Tag.recentID), '', '')",
                    "INSERT INTO PlaylistSongs VALUES (1, 2, 5, ''), (2, 1, 0, ''), (2, 2, 1, '')",
                    "INSERT INTO PlayHistory VALUES (2)"] { try db.execute(sql) }
        try SongCalendar.createTables(in: db)
        let calendar = SongCalendar(db: db)
        calendar.add([2], start: 1231, end: 1231)

        try Database.mergeSong(id: 2, into: 1, in: db)

        XCTAssertEqual(try db.query("SELECT id, playCount FROM Songs").map { [$0.int("id"), $0.int("playCount")] }, [[1, 5]])
        XCTAssertEqual(try db.query("SELECT tagId FROM SongTags WHERE songId = 1 ORDER BY tagId").compactMap { $0.int("tagId") }, [10, 20])
        XCTAssertEqual(try db.query("SELECT playlistId, songId, \"order\" FROM PlaylistSongs ORDER BY playlistId")
            .map { [$0.int("playlistId"), $0.int("songId"), $0.int("order")] }, [[1, 1, 5], [2, 1, 0]])
        XCTAssertEqual(try db.query("SELECT songId FROM PlayHistory").compactMap { $0.int("songId") }, [1])
        calendar.reload()
        XCTAssertEqual(calendar.rules.map(\.songIDs), [[1]])
    }
}
