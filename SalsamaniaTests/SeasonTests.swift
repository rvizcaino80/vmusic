import XCTest
@testable import Salsamania

final class SeasonTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/Bogota")!

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func season(_ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Season? {
        Season.on(date(2026, month, day, hour, minute), timeZone: zone)
    }

    func testSeasonLimits() {
        XCTAssertNil(season(11, 30, 23, 59))
        XCTAssertEqual(season(12, 1, 0, 0), .christmas)
        XCTAssertEqual(season(12, 26, 23, 59), .christmas)
        XCTAssertEqual(season(12, 27, 0, 0), .newYear)
        XCTAssertEqual(season(12, 31), .newYear)
        XCTAssertEqual(season(1, 2, 23, 59), .newYear)
        XCTAssertNil(season(1, 3, 0, 0))
        XCTAssertNil(season(10, 14))
        XCTAssertEqual(season(10, 15), .halloween)
        XCTAssertEqual(season(10, 31), .halloween)
        XCTAssertNil(season(11, 1))
    }

    func testHats() {
        XCTAssertEqual(Season.allCases.filter(\.hasHat), [.christmas, .halloween])
    }

    func testMode() {
        let christmas = date(2026, 12, 22), june = date(2026, 6, 10)
        XCTAssertEqual(Season.active(mode: Season.automatic, date: christmas, timeZone: zone), .christmas)
        XCTAssertNil(Season.active(mode: Season.automatic, date: june, timeZone: zone))
        XCTAssertNil(Season.active(mode: Season.off, date: christmas, timeZone: zone))
        XCTAssertEqual(Season.active(mode: Season.halloween.rawValue, date: june, timeZone: zone), .halloween)
    }

    func testNewYearMidnight() {
        XCTAssertTrue(Season.isNewYearMidnight(date(2027, 1, 1, 0, 0), timeZone: zone))
        XCTAssertTrue(Season.isNewYearMidnight(date(2027, 1, 1, 0, 4), timeZone: zone))
        XCTAssertFalse(Season.isNewYearMidnight(date(2027, 1, 1, 9, 0), timeZone: zone))
        XCTAssertFalse(Season.isNewYearMidnight(date(2026, 12, 31, 23, 59), timeZone: zone))
        XCTAssertFalse(Season.isNewYearMidnight(date(2027, 1, 2, 0, 0), timeZone: zone))
    }

    func testModesDoNotClashWithSeasons() {
        XCTAssertNil(Season(rawValue: Season.automatic))
        XCTAssertNil(Season(rawValue: Season.off))
    }
}
