import XCTest
@testable import Salsamania

final class SongResearchTests: XCTestCase {
    private func list(_ id: String, _ titles: [String]) -> UserPlaylists.List {
        .init(id: id, title: "Lista \(id)", entries: titles.enumerated().map { .init(id: "\(id)\($0)", title: $1, uploader: "Canal", seconds: 200) })
    }

    private func merge(_ json: String, _ playlists: [UserPlaylists.List], visited: Set<String> = []) throws -> ResearchResult {
        try SongResearch.merge(Data(json.utf8), request: "x", name: "Prueba", playlists: playlists, visited: visited, dollars: 0.1)
    }

    // MARK: - Coincidencias

    /// Cuenta listas distintas, no apariciones, y ordena por cuántas fuentes la traen.
    func testCountsDistinctSourcesAndSortsByThem() throws {
        let result = try merge(#"""
        {"canciones":[
          {"titulo":"Sola","artistas":["A"],"entradas":[1,2],"paginas":[]},
          {"titulo":"Repetida","artistas":["B"],"entradas":[3,4],"paginas":[]}]}
        """#, [list("P", ["a", "a otra vez", "b"]), list("Q", ["b"])])
        XCTAssertEqual(result.songs.map(\.title), ["Repetida", "Sola"])
        XCTAssertEqual(result.songs.map(\.sources.count), [2, 1])
        XCTAssertEqual(result.songs(inAtLeast: 2).map(\.title), ["Repetida"])
        XCTAssertEqual(result.importList(inAtLeast: 2).songs, [.init(artists: ["B"], title: "Repetida", link: nil)])
    }

    /// Una página que Claude no visitó, o un número de entrada que no existe, no cuentan como fuente.
    func testInventedSourcesDoNotCount() throws {
        let result = try merge(#"""
        {"canciones":[
          {"titulo":"Real","artistas":["A"],"entradas":[1,99,0,-3],"paginas":["https://www.ejemplo.com/salsa/","https://inventada.com/x"]},
          {"titulo":"Sin fuente","artistas":["B"],"entradas":[],"paginas":["https://inventada.com/x"]}]}
        """#, [list("P", ["a"])], visited: ["http://ejemplo.com/salsa"])
        XCTAssertEqual(result.songs.map(\.title), ["Real"])
        XCTAssertEqual(result.songs[0].sources.map { result.sources[$0].title }, ["Lista P", "ejemplo.com"])
        XCTAssertEqual(result.sources.map(\.isPlaylist), [true, false])
    }

    func testSameSongTwiceIsJoinedAndUnusedSourcesDisappear() throws {
        let result = try merge(#"""
        {"canciones":[
          {"titulo":"La Guacherna","artistas":["Milly Quezada"],"entradas":[1],"paginas":[]},
          {"titulo":"La guacherna","artistas":["Milly Quezada"],"entradas":[3],"paginas":[]}]}
        """#, [list("P", ["a"]), list("Q", ["b"]), list("R", ["c"])])
        XCTAssertEqual(result.songs.count, 1)
        XCTAssertEqual(result.songs[0].sources.map { result.sources[$0].title }, ["Lista P", "Lista R"])
    }

    func testWorksWithoutPlaylistsAndFailsWithoutSongs() throws {
        let page = "https://radio.co/carnaval"
        let result = try merge(#"{"canciones":[{"titulo":"T","artistas":["A"],"entradas":[1],"paginas":["https://radio.co/carnaval"]}]}"#, [], visited: [page])
        XCTAssertEqual(result.sources.map(\.url), [page])
        XCTAssertThrowsError(try merge(#"{"canciones":[]}"#, []))
        XCTAssertThrowsError(try merge("no es json", []))
    }

    /// Los números que ve Claude son los mismos con los que después se cuenta.
    func testPromptNumbersEntriesAcrossLists() {
        let prompt = SongResearch.mergePrompt(request: "carnaval", playlists: [list("P", ["uno", "dos"]), list("Q", ["tres"])])
        XCTAssertTrue(prompt.contains("2. dos | Canal"))
        XCTAssertTrue(prompt.contains("3. tres | Canal"))
    }

    // MARK: - Listas de YouTube

    func testPlaylistSearch() {
        XCTAssertEqual(UserPlaylists.interleave([["a", "b", "c"], ["a", "d"], []], limit: 3), ["a", "b", "d"])
        let json = #"{"entries":[{"id":"PL1"},{"id":"RDmezcla"},{"title":"sin id"},{"id":"PL2"}]}"#
        XCTAssertEqual(UserPlaylists.parseSearch(json: Data(json.utf8)), ["PL1", "PL2"])
    }

    // MARK: - Clave

    func testKeyIsPrivateToTheUser() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { ClaudeKey.remove(at: file) }
        try ClaudeKey.save("  sk-prueba\n", to: file)
        XCTAssertEqual(ClaudeKey.load(from: file), "sk-prueba")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        ClaudeKey.remove(at: file)
        XCTAssertNil(ClaudeKey.load(from: file))
    }

    // MARK: - API (con respuestas simuladas, sin red)

    private func api(_ responses: [(Int, String)]) -> ClaudeAPI {
        FakeServer.responses = responses
        FakeServer.bodies = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        return ClaudeAPI(key: "sk-prueba", session: URLSession(configuration: configuration), retryDelays: [0.01])
    }

    private func events(_ items: [String]) -> String { items.map { "event: x\ndata: \($0)\n\n" }.joined() }

    /// Una búsqueda pausada continúa devolviendo lo recibido, y el JSON es el último texto.
    func testPausedSearchContinues() async throws {
        let paused = events([
            #"{"type":"message_start","message":{"usage":{"input_tokens":100,"output_tokens":1}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"server_tool_use","id":"s1","name":"web_search","input":{}}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"carn"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"aval\"}"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"web_search_tool_result","tool_use_id":"s1","content":[{"type":"web_search_result","url":"https://a.co/1","encrypted_content":"zzz"}]}}"#,
            #"{"type":"content_block_stop","index":1}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"pause_turn","container":{"id":"c1"}},"usage":{"input_tokens":500,"output_tokens":20,"server_tool_use":{"web_search_requests":1}}}"#,
            #"{"type":"message_stop"}"#,
        ])
        let final = events([
            #"{"type":"message_start","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":500,"output_tokens":1}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"{\"ok\":"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"1}"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":30}}"#,
            #"{"type":"message_stop"}"#,
        ])
        var searches: [String] = []
        let answer = try await api([(200, paused), (200, final)])
            .ask(system: "s", prompt: "p", schema: [:], web: true, effort: "medium") { searches.append($0) }
        XCTAssertEqual(String(decoding: answer.json, as: UTF8.self), #"{"ok":1}"#)
        XCTAssertEqual(searches, ["carnaval"])
        XCTAssertEqual(answer.visited, ["https://a.co/1"])
        XCTAssertEqual(answer.usage, .init(input: 510, cacheWrite: 0, cacheRead: 500, output: 50, searches: 1))

        let second = try XCTUnwrap(FakeServer.bodies.last)
        XCTAssertEqual(second["container"] as? String, "c1")
        let messages = try XCTUnwrap(second["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant"])
        let blocks = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual((blocks[0]["input"] as? [String: Any])?["query"] as? String, "carnaval")
        XCTAssertEqual((blocks[1]["content"] as? [[String: Any]])?.first?["encrypted_content"] as? String, "zzz")
    }

    func testErrorsAreClear() async {
        func message(_ responses: [(Int, String)]) async -> String {
            do {
                _ = try await api(responses).ask(system: "s", prompt: "p", schema: [:], web: false, effort: "low")
                return "sin error"
            } catch { return error.localizedDescription }
        }
        let noCredit = await message([(400, #"{"error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#)])
        XCTAssertTrue(noCredit.contains("saldo"))
        let badKey = await message([(401, #"{"error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
        XCTAssertTrue(badKey.contains("no es válida"))
        // Saturado: reintenta una vez (aquí solo hay una espera configurada) y luego avisa.
        let busy = await message([(529, "{}"), (529, "{}")])
        XCTAssertTrue(busy.contains("saturado"))
        XCTAssertEqual(FakeServer.bodies.count, 2)
        let cut = await message([(200, events([#"{"type":"message_start","message":{}}"#]))])
        XCTAssertTrue(cut.contains("Se cortó"))
        let refused = await message([(200, events([#"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#, #"{"type":"message_stop"}"#]))])
        XCTAssertTrue(refused.contains("no quiso"))
    }

    func testCost() {
        XCTAssertEqual(ClaudeAPI.Usage(input: 100_000, cacheWrite: 0, cacheRead: 0, output: 10_000, searches: 5).dollars, 0.65, accuracy: 0.0001)
    }
}

/// Responde en lugar de la API y guarda lo que se le envió.
private final class FakeServer: URLProtocol {
    static var responses: [(Int, String)] = []
    static var bodies: [[String: Any]] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(buffer, count: count) }
            stream.close()
        }
        Self.bodies.append((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
        let (status, text) = Self.responses.isEmpty ? (500, "{}") : Self.responses.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
