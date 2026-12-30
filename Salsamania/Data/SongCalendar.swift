import Foundation

/// Fechas en las que la música automática puede elegir unas canciones. Se repiten todos los años.
struct DateRule: Identifiable, Equatable {
    let id: Int64
    /// Primer y último día, como mes × 100 + día. Si el primero es posterior al último, el rango pasa por Año Nuevo.
    var start: Int
    var end: Int
    /// La madrugada que sigue a cada día (hasta `dawnHour`) cuenta como parte de ese día.
    var overnight = false
    /// En el orden en que se añadieron.
    var songIDs: [Int64] = []

    static let dawnHour = 6

    private func contains(day: Int) -> Bool {
        start <= end ? (start...end).contains(day) : day >= start || day <= end
    }

    func contains(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if contains(day: Self.day(of: date, in: calendar)) { return true }
        guard overnight, calendar.component(.hour, from: date) < Self.dawnHour,
              let eve = calendar.date(byAdding: .day, value: -1, to: date) else { return false }
        return contains(day: Self.day(of: eve, in: calendar))
    }

    static func day(of date: Date, in calendar: Calendar) -> Int {
        calendar.component(.month, from: date) * 100 + calendar.component(.day, from: date)
    }

    static let months = ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"]

    /// «31 de diciembre», «Del 1 al 24 de diciembre», «Del 27 de diciembre al 2 de enero».
    static func label(start: Int, end: Int) -> String {
        func name(_ day: Int) -> String { "\(day % 100) de \(months[min(max(day / 100, 1), 12) - 1])" }
        if start == end { return name(start) }
        return start / 100 == end / 100 && start < end ? "Del \(start % 100) al \(name(end))" : "Del \(name(start)) al \(name(end))"
    }

    var label: String { Self.label(start: start, end: end) }
}

/// Calendario de canciones: las que tienen fechas solo las elige la app en esas fechas. A mano se pueden poner siempre.
@Observable
final class SongCalendar {
    private(set) var rules: [DateRule] = []
    @ObservationIgnored private var bySong: [Int64: DateRule] = [:]
    @ObservationIgnored private let db: SQLiteDB
    /// Se llama cuando el usuario cambia alguna fecha.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onError: ((Error) -> Void)?

    init(db: SQLiteDB) {
        self.db = db
        reload()
    }

    static func createTables(in db: SQLiteDB) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS DateRules (id INTEGER PRIMARY KEY AUTOINCREMENT, startDay INTEGER NOT NULL, endDay INTEGER NOT NULL,
              overnight INTEGER NOT NULL DEFAULT 0)
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS DateRuleSongs (id INTEGER PRIMARY KEY AUTOINCREMENT,
              ruleId INTEGER NOT NULL REFERENCES DateRules(id) ON DELETE CASCADE,
              songId INTEGER NOT NULL REFERENCES Songs(id) ON DELETE CASCADE, UNIQUE(ruleId, songId))
            """)
    }

    /// Vuelve a leer las fechas: al eliminar o unir canciones cambian desde la base de datos.
    func reload() {
        do {
            var songs: [Int64: [Int64]] = [:]
            for row in try db.query("SELECT ruleId, songId FROM DateRuleSongs ORDER BY id") {
                if let rule = row.int("ruleId"), let song = row.int("songId") { songs[rule, default: []].append(song) }
            }
            let loaded: [DateRule] = try db.query("SELECT * FROM DateRules ORDER BY startDay, endDay, id").compactMap { row in
                // Unas fechas que se quedaron sin canciones no se muestran.
                guard let id = row.int("id"), let start = row.int("startDay"), let end = row.int("endDay"), let ids = songs[id] else { return nil }
                return DateRule(id: id, start: Int(start), end: Int(end), overnight: (row.int("overnight") ?? 0) != 0, songIDs: ids)
            }
            bySong = [:]
            for rule in loaded { for song in rule.songIDs { bySong[song] = rule } }
            if loaded != rules { rules = loaded }
        } catch {
            onError?(error)
        }
    }

    /// Si la app puede elegir la canción para esa hora. Sin fechas, siempre.
    func allows(_ songID: Int64, at date: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        bySong[songID]?.contains(date, timeZone: timeZone) ?? true
    }

    func rule(for songID: Int64) -> DateRule? { rules.first { $0.songIDs.contains(songID) } }

    func rule(start: Int, end: Int) -> DateRule? { rules.first { $0.start == start && $0.end == end } }

    // MARK: - Cambios

    private func change(_ work: () throws -> Void) {
        do {
            try db.transaction {
                try work()
                try db.execute("DELETE FROM DateRules WHERE id NOT IN (SELECT ruleId FROM DateRuleSongs)")
            }
        } catch {
            onError?(error)
        }
        reload()
        onChange?()
    }

    /// Cada canción tiene unas solas fechas: al darle otras, salen las anteriores. Si se sumaran, una canción del 31 de
    /// diciembre que también estuviera en un grupo de todo el mes sonaría cualquier día de diciembre.
    private func insert(_ songIDs: [Int64], into rule: Int64) throws {
        for id in songIDs {
            try db.execute("DELETE FROM DateRuleSongs WHERE songId = ? AND ruleId <> ?", [id, rule])
            try db.execute("INSERT OR IGNORE INTO DateRuleSongs (ruleId, songId) VALUES (?, ?)", [rule, id])
        }
    }

    /// Pone unas fechas a varias canciones, en lugar de las que tuvieran. Si ya había un grupo con esas fechas, se suman a él.
    func add(_ songIDs: [Int64], start: Int, end: Int) {
        guard !songIDs.isEmpty else { return }
        let existing = rule(start: start, end: end)?.id
        change {
            var target = existing
            if target == nil {
                try db.execute("INSERT INTO DateRules (startDay, endDay) VALUES (?, ?)", [start, end])
                target = db.lastInsertRowID
            }
            if let target { try insert(songIDs, into: target) }
        }
    }

    func remove(_ songIDs: [Int64], from rule: Int64) {
        change { for id in songIDs { try db.execute("DELETE FROM DateRuleSongs WHERE ruleId = ? AND songId = ?", [rule, id]) } }
    }

    /// Quita todas las fechas de unas canciones: vuelven a sonar todo el año.
    func clear(_ songIDs: [Int64]) {
        change { for id in songIDs { try db.execute("DELETE FROM DateRuleSongs WHERE songId = ?", [id]) } }
    }

    func delete(_ rule: Int64) {
        change { try db.execute("DELETE FROM DateRules WHERE id = ?", [rule]) }
    }

    /// Cambia las fechas conservando las canciones. Si ya había otras iguales, se juntan.
    func move(_ rule: DateRule, start: Int, end: Int) {
        let twin = self.rule(start: start, end: end)
        guard twin?.id != rule.id else { return }
        change {
            if let twin {
                try insert(rule.songIDs, into: twin.id)
                try db.execute("DELETE FROM DateRules WHERE id = ?", [rule.id])
            } else {
                try db.execute("UPDATE DateRules SET startDay = ?, endDay = ? WHERE id = ?", [start, end, rule.id])
            }
        }
    }

    func setOvernight(_ value: Bool, for rule: Int64) {
        change { try db.execute("UPDATE DateRules SET overnight = ? WHERE id = ?", [value ? 1 : 0, rule]) }
    }
}
