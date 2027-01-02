import XCTest
@testable import Salsamania

final class SongResearchTests: XCTestCase {
    private func list(_ name: String, _ titles: [String]) -> MusicSources.Source {
        .init(kind: .deezer, title: name, url: "https://ejemplo.com/\(name)", tracks: titles.map { .init(title: $0, artist: "Artista") })
    }

    private func merge(_ json: String, _ sources: [MusicSources.Source]) throws -> ResearchResult {
        try SongResearch.merge(Data(json.utf8), request: "x", name: "Prueba", entries: SongResearch.group(sources), sources: sources)
    }

    // MARK: - Coincidencias

    func testGroupsWhatIsWrittenTheSame() {
        let entries = SongResearch.group([list("P", ["Uno", "Dos", "dos (Video Oficial)"]), list("Q", ["DOS"])])
        XCTAssertEqual(entries.map(\.title), ["Dos", "Uno"])
        XCTAssertEqual(entries.map(\.sources), [[0, 1], [0]])
        XCTAssertEqual(SongResearch.group([list("P", ["Uno", "Dos"]), list("Q", ["Dos"])], limit: 1).map(\.title), ["Dos"])
    }

    /// Cuenta listas distintas, no apariciones, y ordena por cuántas fuentes la traen.
    func testCountsDistinctSourcesAndSortsByThem() throws {
        // Entradas: 1 «Sola», 2 «Sola en vivo», 3 «Guacherna», 4 «La Guacherna».
        let result = try merge(#"""
        {"canciones":[
          {"titulo":"Sola","artistas":["A"],"entradas":[1,2],"paginas":[]},
          {"titulo":"La Guacherna","artistas":["B"],"entradas":[3,4],"paginas":[]}]}
        """#, [list("P", ["Sola", "Sola en vivo", "Guacherna"]), list("Q", ["La Guacherna"])])
        XCTAssertEqual(result.songs.map(\.title), ["La Guacherna", "Sola"])
        XCTAssertEqual(result.songs.map(\.sources.count), [2, 1])
        XCTAssertEqual(result.importList(inAtLeast: 2).songs, [.init(artists: ["B"], title: "La Guacherna", link: nil)])
    }

    /// Un número equivocado o inventado, o una página que no nombra la canción, no cuentan como fuente.
    func testWrongSourcesDoNotCount() throws {
        let page = MusicSources.Source(kind: .page, title: "Wikipedia: Carnaval", url: "https://es.wikipedia.org/wiki/X", text: "Suena «Te olvidé» cada año.")
        let result = try merge(#"""
        {"canciones":[
          {"titulo":"Te olvidé","artistas":["A"],"entradas":[1,2,99,0,-3],"paginas":[1,7]},
          {"titulo":"Cantinero","artistas":["A"],"entradas":[2],"paginas":[1]},
          {"titulo":"Inventada","artistas":["B"],"entradas":[1],"paginas":[1]}]}
        """#, [list("P", ["Te olvide"]), list("Q", ["Cantinero"]), page])
        XCTAssertEqual(result.songs.map(\.title), ["Te olvidé", "Cantinero"])
        XCTAssertEqual(result.songs[0].sources.map { result.sources[$0].title }, ["P", "Wikipedia: Carnaval"])
        XCTAssertEqual(result.songs[1].sources.map { result.sources[$0].title }, ["Q"])
    }

    func testMentions() {
        XCTAssertTrue(SongResearch.mentions("En Barranquilla me quedo", in: "Joe Arroyo - En Barranquilla Me Quedo (Video Oficial)"))
        XCTAssertTrue(SongResearch.mentions("Joselito borrachón", in: "Joselito Borrachon"))
        XCTAssertFalse(SongResearch.mentions("La Guacherna", in: "Cantinero - Joe Arroyo"))
    }

    func testSameSongTwiceIsJoinedAndEmptyAnswersFail() throws {
        let result = try merge(#"""
        {"canciones":[
          {"titulo":"Cantinero","artistas":["Joe Arroyo"],"entradas":[1],"paginas":[]},
          {"titulo":"cantinero","artistas":["Joe Arroyo"],"entradas":[2],"paginas":[]}]}
        """#, [list("P", ["Cantinero"]), list("Q", ["El cantinero"])])
        XCTAssertEqual(result.songs.map(\.sources), [[0, 1]])
        XCTAssertThrowsError(try merge(#"{"canciones":[]}"#, []))
        XCTAssertThrowsError(try merge("no es json", []))
    }

    /// Los números que ve el modelo son los mismos con los que después se cuenta.
    func testPromptNumbers() {
        let sources = [list("P", ["uno", "dos"]), list("Q", ["dos"]), .init(kind: .page, title: "Página", url: "u", text: "texto")]
        let prompt = SongResearch.mergePrompt(request: "carnaval", entries: SongResearch.group(sources), sources: sources)
        XCTAssertTrue(prompt.contains("1. dos | Artista | 2\n2. uno | Artista | 1"))
        XCTAssertTrue(prompt.contains("P1. Página\ntexto"))
    }

    // MARK: - Fuentes

    func testSourceParsing() {
        XCTAssertEqual(MusicSources.interleave([["a", "b", "c"], ["a", "d"], []], limit: 3), ["a", "b", "d"])
        XCTAssertEqual(MusicSources.parseYouTubeSearch(json: Data(#"{"entries":[{"id":"PL1"},{"id":"RDmezcla"},{"title":"x"}]}"#.utf8)), ["PL1"])
        XCTAssertEqual(MusicSources.parseDeezerSearch(json: Data(#"{"data":[{"id":1,"nb_tracks":50},{"id":2,"nb_tracks":1459},{"id":3,"nb_tracks":1}]}"#.utf8)), ["1"])
        let deezer = MusicSources.parseDeezerList(json: Data(#"{"title":"Carnaval","tracks":{"data":[{"title":"Te olvidé","artist":{"name":"Peñaloza"}}]}}"#.utf8), id: "7")
        XCTAssertEqual(deezer?.tracks, [.init(title: "Te olvidé", artist: "Peñaloza")])
        XCTAssertNil(MusicSources.parseDeezerList(json: Data(#"{"error":{"code":4}}"#.utf8), id: "7"))
    }

    func testCopiedListsCountOnce() {
        let original = list("P", ["a", "b", "c", "d", "e"])
        XCTAssertEqual(MusicSources.withoutCopies([original, list("Copia", ["a", "b", "c", "d", "e"]), list("Q", ["a", "x", "y", "z", "w"])]).map(\.title), ["P", "Q"])
    }

    // MARK: - Clave

    func testKeyIsPrivateToTheUser() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { OpenRouterKey.remove(at: file) }
        try OpenRouterKey.save("  sk-prueba\n", to: file)
        XCTAssertEqual(OpenRouterKey.load(from: file), "sk-prueba")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        OpenRouterKey.remove(at: file)
        XCTAssertNil(OpenRouterKey.load(from: file))
    }

    // MARK: - OpenRouter (con respuestas simuladas, sin red)

    /// Solo entran modelos gratis, capaces de una respuesta larga y con formato fijo.
    func testOnlyFreeModelsAreChosen() {
        func model(_ id: String, price: String = "0", output: Int = 64_000, created: Int = 1, parameters: String = #""structured_outputs""#) -> String {
            #"{"id":"\#(id)","created":\#(created),"context_length":1000000,"pricing":{"prompt":"\#(price)","completion":"\#(price)"},"top_provider":{"max_completion_tokens":\#(output)},"supported_parameters":[\#(parameters)]}"#
        }
        let json = "{\"data\":[" + [model("nuevo/a:free", created: 9), model("z-ai/glm-5.3:free"), model("otro/b:free", created: 5),
                                    model("caro/c", price: "0.000001"), model("raro/d:free", price: "0.000001", created: 99),
                                    model("chico/e:free", output: 8192, created: 99), model("simple/f:free", created: 99, parameters: "")].joined(separator: ",") + "]}"
        XCTAssertEqual(OpenRouterAPI.chooseModels(json: Data(json.utf8)), ["z-ai/glm-5.3:free", "nuevo/a:free", OpenRouterAPI.anyFree])
        XCTAssertEqual(OpenRouterAPI.chooseModels(json: Data()), [OpenRouterAPI.anyFree])
    }

    private func ask(_ responses: [(Int, String)]) async throws -> Data {
        FakeServer.responses = responses
        FakeServer.bodies = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        return try await OpenRouterAPI(key: "sk-prueba", session: URLSession(configuration: configuration), retryDelays: [0.01])
            .ask(system: "s", prompt: "p", schema: [:], models: ["a:free"], effort: "low")
    }

    private func message(_ responses: [(Int, String)]) async -> String {
        do { _ = try await ask(responses); return "sin error" } catch { return error.localizedDescription }
    }

    func testAnswerArrivesInPieces() async throws {
        let stream = """
        : OPENROUTER PROCESSING

        data: {"choices":[{"delta":{"content":"```json\\n{\\"ok\\""},"finish_reason":null}]}

        data: {"choices":[{"delta":{"content":":1}\\n```"},"finish_reason":"stop"}]}

        data: {"choices":[{"delta":{"content":""},"finish_reason":"stop"}],"usage":{"cost":0}}

        data: [DONE]


        """
        let answer = try await ask([(429, "{}"), (200, stream)])
        XCTAssertEqual(String(decoding: answer, as: UTF8.self), #"{"ok":1}"#)
        XCTAssertEqual(FakeServer.bodies.count, 2)
        XCTAssertEqual(FakeServer.bodies.last?["models"] as? [String], ["a:free"])
    }

    func testErrorsAreClear() async {
        let badKey = await message([(401, #"{"error":{"message":"No auth"}}"#)])
        XCTAssertTrue(badKey.contains("no es válida"))
        let policy = await message([(404, #"{"error":{"message":"No endpoints found matching your data policy"}}"#)])
        XCTAssertTrue(policy.contains("privacy"))
        // El límite diario no se arregla esperando unos segundos: no se reintenta.
        let daily = await message([(429, #"{"error":{"message":"Rate limit exceeded: free-models-per-day"}}"#)])
        XCTAssertTrue(daily.contains("Mañana"))
        XCTAssertEqual(FakeServer.bodies.count, 1)
        let busy = await message([(503, "{}"), (503, "{}")])
        XCTAssertTrue(busy.contains("saturados"))
        let midway = await message([(200, "data: {\"error\":{\"code\":502,\"message\":\"x\"},\"choices\":[{\"delta\":{},\"finish_reason\":\"error\"}]}\n\n")])
        XCTAssertTrue(midway.contains("saturados"))
        let cut = await message([(200, "data: {\"choices\":[{\"delta\":{\"content\":\"{\"}}]}\n\n")])
        XCTAssertTrue(cut.contains("Se cortó"))
        let long = await message([(200, "data: {\"choices\":[{\"delta\":{\"content\":\"{\"},\"finish_reason\":\"length\"}]}\n\n")])
        XCTAssertTrue(long.contains("demasiado larga"))
    }
}

/// Responde en lugar de OpenRouter y guarda lo que se le envió.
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
