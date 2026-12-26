import XCTest
@testable import Salsamania

final class YouTubeBlockTests: XCTestCase {
    private let blocked = "ERROR: [youtube] b45njL9y8pU: Sign in to confirm you’re not a bot. This helps protect our community. Use --cookies-from-browser or --cookies for the authentication. See  https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp  for how to manually pass cookies. Also see  https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies  for tips on effectively exporting YouTube cookies"

    /// El aviso queda fuera de los últimos 400 caracteres: hay que buscarlo en la salida completa.
    func testBlockIsRecognizedBeforeTrimming() {
        XCTAssertFalse(YouTubeBlock.matches(String(blocked.suffix(200))))
        XCTAssertTrue(YouTubeBlock.error(stderr: blocked, limit: 200, fallback: "x") is YouTubeBlock)
    }

    func testOtherErrorsKeepTheirDetail() {
        let age = "ERROR: [youtube] x: Sign in to confirm your age. This video may be inappropriate for some users."
        XCTAssertEqual(YouTubeBlock.error(stderr: age, limit: 400, fallback: "x").localizedDescription, age)
        XCTAssertEqual(YouTubeBlock.error(stderr: " \n", limit: 400, fallback: "No se pudo").localizedDescription, "No se pudo")
    }

    func testRetriesWithGrowingWaitsUntilItWorks() async throws {
        var calls = 0, waits: [TimeInterval] = [], notices: [Int?] = []
        let result = try await YouTubeBlock.retrying(delays: [20, 60, 180], sleep: { waits.append($0) }, onRetry: { notices.append($0?.number) }) {
            calls += 1
            if calls < 3 { throw YouTubeBlock() }
            return "listo"
        }
        XCTAssertEqual(result, "listo")
        XCTAssertEqual(waits, [20, 60])
        XCTAssertEqual(notices, [1, nil, 2, nil])
    }

    func testGivesUpAfterTheLastRetry() async {
        var calls = 0
        do {
            try await YouTubeBlock.retrying(delays: [1, 2], sleep: { _ in }) { calls += 1; throw YouTubeBlock() }
            XCTFail("Debía fallar")
        } catch { XCTAssertTrue(error is YouTubeBlock) }
        XCTAssertEqual(calls, 3)
    }

    func testOtherErrorsAndCancellationDoNotRetry() async {
        var calls = 0
        do {
            try await YouTubeBlock.retrying(sleep: { _ in }) { calls += 1; throw ToolError(message: "otro") }
            XCTFail("Debía fallar")
        } catch { XCTAssertEqual(error.localizedDescription, "otro") }
        XCTAssertEqual(calls, 1)

        calls = 0
        do {
            try await YouTubeBlock.retrying(sleep: { _ in }, onRetry: { if $0 == nil { throw CancellationError() } }) { calls += 1; throw YouTubeBlock() }
            XCTFail("Debía cancelarse")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(calls, 1)
    }
}
