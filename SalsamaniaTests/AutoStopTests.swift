import XCTest
@testable import Salsamania

/// Apagado de la música continua por tiempo.
final class AutoStopTests: XCTestCase {
    private let suite = "AutoStopTests"
    private var defaults: UserDefaults!
    private var calendar = Calendar(identifier: .gregorian)
    private var clock = Date(timeIntervalSince1970: 0)
    private var sounding = false
    private var log: [String] = []

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        clock = at(20, 0)
        sounding = false
        log = []
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func at(_ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: hour, minute: minute))!
    }

    private func make() -> AutoStop {
        let stop = AutoStop(defaults: defaults, calendar: calendar, now: { [unowned self] in clock })
        stop.isSounding = { [unowned self] in sounding }
        stop.onExpire = { [unowned self, unowned stop] in
            log.append("expira")
            stop.continuousChanged(enabled: false)
            return sounding
        }
        stop.onResume = { [unowned self, unowned stop] in
            log.append("sigue")
            stop.continuousChanged(enabled: true)
        }
        stop.onCancelFinish = { [unowned self] in log.append("cancela") }
        stop.onFinished = { [unowned self] in log.append("fin") }
        return stop
    }

    func testCountsFromFirstSongAndEndsWithTheLast() {
        let stop = make()
        stop.choose(.minutes(60))
        XCTAssertEqual(stop.phase, .waiting)
        clock += 3600
        sounding = true
        stop.musicChanged()
        XCTAssertEqual(stop.label, "1 h")
        clock += 1801
        stop.tick()
        XCTAssertEqual(stop.label, "30 min")
        clock += 1799
        stop.tick()
        XCTAssertEqual(stop.phase, .finishing)
        XCTAssertEqual(log, ["expira"])
        stop.lastSongEnded()
        stop.lastSongEnded()
        XCTAssertEqual(stop.phase, .off)
        XCTAssertEqual(log, ["expira", "fin"])
    }

    func testExpiresAtOnceWithoutMusic() {
        let stop = make()
        sounding = true
        stop.choose(.minutes(60))
        sounding = false
        clock += 3600
        stop.tick()
        XCTAssertEqual(stop.phase, .off)
        XCTAssertEqual(log, ["expira", "fin"])
    }

    func testExtend() {
        let stop = make()
        sounding = true
        stop.choose(.minutes(60))
        stop.extend()
        XCTAssertEqual(stop.label, "1 h 15")
        clock += 75 * 60
        stop.tick()
        stop.extend()
        XCTAssertEqual(stop.label, "15 min")
        XCTAssertEqual(log, ["expira", "sigue"])
    }

    func testTurningContinuousOffOrBackOnCancels() {
        let stop = make()
        sounding = true
        stop.choose(.minutes(60))
        stop.continuousChanged(enabled: false)
        XCTAssertEqual(stop.phase, .off)
        stop.choose(.minutes(60))
        clock += 3600
        stop.tick()
        stop.continuousChanged(enabled: true)
        XCTAssertEqual(stop.phase, .off)
        XCTAssertEqual(log, ["expira", "cancela"])
    }

    func testRestartWaitsForMusicAgain() {
        let stop = make()
        sounding = true
        stop.choose(.minutes(60))
        sounding = false
        stop.restart()
        XCTAssertEqual(stop.phase, .waiting)
    }

    func testUnlimitedByDefaultEvenWithOldSettings() {
        for old in [["autoStop.minutes": 90], ["autoStop.minutes": 90, "autoStop.clock": 120]] {
            old.forEach { defaults.set($1, forKey: $0) }
            let stop = make()
            sounding = true
            stop.musicChanged()
            stop.restart()
            XCTAssertNil(stop.choice)
            XCTAssertFalse(stop.isOn)
            XCTAssertEqual(stop.label, "Ilimitado")
            XCTAssertNil(defaults.object(forKey: "autoStop.minutes"))
            XCTAssertNil(defaults.object(forKey: "autoStop.clock"))
        }
    }

    func testChoosingStartsAtOnceAndIsNotRemembered() {
        let stop = make()
        sounding = true
        stop.choose(.minutes(90))
        XCTAssertEqual(stop.label, "1 h 30")
        XCTAssertTrue(stop.isOn)
        XCTAssertNil(make().choice)
        stop.choose(nil)
        XCTAssertEqual(stop.label, "Ilimitado")
        clock += 5400
        stop.tick()
        XCTAssertEqual(log, [])
    }

    func testUnlimitedAgainAfterFinishing() {
        let stop = make()
        sounding = true
        stop.choose(.minutes(30))
        clock += 1800
        stop.tick()
        XCTAssertEqual(stop.label, "Última")
        stop.lastSongEnded()
        XCTAssertNil(stop.choice)
        XCTAssertEqual(stop.label, "Ilimitado")
    }

    func testChoosingDuringTheLastSong() {
        let stop = make()
        sounding = true
        stop.choose(.minutes(30))
        clock += 1800
        stop.tick()
        stop.choose(.minutes(60))
        XCTAssertEqual(stop.label, "1 h")
        XCTAssertEqual(log, ["expira", "sigue"])
        clock += 3600
        stop.tick()
        stop.choose(nil)
        XCTAssertEqual(stop.label, "Ilimitado")
        XCTAssertEqual(log, ["expira", "sigue", "expira", "cancela"])
    }

    func testClockIsNextOccurrence() {
        let stop = make()
        stop.choose(.clock(2 * 60))
        XCTAssertEqual(stop.label, "6 h")
    }

    func testParsing() {
        XCTAssertEqual(["90", "1:30", "2 h", "1 h 30", "45 min", "1h30min"].map(AutoStop.parseMinutes), [90, 90, 120, 90, 45, 90])
        XCTAssertEqual(["", "0", "hola", "25 h", "-5"].map(AutoStop.parseMinutes), [nil, nil, nil, nil, nil])
        func parse(_ text: String) -> Int? { AutoStop.parseClock(text, now: clock, calendar: calendar) }
        XCTAssertEqual(["2", "2:00 a. m.", "11:30", "9 pm", "23:30", "0:15", "12"].map(parse), [120, 120, 1410, 1260, 1410, 15, 0])
        XCTAssertEqual(["", "25", "2:75", "13 pm"].map(parse), [nil, nil, nil, nil])
    }
}
