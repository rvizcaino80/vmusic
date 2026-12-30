import XCTest
@testable import Salsamania

final class SongCalendarTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/Bogota")!

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func makeCalendar(_ url: URL) throws -> SongCalendar {
        let db = try SQLiteDB(path: url.path)
        try db.execute("CREATE TABLE Songs (id INTEGER PRIMARY KEY)")
        try db.execute("INSERT INTO Songs VALUES (1), (2), (3)")
        try SongCalendar.createTables(in: db)
        return SongCalendar(db: db)
    }

    private func withCalendar(_ body: (SongCalendar) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        try body(makeCalendar(url))
    }

    func testSingleDayRepeatsEveryYear() {
        let rule = DateRule(id: 1, start: 1231, end: 1231)
        for year in [2026, 2027] {
            XCTAssertFalse(rule.contains(date(year, 12, 30, 23, 59), timeZone: zone))
            XCTAssertTrue(rule.contains(date(year, 12, 31, 0, 0), timeZone: zone))
            XCTAssertTrue(rule.contains(date(year, 12, 31, 23, 59), timeZone: zone))
            XCTAssertFalse(rule.contains(date(year + 1, 1, 1, 0, 0), timeZone: zone))
        }
    }

    func testOvernight() {
        let rule = DateRule(id: 1, start: 1201, end: 1224, overnight: true)
        XCTAssertTrue(rule.contains(date(2026, 12, 25, 5, 59), timeZone: zone))
        XCTAssertFalse(rule.contains(date(2026, 12, 25, 6, 0), timeZone: zone))
        XCTAssertFalse(rule.contains(date(2026, 11, 30, 23, 0), timeZone: zone))
    }

    func testRangeAcrossNewYear() {
        let rule = DateRule(id: 1, start: 1227, end: 102)
        XCTAssertTrue(rule.contains(date(2026, 12, 27), timeZone: zone))
        XCTAssertTrue(rule.contains(date(2027, 1, 2), timeZone: zone))
        XCTAssertFalse(rule.contains(date(2027, 1, 3), timeZone: zone))
        XCTAssertFalse(rule.contains(date(2026, 12, 26), timeZone: zone))
    }

    func testLabels() {
        XCTAssertEqual(DateRule.label(start: 1231, end: 1231), "31 de diciembre")
        XCTAssertEqual(DateRule.label(start: 1201, end: 1224), "Del 1 al 24 de diciembre")
        XCTAssertEqual(DateRule.label(start: 1227, end: 102), "Del 27 de diciembre al 2 de enero")
    }

    func testSongsWithoutDatesAlwaysPlayAndNewDatesReplaceOldOnes() throws {
        try withCalendar { calendar in
            calendar.add([1, 2], start: 1201, end: 1224)
            calendar.add([1], start: 1231, end: 1231)
            XCTAssertTrue(calendar.allows(3, at: date(2026, 6, 1), timeZone: zone))
            XCTAssertTrue(calendar.allows(1, at: date(2026, 12, 31), timeZone: zone))
            XCTAssertFalse(calendar.allows(1, at: date(2026, 12, 10), timeZone: zone))
            XCTAssertTrue(calendar.allows(2, at: date(2026, 12, 10), timeZone: zone))
            XCTAssertFalse(calendar.allows(2, at: date(2026, 12, 31), timeZone: zone))
        }
    }

    func testEditing() throws {
        try withCalendar { calendar in
            calendar.add([1], start: 1231, end: 1231)
            // Las mismas fechas se suman a las que había, sin repetir canciones.
            calendar.add([1, 2], start: 1231, end: 1231)
            XCTAssertEqual(calendar.rules.map(\.songIDs), [[1, 2]])
            calendar.add([3], start: 1224, end: 1224)
            // Cambiar unas fechas a otras que ya existen las junta.
            calendar.move(calendar.rules[0], start: 1231, end: 1231)
            XCTAssertEqual(calendar.rules.map(\.songIDs), [[1, 2, 3]])
            calendar.move(calendar.rules[0], start: 1230, end: 1231)
            XCTAssertEqual(calendar.rules.map(\.label), ["Del 30 al 31 de diciembre"])
            calendar.setOvernight(true, for: calendar.rules[0].id)
            XCTAssertTrue(calendar.rules[0].overnight)
            // Al quitar la última canción, las fechas desaparecen.
            calendar.clear([1, 2])
            calendar.remove([3], from: calendar.rules[0].id)
            XCTAssertTrue(calendar.rules.isEmpty)
        }
    }
}
