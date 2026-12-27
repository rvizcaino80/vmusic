import Foundation
import SQLite3

/// Acceso a datos. Todas las llamadas se hacen desde el hilo principal.
final class Database {
    let db: SQLiteDB
    private(set) var importedLegacy = false

    init() throws {
        let fm = FileManager.default
        let isNew = !fm.fileExists(atPath: Paths.database.path)
        if isNew { importedLegacy = try Database.importLegacyCopy() }
        db = try SQLiteDB(path: Paths.database.path)
        try createSchema()
        try migrate()
    }

    // MARK: - Importación desde la app Electron

    /// Copia consistente de la base de datos y portadas de la app Electron. No modifica el origen.
    /// Si la copia falla, se lanza el error en vez de crear una biblioteca vacía: así se reintenta al volver a abrir.
    private static func importLegacyCopy() throws -> Bool {
        let fm = FileManager.default
        let legacyDB = Paths.legacyAppSupport.appendingPathComponent("vmusic.sqlite")
        guard fm.fileExists(atPath: legacyDB.path) else { return false }
        do {
            let source = try SQLiteDBReadOnly(path: legacyDB.path)
            try source.vacuum(into: Paths.database.path)
        } catch {
            NSLog("Importación: VACUUM INTO falló (\(error.localizedDescription)); se copia el archivo")
            try? fm.removeItem(at: Paths.database)
            do {
                try fm.copyItem(at: legacyDB, to: Paths.database)
            } catch {
                try? fm.removeItem(at: Paths.database)
                throw DBError(message: "No se pudo importar la biblioteca de la app anterior: \(error.localizedDescription)")
            }
        }
        let legacyCovers = Paths.legacyAppSupport.appendingPathComponent("covers")
        if let files = try? fm.contentsOfDirectory(at: legacyCovers, includingPropertiesForKeys: nil) {
            for file in files {
                let dest = Paths.covers.appendingPathComponent(file.lastPathComponent)
                if !fm.fileExists(atPath: dest.path) { try? fm.copyItem(at: file, to: dest) }
            }
        }
        return true
    }

    // MARK: - Esquema

    private func createSchema() throws {
        let now = "DATETIME NOT NULL"
        try db.execute("""
            CREATE TABLE IF NOT EXISTS Songs (
              id INTEGER PRIMARY KEY AUTOINCREMENT, ytid VARCHAR(255), folder VARCHAR(255), name VARCHAR(255),
              duration INTEGER, start INTEGER, end INTEGER, speed INTEGER DEFAULT 0, duration_original VARCHAR(255),
              createdAt \(now), updatedAt \(now), playCount INTEGER NOT NULL DEFAULT 0,
              cantante VARCHAR(255), compositor VARCHAR(255))
            """)
        try db.execute("CREATE TABLE IF NOT EXISTS Artists (id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR(255), createdAt \(now), updatedAt \(now))")
        try db.execute("CREATE TABLE IF NOT EXISTS Tags (id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR(50) NOT NULL UNIQUE, createdAt \(now), updatedAt \(now))")
        try db.execute("""
            CREATE TABLE IF NOT EXISTS SongTags (id INTEGER PRIMARY KEY AUTOINCREMENT,
              songId INTEGER REFERENCES Songs(id) ON DELETE CASCADE, tagId INTEGER REFERENCES Tags(id) ON DELETE CASCADE,
              createdAt \(now), updatedAt \(now))
            """)
        try db.execute("CREATE UNIQUE INDEX IF NOT EXISTS song_tag_index ON SongTags (songId, tagId)")
        try db.execute("""
            CREATE TABLE IF NOT EXISTS ArtistSong (id INTEGER PRIMARY KEY AUTOINCREMENT,
              songId INTEGER REFERENCES Songs(id) ON DELETE CASCADE, artistId INTEGER REFERENCES Artists(id) ON DELETE CASCADE,
              createdAt \(now), updatedAt \(now))
            """)
        try db.execute("CREATE UNIQUE INDEX IF NOT EXISTS artist_song_index ON ArtistSong (artistId, songId)")
        try db.execute("CREATE TABLE IF NOT EXISTS Playlists (id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR(255) NOT NULL UNIQUE, createdAt \(now), updatedAt \(now))")
        try db.execute("""
            CREATE TABLE IF NOT EXISTS PlaylistSongs (id INTEGER PRIMARY KEY AUTOINCREMENT,
              playlistId INTEGER NOT NULL REFERENCES Playlists(id) ON DELETE CASCADE,
              songId INTEGER NOT NULL REFERENCES Songs(id) ON DELETE CASCADE,
              "order" INTEGER NOT NULL, createdAt \(now), updatedAt \(now))
            """)
        try db.execute("CREATE INDEX IF NOT EXISTS playlist_song_order_index ON PlaylistSongs (playlistId, \"order\")")
        try db.execute("""
            CREATE TABLE IF NOT EXISTS PlayHistory (id INTEGER PRIMARY KEY AUTOINCREMENT,
              songId INTEGER NOT NULL REFERENCES Songs(id) ON DELETE CASCADE, playedAt \(now))
            """)
    }

    private func migrate() throws {
        let columns = Set(try db.query("PRAGMA table_info(Songs)").compactMap { $0.string("name") })
        if !columns.contains("playCount") { try db.execute("ALTER TABLE Songs ADD COLUMN playCount INTEGER NOT NULL DEFAULT 0") }
        if !columns.contains("cantante") { try db.execute("ALTER TABLE Songs ADD COLUMN cantante VARCHAR(255)") }
        if !columns.contains("compositor") { try db.execute("ALTER TABLE Songs ADD COLUMN compositor VARCHAR(255)") }
        if !columns.contains("note") { try db.execute("ALTER TABLE Songs ADD COLUMN note TEXT") }
        if !columns.contains("coverZoom") { try db.execute("ALTER TABLE Songs ADD COLUMN coverZoom REAL NOT NULL DEFAULT 0") }
        if !columns.contains("bpm") { try db.execute("ALTER TABLE Songs ADD COLUMN bpm REAL") }
        if !columns.contains("musicalKey") { try db.execute("ALTER TABLE Songs ADD COLUMN musicalKey TEXT") }
        if !columns.contains("noCrossfade") { try db.execute("ALTER TABLE Songs ADD COLUMN noCrossfade INTEGER NOT NULL DEFAULT 0") }
        if !columns.contains("noCrossfadeIn") { try db.execute("ALTER TABLE Songs ADD COLUMN noCrossfadeIn INTEGER NOT NULL DEFAULT 0") }
        if !columns.contains("bpmManual") { try db.execute("ALTER TABLE Songs ADD COLUMN bpmManual INTEGER NOT NULL DEFAULT 0") }
        if !columns.contains("loudness") { try db.execute("ALTER TABLE Songs ADD COLUMN loudness REAL") }
        if !columns.contains("partyStart") { try db.execute("ALTER TABLE Songs ADD COLUMN partyStart REAL") }
        if !columns.contains("partyEnd") { try db.execute("ALTER TABLE Songs ADD COLUMN partyEnd REAL") }
    }

    // MARK: - Carga

    func loadSongs() throws -> [Song] {
        let artistLinks = try db.query("SELECT l.songId, a.id, a.name FROM ArtistSong l JOIN Artists a ON a.id = l.artistId ORDER BY l.id")
        var artistsBySong: [Int64: [Artist]] = [:]
        for r in artistLinks {
            guard let sid = r.int("songId"), let id = r.int("id") else { continue }
            artistsBySong[sid, default: []].append(Artist(id: id, name: r.string("name") ?? ""))
        }
        let tagLinks = try db.query("SELECT l.songId, t.id, t.name FROM SongTags l JOIN Tags t ON t.id = l.tagId ORDER BY l.createdAt, l.id")
        var tagsBySong: [Int64: [Tag]] = [:]
        for r in tagLinks {
            guard let sid = r.int("songId"), let id = r.int("id") else { continue }
            tagsBySong[sid, default: []].append(Tag(id: id, name: r.string("name") ?? ""))
        }
        return try db.query("SELECT * FROM Songs ORDER BY name COLLATE NOCASE").compactMap { r in
            guard let id = r.int("id") else { return nil }
            let start = r.double("start")
            let end = r.double("end")
            return Song(
                id: id, ytid: r.string("ytid") ?? "", folder: r.string("folder") ?? "", name: r.string("name") ?? "",
                duration: Int(r.int("duration") ?? 0),
                start: (start ?? 0) > 0 ? start : nil, end: (end ?? 0) > 0 ? end : nil,
                speed: Int(r.int("speed") ?? 0), durationOriginal: r.string("duration_original") ?? "",
                createdAt: SQLDate.date(r.string("createdAt")), playCount: Int(r.int("playCount") ?? 0),
                cantante: r.string("cantante")?.nilIfEmpty, compositor: r.string("compositor")?.nilIfEmpty,
                note: r.string("note"), coverZoom: r.double("coverZoom") ?? 0,
                bpm: r.double("bpm").flatMap { $0 > 0 ? $0 : nil }, musicalKey: r.string("musicalKey")?.nilIfEmpty,
                noCrossfade: (r.int("noCrossfade") ?? 0) != 0, noCrossfadeIn: (r.int("noCrossfadeIn") ?? 0) != 0,
                bpmManual: (r.int("bpmManual") ?? 0) != 0,
                loudness: r.double("loudness"), partyStart: r.double("partyStart"), partyEnd: r.double("partyEnd"),
                artists: artistsBySong[id] ?? [], tags: tagsBySong[id] ?? [])
        }
    }

    func loadArtists() throws -> [Artist] {
        try db.query("""
            SELECT a.id, a.name, (SELECT COUNT(*) FROM ArtistSong l WHERE l.artistId = a.id) AS n
            FROM Artists a ORDER BY a.name COLLATE NOCASE
            """).compactMap { r in
            guard let id = r.int("id") else { return nil }
            return Artist(id: id, name: r.string("name") ?? "", songCount: Int(r.int("n") ?? 0))
        }
    }

    func loadTags() throws -> [Tag] {
        try db.query("SELECT id, name FROM Tags ORDER BY name COLLATE NOCASE").compactMap { r in
            guard let id = r.int("id") else { return nil }
            return Tag(id: id, name: r.string("name") ?? "")
        }
    }

    // MARK: - Etiqueta "agregado-reciente"

    func refreshRecentTag(hours: Int) throws {
        let now = SQLDate.string()
        try db.transaction {
            try db.execute("INSERT OR IGNORE INTO Tags (id, name, createdAt, updatedAt) VALUES (?, 'agregado-reciente', ?, ?)", [Tag.recentID, now, now])
            try db.execute("DELETE FROM SongTags WHERE tagId = ?", [Tag.recentID])
            let cutoff = SQLDate.string(Date().addingTimeInterval(-Double(hours) * 3600))
            try db.execute("""
                INSERT INTO SongTags (songId, tagId, createdAt, updatedAt)
                SELECT id, ?, ?, ? FROM Songs WHERE createdAt >= ?
                """, [Tag.recentID, now, now, cutoff])
        }
    }

    // MARK: - Artistas y etiquetas

    @discardableResult
    func createArtist(name: String) throws -> Artist {
        let name = name.trimmed
        guard !name.isEmpty else { throw DBError(message: "El nombre del artista está vacío") }
        if try !db.query("SELECT id FROM Artists WHERE name = ? COLLATE NOCASE", [name]).isEmpty {
            throw DBError(message: "Ya existe un artista con ese nombre")
        }
        let now = SQLDate.string()
        try db.execute("INSERT INTO Artists (name, createdAt, updatedAt) VALUES (?, ?, ?)", [name, now, now])
        return Artist(id: db.lastInsertRowID, name: name)
    }

    func renameArtist(id: Int64, name: String) throws {
        let name = name.trimmed
        guard !name.isEmpty else { throw DBError(message: "El nombre del artista está vacío") }
        if try !db.query("SELECT id FROM Artists WHERE name = ? COLLATE NOCASE AND id != ?", [name, id]).isEmpty {
            throw DBError(message: "Ya existe un artista con ese nombre")
        }
        try db.execute("UPDATE Artists SET name = ?, updatedAt = ? WHERE id = ?", [name, SQLDate.string(), id])
    }

    func deleteArtist(id: Int64) throws {
        if let n = try db.query("SELECT COUNT(*) AS n FROM ArtistSong WHERE artistId = ?", [id]).first?.int("n"), n > 0 {
            throw DBError(message: "El artista tiene canciones y no se puede eliminar")
        }
        try db.execute("DELETE FROM Artists WHERE id = ?", [id])
    }

    static func slug(_ name: String) -> String {
        let folded = name.trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let mapped = folded.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return String(mapped).split(separator: "-").joined(separator: "-")
    }

    @discardableResult
    func createTag(name: String) throws -> Tag {
        let name = Database.slug(name)
        guard !name.isEmpty else { throw DBError(message: "El nombre de la etiqueta está vacío") }
        if let existing = try db.query("SELECT id FROM Tags WHERE name = ?", [name]).first?.int("id") {
            throw DBError(message: "Ya existe la etiqueta (\(existing))")
        }
        let now = SQLDate.string()
        // Las etiquetas reales empiezan en 9999 para no chocar con la automática (9998).
        let next = max(9999, (try db.query("SELECT MAX(id) AS m FROM Tags").first?.int("m") ?? 0) + 1)
        try db.execute("INSERT INTO Tags (id, name, createdAt, updatedAt) VALUES (?, ?, ?, ?)", [next, name, now, now])
        return Tag(id: next, name: name)
    }

    /// Elimina una etiqueta que no tiene canciones.
    func deleteTag(id: Int64) throws {
        if let n = try db.query("SELECT COUNT(*) AS n FROM SongTags WHERE tagId = ?", [id]).first?.int("n"), n > 0 {
            throw DBError(message: "La etiqueta tiene canciones y no se puede eliminar")
        }
        try db.execute("DELETE FROM Tags WHERE id = ?", [id])
    }

    func renameTag(id: Int64, name: String) throws {
        let name = Database.slug(name)
        guard !name.isEmpty else { throw DBError(message: "El nombre de la etiqueta está vacío") }
        if try !db.query("SELECT id FROM Tags WHERE name = ? AND id != ?", [name, id]).isEmpty {
            throw DBError(message: "Ya existe una etiqueta con ese nombre")
        }
        try db.execute("UPDATE Tags SET name = ?, updatedAt = ? WHERE id = ?", [name, SQLDate.string(), id])
    }

    // MARK: - Canciones

    func songExists(ytid: String) throws -> Bool {
        try !db.query("SELECT id FROM Songs WHERE ytid = ?", [ytid]).isEmpty
    }

    private func setLinks(songID: Int64, artistIDs: [Int64], tagIDs: [Int64]) throws {
        let now = SQLDate.string()
        try db.execute("DELETE FROM ArtistSong WHERE songId = ?", [songID])
        var seen = Set<Int64>()
        for a in artistIDs where seen.insert(a).inserted {
            try db.execute("INSERT INTO ArtistSong (songId, artistId, createdAt, updatedAt) VALUES (?, ?, ?, ?)", [songID, a, now, now])
        }
        // Se conserva la etiqueta automática si la tenía.
        try db.execute("DELETE FROM SongTags WHERE songId = ? AND tagId != ?", [songID, Tag.recentID])
        seen = []
        for t in tagIDs where t != Tag.recentID && seen.insert(t).inserted {
            try db.execute("INSERT INTO SongTags (songId, tagId, createdAt, updatedAt) VALUES (?, ?, ?, ?)", [songID, t, now, now])
        }
    }

    func updateSong(id: Int64, name: String, cantante: String?, compositor: String?, note: String?, artistIDs: [Int64], tagIDs: [Int64]) throws {
        try db.transaction {
            try db.execute("UPDATE Songs SET name = ?, cantante = ?, compositor = ?, note = ?, updatedAt = ? WHERE id = ?",
                           [String(name.trimmed.prefix(255)), cantante?.nilIfEmpty.map { String($0.prefix(255)) },
                            compositor?.nilIfEmpty.map { String($0.prefix(255)) }, note?.nilIfEmpty, SQLDate.string(), id])
            try setLinks(songID: id, artistIDs: artistIDs, tagIDs: tagIDs)
        }
    }

    @discardableResult
    func insertSong(ytid: String, folder: String, name: String, duration: Int, cantante: String?, compositor: String?,
                    note: String?, artistIDs: [Int64], tagIDs: [Int64]) throws -> Int64 {
        var newID: Int64 = 0
        try db.transaction {
            let now = SQLDate.string()
            try db.execute("""
                INSERT INTO Songs (ytid, folder, name, duration, duration_original, speed, playCount, cantante, compositor, note, createdAt, updatedAt)
                VALUES (?, ?, ?, ?, ?, 0, 0, ?, ?, ?, ?, ?)
                """, [ytid, folder, String(name.trimmed.prefix(255)), duration, Song.format(seconds: Double(duration)),
                      cantante?.nilIfEmpty, compositor?.nilIfEmpty, note?.nilIfEmpty, now, now])
            newID = db.lastInsertRowID
            try setLinks(songID: newID, artistIDs: artistIDs, tagIDs: tagIDs)
        }
        return newID
    }

    /// Cambia el origen del audio de una canción (nuevo identificador de vídeo y duración), con las marcas
    /// ya ajustadas a ese audio. Lo demás (nombre, artistas, etiquetas, reproducciones) no cambia.
    /// La sonoridad se borra: es otro audio y hay que volver a medirlo.
    func replaceSource(id: Int64, ytid: String, duration: Int, start: Double?, end: Double?) throws {
        try db.execute("UPDATE Songs SET ytid = ?, duration = ?, duration_original = ?, start = ?, end = ?, loudness = NULL, partyStart = NULL, partyEnd = NULL, updatedAt = ? WHERE id = ?",
                       [ytid, duration, Song.format(seconds: Double(duration)), start, end, SQLDate.string(), id])
    }

    func updateMarkers(id: Int64, start: Double?, end: Double?) throws {
        try db.execute("UPDATE Songs SET start = ?, end = ?, updatedAt = ? WHERE id = ?", [start, end, SQLDate.string(), id])
    }

    /// Fragmento de Hora Loca puesto a mano; nil para que lo vuelva a proponer la app.
    func savePartyClip(id: Int64, start: Double?, end: Double?) throws {
        try db.execute("UPDATE Songs SET partyStart = ?, partyEnd = ? WHERE id = ?", [start, end, id])
    }

    func saveSpeed(id: Int64, speed: Int) throws {
        try db.execute("UPDATE Songs SET speed = ? WHERE id = ?", [speed, id])
    }

    func renameSong(id: Int64, name: String) throws {
        try db.execute("UPDATE Songs SET name = ?, updatedAt = ? WHERE id = ?", [String(name.trimmed.prefix(255)), SQLDate.string(), id])
    }

    func setNoCrossfade(id: Int64, value: Bool) throws {
        try db.execute("UPDATE Songs SET noCrossfade = ? WHERE id = ?", [value ? 1 : 0, id])
    }

    func setNoCrossfadeIn(id: Int64, value: Bool) throws {
        try db.execute("UPDATE Songs SET noCrossfadeIn = ? WHERE id = ?", [value ? 1 : 0, id])
    }

    func setCoverZoom(id: Int64, zoom: Double) throws {
        try db.execute("UPDATE Songs SET coverZoom = ? WHERE id = ?", [zoom, id])
    }

    func saveAnalysis(id: Int64, bpm: Double, key: String) throws {
        // El tempo marcado a mano no se toca.
        try db.execute("UPDATE Songs SET bpm = CASE WHEN bpmManual = 1 THEN bpm ELSE ? END, musicalKey = ? WHERE id = ?", [bpm, key, id])
    }

    func saveLoudness(id: Int64, loudness: Double?) throws {
        try db.execute("UPDATE Songs SET loudness = ? WHERE id = ?", [loudness, id])
    }

    /// Tempo marcado a mano: queda fijo frente a los análisis automáticos.
    func saveManualBPM(id: Int64, bpm: Double) throws {
        try db.execute("UPDATE Songs SET bpm = ?, bpmManual = 1 WHERE id = ?", [bpm, id])
    }

    /// Quita una canción de una playlist (todas sus apariciones).
    func removeFromPlaylist(id: Int64, songID: Int64) throws {
        try db.execute("DELETE FROM PlaylistSongs WHERE playlistId = ? AND songId = ?", [id, songID])
    }

    /// Reemplaza el contenido y el orden de una playlist existente.
    func setPlaylistSongs(id: Int64, songIDs: [Int64]) throws {
        try db.transaction {
            let now = SQLDate.string()
            try db.execute("DELETE FROM PlaylistSongs WHERE playlistId = ?", [id])
            for (i, sid) in songIDs.enumerated() {
                try db.execute("INSERT INTO PlaylistSongs (playlistId, songId, \"order\", createdAt, updatedAt) VALUES (?, ?, ?, ?, ?)", [id, sid, i, now, now])
            }
            try db.execute("UPDATE Playlists SET updatedAt = ? WHERE id = ?", [now, id])
        }
    }

    /// Cambia etiquetas a varias canciones a la vez: agrega unas y quita otras, sin tocar el resto.
    func batchUpdateTags(songIDs: [Int64], add: [Int64], remove: [Int64]) throws {
        try db.transaction {
            let now = SQLDate.string()
            for sid in songIDs {
                for tag in remove where tag != Tag.recentID {
                    try db.execute("DELETE FROM SongTags WHERE songId = ? AND tagId = ?", [sid, tag])
                }
                for tag in add where tag != Tag.recentID {
                    try db.execute("INSERT OR IGNORE INTO SongTags (songId, tagId, createdAt, updatedAt) VALUES (?, ?, ?, ?)", [sid, tag, now, now])
                }
                try db.execute("UPDATE Songs SET updatedAt = ? WHERE id = ?", [now, sid])
            }
        }
    }

    /// Agrega o reemplaza los artistas de varias canciones a la vez.
    func batchSetArtists(songIDs: [Int64], artistIDs: [Int64], replace: Bool) throws {
        try db.transaction {
            let now = SQLDate.string()
            for sid in songIDs {
                if replace { try db.execute("DELETE FROM ArtistSong WHERE songId = ?", [sid]) }
                for artist in artistIDs {
                    try db.execute("INSERT OR IGNORE INTO ArtistSong (songId, artistId, createdAt, updatedAt) VALUES (?, ?, ?, ?)", [sid, artist, now, now])
                }
            }
        }
    }

    func incrementPlayCount(id: Int64) throws {
        try db.execute("UPDATE Songs SET playCount = playCount + 1 WHERE id = ?", [id])
    }

    func deleteSong(id: Int64) throws {
        try db.execute("DELETE FROM Songs WHERE id = ?", [id])
    }

    /// Elimina una canción repetida y pasa a la que se conserva sus playlists, etiquetas, reproducciones e historial.
    func mergeSong(id: Int64, into kept: Int64) throws { try Database.mergeSong(id: id, into: kept, in: db) }

    static func mergeSong(id: Int64, into kept: Int64, in db: SQLiteDB) throws {
        guard id != kept else { return }
        try db.transaction {
            let now = SQLDate.string()
            // En las playlists ocupa el lugar de la repetida, salvo donde ya estaba.
            try db.execute("""
                UPDATE PlaylistSongs SET songId = ?, updatedAt = ?
                WHERE songId = ? AND playlistId NOT IN (SELECT playlistId FROM PlaylistSongs WHERE songId = ?)
                """, [kept, now, id, kept])
            try db.execute("""
                INSERT OR IGNORE INTO SongTags (songId, tagId, createdAt, updatedAt)
                SELECT ?, tagId, ?, ? FROM SongTags WHERE songId = ? AND tagId <> ?
                """, [kept, now, now, id, Tag.recentID])
            try db.execute("UPDATE PlayHistory SET songId = ? WHERE songId = ?", [kept, id])
            try db.execute("""
                UPDATE Songs SET playCount = playCount + COALESCE((SELECT playCount FROM Songs WHERE id = ?), 0), updatedAt = ? WHERE id = ?
                """, [id, now, kept])
            try db.execute("DELETE FROM Songs WHERE id = ?", [id])
        }
    }

    // MARK: - Playlists

    func loadPlaylists() throws -> [Playlist] {
        try db.query("""
            SELECT p.id, p.name, p.createdAt, (SELECT COUNT(*) FROM PlaylistSongs s WHERE s.playlistId = p.id) AS n
            FROM Playlists p ORDER BY p.name COLLATE NOCASE
            """).compactMap { r in
            guard let id = r.int("id") else { return nil }
            return Playlist(id: id, name: r.string("name") ?? "", songCount: Int(r.int("n") ?? 0), createdAt: SQLDate.date(r.string("createdAt")))
        }
    }

    /// Crea la playlist o reemplaza su contenido si ya existe una con ese nombre.
    func savePlaylist(name: String, songIDs: [Int64]) throws {
        let name = name.trimmed
        guard !name.isEmpty else { throw DBError(message: "El nombre de la playlist está vacío") }
        try db.transaction {
            let now = SQLDate.string()
            var pid = try db.query("SELECT id FROM Playlists WHERE name = ? COLLATE NOCASE", [name]).first?.int("id")
            if let pid {
                try db.execute("DELETE FROM PlaylistSongs WHERE playlistId = ?", [pid])
                try db.execute("UPDATE Playlists SET updatedAt = ? WHERE id = ?", [now, pid])
            } else {
                try db.execute("INSERT INTO Playlists (name, createdAt, updatedAt) VALUES (?, ?, ?)", [name, now, now])
                pid = db.lastInsertRowID
            }
            for (i, sid) in songIDs.enumerated() {
                try db.execute("INSERT INTO PlaylistSongs (playlistId, songId, \"order\", createdAt, updatedAt) VALUES (?, ?, ?, ?, ?)", [pid, sid, i, now, now])
            }
        }
    }

    /// Playlist con ese nombre, o una nueva vacía si no existe.
    func playlistID(named name: String, createIfMissing: Bool) throws -> Int64? {
        let name = name.trimmed
        guard !name.isEmpty else { throw DBError(message: "El nombre de la playlist está vacío") }
        if let id = try db.query("SELECT id FROM Playlists WHERE name = ? COLLATE NOCASE", [name]).first?.int("id") { return id }
        guard createIfMissing else { return nil }
        let now = SQLDate.string()
        try db.execute("INSERT INTO Playlists (name, createdAt, updatedAt) VALUES (?, ?, ?)", [name, now, now])
        return db.lastInsertRowID
    }

    func playlistExists(id: Int64) throws -> Bool {
        try !db.query("SELECT id FROM Playlists WHERE id = ?", [id]).isEmpty
    }

    func songID(ytid: String) throws -> Int64? {
        try db.query("SELECT id FROM Songs WHERE ytid = ?", [ytid]).first?.int("id")
    }

    func playlistSongIDs(id: Int64) throws -> [Int64] {
        try db.query("SELECT songId FROM PlaylistSongs WHERE playlistId = ? ORDER BY \"order\", id", [id]).compactMap { $0.int("songId") }
    }

    func renamePlaylist(id: Int64, name: String) throws {
        let name = name.trimmed
        guard !name.isEmpty else { throw DBError(message: "El nombre de la playlist está vacío") }
        if try !db.query("SELECT id FROM Playlists WHERE name = ? COLLATE NOCASE AND id != ?", [name, id]).isEmpty {
            throw DBError(message: "Ya existe una playlist con ese nombre")
        }
        try db.execute("UPDATE Playlists SET name = ?, updatedAt = ? WHERE id = ?", [name, SQLDate.string(), id])
    }

    func deletePlaylist(id: Int64) throws {
        try db.execute("DELETE FROM Playlists WHERE id = ?", [id])
    }

    func addToPlaylist(id: Int64, songIDs: [Int64]) throws {
        try db.transaction {
            let now = SQLDate.string()
            var next = (try db.query("SELECT MAX(\"order\") AS m FROM PlaylistSongs WHERE playlistId = ?", [id]).first?.int("m")).map { $0 + 1 } ?? 0
            for sid in songIDs {
                try db.execute("INSERT INTO PlaylistSongs (playlistId, songId, \"order\", createdAt, updatedAt) VALUES (?, ?, ?, ?, ?)", [id, sid, next, now, now])
                next += 1
            }
        }
    }

    // MARK: - Historial

    func addHistory(songID: Int64, limit: Int) throws {
        try db.execute("INSERT INTO PlayHistory (songId, playedAt) VALUES (?, ?)", [songID, SQLDate.string()])
        try trimHistory(limit: limit)
    }

    func trimHistory(limit: Int) throws {
        try db.execute("DELETE FROM PlayHistory WHERE id NOT IN (SELECT id FROM PlayHistory ORDER BY id DESC LIMIT ?)", [limit])
    }

    func loadHistory() throws -> [(id: Int64, songID: Int64, playedAt: Date)] {
        try db.query("SELECT id, songId, playedAt FROM PlayHistory ORDER BY id DESC").compactMap { r in
            guard let id = r.int("id"), let sid = r.int("songId") else { return nil }
            return (id, sid, SQLDate.date(r.string("playedAt")))
        }
    }

    // MARK: - Copias de seguridad

    private static let backupFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return f
    }()

    private var changesAtLastBackup: Int64 = -1

    /// Copia de seguridad. Se omite si no hubo cambios desde la anterior (salvo `force`).
    func backup(force: Bool = false) {
        let changes = (try? db.query("SELECT total_changes() AS n").first?.int("n")) ?? nil
        if !force, let changes, changes == changesAtLastBackup { return }
        let dest = Paths.backups.appendingPathComponent("salsamania-\(Self.backupFormatter.string(from: Date())).sqlite")
        do {
            try db.execute("VACUUM INTO ?", [dest.path])
            if let changes { changesAtLastBackup = changes }
            let names = try FileManager.default.contentsOfDirectory(at: Paths.backups, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "sqlite" }.map(\.lastPathComponent)
            for name in Database.backupsToDelete(names) {
                try? FileManager.default.removeItem(at: Paths.backups.appendingPathComponent(name))
            }
        } catch {
            NSLog("Backup falló: \(error.localizedDescription)")
        }
    }

    /// Retención escalonada: las 5 copias más recientes y la última de cada día durante 14 días.
    static func backupsToDelete(_ names: [String], keepRecent: Int = 5, keepDays: Int = 14) -> [String] {
        let sorted = names.sorted(by: >)
        var keep = Set(sorted.prefix(keepRecent))
        var days: [String] = []
        for name in sorted {
            // salsamania-yyyy-MM-ddTHH-mm-ss.sqlite → el día son los 10 caracteres tras el prefijo.
            guard name.hasPrefix("salsamania-"), name.count >= 21 else { continue }
            let day = String(name.dropFirst(11).prefix(10))
            if !days.contains(day) {
                days.append(day)
                if days.count <= keepDays { keep.insert(name) }
            }
        }
        return sorted.filter { !keep.contains($0) }
    }
}

/// Apertura de solo lectura para copiar la base de datos original sin tocarla.
private final class SQLiteDBReadOnly {
    private var handle: OpaquePointer?

    init(path: String) throws {
        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
            throw DBError(message: "No se pudo abrir \(path)")
        }
    }

    deinit { sqlite3_close(handle) }

    func vacuum(into dest: String) throws {
        let escaped = dest.replacingOccurrences(of: "'", with: "''")
        if sqlite3_exec(handle, "VACUUM INTO '\(escaped)'", nil, nil, nil) != SQLITE_OK {
            throw DBError(message: String(cString: sqlite3_errmsg(handle)))
        }
    }
}
