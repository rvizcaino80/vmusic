import Foundation

/// Bloqueo temporal de YouTube («Sign in to confirm you're not a bot»): a ratos rechaza las peticiones
/// hechas sin cuenta, aunque el vídeo esté bien. Va y viene, así que esperar y repetir suele bastar.
struct YouTubeBlock: Error, LocalizedError {
    var errorDescription: String? {
        "YouTube está bloqueando la app por ahora. Suele pasarse solo: vuelve a intentarlo en unos minutos."
    }

    /// Segundos de espera antes de cada reintento, cada vez más largos para no agravar el bloqueo.
    static let delays: [TimeInterval] = [20, 60, 180]

    /// «not a bot» y no «Sign in to confirm»: los vídeos con límite de edad empiezan igual y ahí reintentar no sirve.
    static func matches(_ stderr: String) -> Bool {
        stderr.range(of: "not a bot", options: .caseInsensitive) != nil
    }

    /// Error de una ejecución fallida de yt-dlp: el bloqueo se reconoce en la salida completa, antes de recortarla.
    static func error(stderr: String, limit: Int, fallback: String) -> Error {
        if matches(stderr) { return YouTubeBlock() }
        let detail = stderr.trimmed
        return ToolError(message: detail.isEmpty ? fallback : String(detail.suffix(limit)))
    }

    /// Un reintento pendiente: cuál es y a qué hora se hace.
    struct Retry: Equatable {
        var number: Int
        var at: Date
    }

    /// Ejecuta la operación y, solo si YouTube la bloquea, espera y la repite.
    /// `onRetry` recibe el reintento al empezar la espera y nil al terminarla; si lanza un error, se abandona.
    static func retrying<T>(delays: [TimeInterval] = delays,
                            sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                            onRetry: (Retry?) async throws -> Void = { _ in },
                            operation: () async throws -> T) async throws -> T {
        for (index, delay) in delays.enumerated() {
            do {
                return try await operation()
            } catch is YouTubeBlock {
                try await onRetry(Retry(number: index + 1, at: Date().addingTimeInterval(delay)))
                try await sleep(delay)
                try await onRetry(nil)
            }
        }
        return try await operation()
    }
}
