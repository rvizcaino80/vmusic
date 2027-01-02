import Foundation

/// Clave personal de la API de Claude. Cada persona pega la suya en su Mac: nunca va en el código ni en la app.
/// Se guarda en un archivo que solo puede leer el usuario. No va en el llavero porque la app no lleva firma
/// de desarrollador: tras cada actualización, macOS pediría la contraseña para volver a leerla.
enum ClaudeKey {
    static let file = Paths.appSupport.appendingPathComponent("claude-key")

    static func load(from file: URL = file) -> String? {
        (try? String(contentsOf: file, encoding: .utf8))?.nilIfEmpty?.trimmed
    }

    static func save(_ key: String, to file: URL = file) throws {
        try? FileManager.default.removeItem(at: file)
        // Se crea ya con los permisos puestos, para que nunca exista una versión legible por otros usuarios.
        guard FileManager.default.createFile(atPath: file.path, contents: Data(key.trimmed.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ToolError(message: "No se pudo guardar la clave")
        }
    }

    static func remove(at file: URL = file) { try? FileManager.default.removeItem(at: file) }
}

/// Cliente mínimo de la API de Claude (Anthropic no publica un SDK para Swift). Recibe la respuesta por partes,
/// porque una búsqueda en internet puede tardar varios minutos.
struct ClaudeAPI {
    static let model = "claude-opus-5-6"
    private static let base = URL(string: "https://api.anthropic.com/v1/")!
    private static let version = "2026-10-21"

    let key: String
    var session: URLSession = .shared
    /// Esperas antes de repetir una petición rechazada por saturación.
    var retryDelays: [TimeInterval] = [5, 20]

    /// Consumo de una o varias peticiones.
    struct Usage: Codable, Equatable {
        var input = 0, cacheWrite = 0, cacheRead = 0, output = 0, searches = 0

        /// Costo en dólares con los precios de Claude Opus 5.6 (enero de 2027).
        var dollars: Double {
            (Double(input) * 4 + Double(cacheWrite) * 5 + Double(cacheRead) * 0.2 + Double(output) * 20) / 1_000_000 + Double(searches) * 0.01
        }

        static func + (a: Usage, b: Usage) -> Usage {
            Usage(input: a.input + b.input, cacheWrite: a.cacheWrite + b.cacheWrite, cacheRead: a.cacheRead + b.cacheRead,
                  output: a.output + b.output, searches: a.searches + b.searches)
        }
    }

    struct Answer {
        /// JSON con la forma pedida.
        var json: Data
        /// Páginas que de verdad salieron en la búsqueda o se leyeron.
        var visited: Set<String>
        var usage: Usage
    }

    /// Comprueba que la clave sirve. Consultar los modelos no cuesta nada.
    func check() async throws {
        var request = URLRequest(url: Self.base.appendingPathComponent("models"))
        sign(&request)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Self.error(status: status, body: data) }
    }

    /// Hace una pregunta y devuelve la respuesta como JSON con el esquema dado. Con `web`, Claude busca y lee páginas.
    func ask(system: String, prompt: String, schema: [String: Any], web: Bool, effort: String,
             onSearch: @escaping (String) -> Void = { _ in }) async throws -> Answer {
        var messages: [[String: Any]] = [["role": "user", "content": prompt]]
        var body: [String: Any] = [
            "model": Self.model, "max_tokens": 32_000, "stream": true, "system": system,
            "cache_control": ["type": "ephemeral"],
            "output_config": ["effort": effort, "format": ["type": "json_schema", "schema": schema]],
        ]
        if web {
            body["tools"] = [["type": "web_search_20260318", "name": "web_search", "max_uses": 6],
                             ["type": "web_fetch_20260318", "name": "web_fetch", "max_uses": 8, "max_content_tokens": 12_000]]
        }
        var usage = Usage()
        var visited = Set<String>()
        // Una búsqueda larga se pausa (`pause_turn`): se devuelve lo recibido, sin tocarlo, y continúa donde iba.
        for _ in 0..<6 {
            body["messages"] = messages
            let message = try await stream(body, onSearch: onSearch)
            usage = usage + message.usage
            visited.formUnion(message.visited)
            if let container = message.container { body["container"] = container }
            switch message.stopReason {
            case "end_turn":
                // Con búsquedas puede haber varios textos: el JSON es el último.
                guard let text = message.content.last(where: { $0["type"] as? String == "text" })?["text"] as? String, !text.isEmpty else {
                    throw ToolError(message: "Claude no devolvió ninguna lista. Vuelve a intentarlo.")
                }
                return Answer(json: Data(text.utf8), visited: visited, usage: usage)
            case "pause_turn":
                messages.append(["role": "assistant", "content": message.content])
            case "refusal":
                throw ToolError(message: "Claude no quiso responder a esa petición. Prueba a escribirla de otra forma.")
            case "max_tokens", "model_context_window_exceeded":
                throw ToolError(message: "La lista salió demasiado larga. Pide menos canciones.")
            default:
                throw ToolError(message: "Claude no pudo terminar la lista. Vuelve a intentarlo.")
            }
        }
        throw ToolError(message: "La búsqueda se alargó demasiado. Prueba con algo más concreto.")
    }

    // MARK: - Petición

    private func sign(_ request: inout URLRequest) {
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.version, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
    }

    private func stream(_ body: [String: Any], onSearch: (String) -> Void) async throws -> ClaudeMessage {
        var request = URLRequest(url: Self.base.appendingPathComponent("messages"), timeoutInterval: 300)
        request.httpMethod = "POST"
        sign(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        for delay in retryDelays + [nil] as [TimeInterval?] {
            let (bytes, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                var message = ClaudeMessage()
                for try await line in bytes.lines where line.hasPrefix("data:") {
                    guard let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any] else { continue }
                    if event["type"] as? String == "error" { throw Self.error(status: 0, body: Data(line.dropFirst(5).utf8)) }
                    if let query = message.apply(event) { onSearch(query) }
                }
                guard message.finished else { throw ToolError(message: "Se cortó la conexión con Claude. Vuelve a intentarlo.") }
                return message
            }
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            guard status == 429 || status >= 500, let delay else { throw Self.error(status: status, body: data) }
            try await Task.sleep(for: .seconds(delay))
        }
        throw ToolError(message: "Claude está saturado ahora mismo")
    }

    /// Mensaje claro para los fallos que el usuario puede arreglar.
    static func error(status: Int, body: Data) -> ToolError {
        let detail = ((try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any])
        let text = detail?["message"] as? String ?? "", type = detail?["type"] as? String ?? ""
        if text.localizedCaseInsensitiveContains("credit balance") {
            return ToolError(message: "Tu cuenta de la API de Claude no tiene saldo. Recárgala en platform.claude.com.")
        }
        if status == 401 || type == "authentication_error" { return ToolError(message: "La clave de Claude no es válida. Revísala o crea otra.") }
        if status == 429 || type == "rate_limit_error" { return ToolError(message: "Llegaste al límite de uso de tu cuenta de Claude. Espera unos minutos.") }
        if status >= 500 || type == "overloaded_error" || type == "api_error" {
            return ToolError(message: "Claude está saturado ahora mismo. Vuelve a intentarlo en unos minutos.")
        }
        return ToolError(message: text.isEmpty ? "Claude respondió con un error (\(status))" : "Claude: \(text)")
    }
}

/// Mensaje de Claude que se va completando con los eventos de la respuesta.
struct ClaudeMessage {
    /// Bloques tal como los manda la API: al continuar una búsqueda pausada hay que devolverlos iguales.
    private(set) var content: [[String: Any]] = []
    private(set) var stopReason: String?
    private(set) var container: String?
    private(set) var usage = ClaudeAPI.Usage()
    private(set) var visited = Set<String>()
    private(set) var finished = false
    private var partialInput = ""

    /// Aplica un evento. Devuelve la consulta cuando Claude acaba de lanzar una búsqueda.
    mutating func apply(_ event: [String: Any]) -> String? {
        switch event["type"] as? String {
        case "message_start":
            let message = event["message"] as? [String: Any]
            read(usage: message?["usage"] as? [String: Any])
            read(container: message?["container"])
        case "content_block_start":
            guard let block = event["content_block"] as? [String: Any] else { break }
            content.append(block)
            partialInput = ""
            collectPages(block)
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any], !content.isEmpty else { break }
            let last = content.count - 1
            func append(_ field: String) { content[last][field] = (content[last][field] as? String ?? "") + (delta[field] as? String ?? "") }
            switch delta["type"] as? String {
            case "text_delta": append("text")
            case "thinking_delta": append("thinking")
            case "signature_delta": append("signature")
            case "input_json_delta": partialInput += delta["partial_json"] as? String ?? ""
            case "citations_delta":
                if let citation = delta["citation"] { content[last]["citations"] = (content[last]["citations"] as? [Any] ?? []) + [citation] }
            default: break
            }
        case "content_block_stop":
            guard let last = content.indices.last else { break }
            if !partialInput.isEmpty, let input = try? JSONSerialization.jsonObject(with: Data(partialInput.utf8)) { content[last]["input"] = input }
            partialInput = ""
            if content[last]["type"] as? String == "server_tool_use", content[last]["name"] as? String == "web_search" {
                return (content[last]["input"] as? [String: Any])?["query"] as? String
            }
        case "message_delta":
            let delta = event["delta"] as? [String: Any]
            stopReason = delta?["stop_reason"] as? String ?? stopReason
            read(container: delta?["container"])
            read(usage: event["usage"] as? [String: Any])
        case "message_stop": finished = true
        default: break
        }
        return nil
    }

    private mutating func read(container value: Any?) {
        if let id = (value as? [String: Any])?["id"] as? String { container = id }
    }

    /// Los totales llegan acumulados: cada valor nuevo sustituye al anterior.
    private mutating func read(usage raw: [String: Any]?) {
        guard let raw else { return }
        usage.input = raw["input_tokens"] as? Int ?? usage.input
        usage.cacheWrite = raw["cache_creation_input_tokens"] as? Int ?? usage.cacheWrite
        usage.cacheRead = raw["cache_read_input_tokens"] as? Int ?? usage.cacheRead
        usage.output = raw["output_tokens"] as? Int ?? usage.output
        usage.searches = (raw["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int ?? usage.searches
    }

    private mutating func collectPages(_ block: [String: Any]) {
        switch block["type"] as? String {
        case "web_search_tool_result":
            // Si la búsqueda falló, `content` es un objeto con el error y no una lista.
            for result in block["content"] as? [[String: Any]] ?? [] { if let url = result["url"] as? String { visited.insert(url) } }
        case "web_fetch_tool_result":
            if let url = (block["content"] as? [String: Any])?["url"] as? String { visited.insert(url) }
        default: break
        }
    }
}
