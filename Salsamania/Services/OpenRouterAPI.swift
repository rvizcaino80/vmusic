import Foundation

/// Clave personal de OpenRouter. Cada persona pega la suya en su Mac: nunca va en el código ni en la app.
/// Se guarda en un archivo que solo puede leer el usuario. No va en el llavero porque la app no lleva firma
/// de desarrollador: tras cada actualización, macOS pediría la contraseña para volver a leerla.
enum OpenRouterKey {
    static let file = Paths.appSupport.appendingPathComponent("openrouter-key")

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

/// Cliente mínimo de OpenRouter. Solo usa modelos gratis: nunca pide uno de pago ni su búsqueda web, que se cobra
/// aunque el modelo sea gratis. Recibe la respuesta por partes, porque un modelo gratis puede tardar minutos.
struct OpenRouterAPI {
    private static let base = URL(string: "https://openrouter.ai/api/v1/")!
    /// Elige uno gratis entre los disponibles.
    static let anyFree = "openrouter/free"
    /// Los que se prueban primero, si siguen siendo gratis.
    private static let preferred = ["z-ai/glm-5.3:free", "prime-intellect/intellect-4:free", "particle-ai/particle-1:free"]
    private static let maxTokens = 64_000

    let key: String
    var session: URLSession = .shared
    /// Esperas antes de repetir una petición rechazada por saturación.
    var retryDelays: [TimeInterval] = [5, 20]

    /// Comprueba que la clave sirve, sin gastar ninguna de las peticiones del día.
    func check() async throws {
        let (data, response) = try await session.data(for: request("key"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Self.error(status: status, body: data) }
    }

    /// Modelos gratis que se van a usar, por orden. Los gratis cambian a menudo: se mira la lista del momento.
    func freeModels() async -> [String] {
        guard let (data, _) = try? await session.data(for: request("models")) else { return [Self.anyFree] }
        return Self.chooseModels(json: data)
    }

    static func chooseModels(json data: Data) -> [String] {
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let free: [(id: String, created: Int)] = (root?["data"] as? [[String: Any]] ?? []).compactMap { model in
            guard let id = model["id"] as? String, id.hasSuffix(":free"), !id.hasPrefix("~"),
                  let pricing = model["pricing"] as? [String: Any],
                  ["prompt", "completion"].allSatisfy({ Double(pricing[$0] as? String ?? "") == 0 }),
                  (model["supported_parameters"] as? [String] ?? []).contains("structured_outputs"),
                  // Los que escriben poco son modelos pequeños, que no pueden con una lista larga.
                  (model["context_length"] as? Int ?? 0) >= 200_000,
                  ((model["top_provider"] as? [String: Any])?["max_completion_tokens"] as? Int ?? 0) >= maxTokens else { return nil }
            return (id, model["created"] as? Int ?? 0)
        }
        let ids = free.sorted { $0.created > $1.created }.map(\.id)
        let ordered = preferred.filter(ids.contains) + ids.filter { !preferred.contains($0) }
        return Array(ordered.prefix(2)) + [anyFree]
    }

    /// Hace una pregunta y devuelve la respuesta como JSON con el esquema dado. Si un modelo falla, OpenRouter pasa al siguiente.
    func ask(system: String, prompt: String, schema: [String: Any], models: [String], effort: String) async throws -> Data {
        var request = request("chat/completions", timeout: 300)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "models": models, "max_tokens": Self.maxTokens, "stream": true,
            "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
            "reasoning": ["effort": effort, "exclude": true],
            "response_format": ["type": "json_schema", "json_schema": ["name": "respuesta", "strict": true, "schema": schema] as [String: Any]] as [String: Any],
        ] as [String: Any])
        for delay in retryDelays + [nil] as [TimeInterval?] {
            let (bytes, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return try await Self.read(bytes) }
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            let daily = String(decoding: data, as: UTF8.self).contains("per-day")
            guard status == 429 && !daily || status >= 500, let delay else { throw Self.error(status: status, body: data) }
            try await Task.sleep(for: .seconds(delay))
        }
        throw Self.busy
    }

    private func request(_ path: String, timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(url: Self.base.appendingPathComponent(path), timeoutInterval: timeout)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private static func read(_ bytes: URLSession.AsyncBytes) async throws -> Data {
        var text = "", finish: String?
        // Las líneas que empiezan por «:» solo mantienen viva la conexión.
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let payload = Data(line.dropFirst(5).utf8)
            guard let event = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { continue }
            if let problem = event["error"] as? [String: Any] { throw error(status: problem["code"] as? Int ?? 0, body: payload) }
            guard let choice = (event["choices"] as? [[String: Any]])?.first else { continue }
            text += (choice["delta"] as? [String: Any])?["content"] as? String ?? ""
            finish = choice["finish_reason"] as? String ?? finish
        }
        switch finish {
        case "stop": break
        case "length": throw ToolError(message: "La lista salió demasiado larga. Pide menos canciones.")
        case nil: throw ToolError(message: "Se cortó la conexión con OpenRouter. Vuelve a intentarlo.")
        default: throw ToolError(message: "El modelo no pudo terminar la lista. Vuelve a intentarlo.")
        }
        // Algunos modelos envuelven el JSON en texto o en un bloque de código.
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            throw ToolError(message: "El modelo no devolvió ninguna lista. Vuelve a intentarlo.")
        }
        return Data(text[start...end].utf8)
    }

    private static let busy = ToolError(message: "Los modelos gratis están saturados ahora mismo. Vuelve a intentarlo en unos minutos.")

    /// Mensaje claro para los fallos que el usuario puede arreglar.
    static func error(status: Int, body: Data) -> ToolError {
        let raw = String(decoding: body, as: UTF8.self)
        let text = ((try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? ""
        if status == 401 { return ToolError(message: "La clave de OpenRouter no es válida. Revísala o crea otra.") }
        if status == 402 { return ToolError(message: "Tu cuenta de OpenRouter tiene el saldo en negativo, y así tampoco deja usar los modelos gratis.") }
        if raw.contains("per-day") { return ToolError(message: "Ya usaste las peticiones gratis de hoy en OpenRouter. Mañana vuelves a tener.") }
        if raw.localizedCaseInsensitiveContains("data policy") {
            return ToolError(message: "Tu cuenta de OpenRouter no permite los modelos gratis. Actívalos en openrouter.ai/settings/privacy.")
        }
        if status == 429 || status >= 500 { return busy }
        return ToolError(message: text.isEmpty ? "OpenRouter respondió con un error (\(status))" : "OpenRouter: \(text)")
    }
}
