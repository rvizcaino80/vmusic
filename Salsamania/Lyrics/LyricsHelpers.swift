import Foundation

/// Aísla la pista vocal de una canción.
protocol VocalSeparator {
    var isAvailable: Bool { get }
    /// Devuelve la voz en un archivo temporal (16 kHz mono si hay ffmpeg). Quien llama lo borra.
    func separate(url: URL, duration: TimeInterval) async throws -> URL
}

/// Separación con Demucs (`htdemucs`, solo el stem de voz) como proceso auxiliar.
/// Solo está disponible si hay un ejecutable `demucs` en el bundle o en Homebrew.
struct DemucsSeparator: VocalSeparator {
    var isAvailable: Bool { Paths.binary("demucs") != nil }

    func separate(url: URL, duration: TimeInterval) async throws -> URL {
        let demucs = try Tools.require("demucs")
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("salsamania-voz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let output = try await Tools.run(demucs, ["-n", "htdemucs", "--two-stems", "vocals", "-o", work.path, url.path],
                                         timeout: max(120, duration * 3))
        let vocals = work.appendingPathComponent("htdemucs").appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            .appendingPathComponent("vocals.wav")
        guard output.status == 0, FileManager.default.fileExists(atPath: vocals.path) else {
            try? FileManager.default.removeItem(at: work)
            throw ToolError(message: "Demucs no pudo separar la voz: \(output.stderr.suffix(200))")
        }
        // 16 kHz mono es el formato que espera Whisper.
        let result = FileManager.default.temporaryDirectory.appendingPathComponent("salsamania-voz-\(UUID().uuidString).wav")
        if let ffmpeg = Paths.binary("ffmpeg"),
           let converted = try? await Tools.run(ffmpeg, ["-y", "-i", vocals.path, "-ac", "1", "-ar", "16000", result.path]), converted.status == 0 {
            try? FileManager.default.removeItem(at: work)
            return result
        }
        try FileManager.default.moveItem(at: vocals, to: result)
        try? FileManager.default.removeItem(at: work)
        return result
    }
}

/// Etapa 4: alinea un texto conocido con el audio. Ignora los tiempos del LRC y usa solo su texto.
protocol ForcedAligner {
    var isAvailable: Bool { get }
    func align(audio: URL, lines: [String], language: String?, duration: TimeInterval) async throws -> [LyricLine]
}

/// Alineador `stable-ts` como proceso auxiliar (`lyrics-aligner`), con contrato JSON por stdin y stdout.
/// Ver `scripts/lyrics-aligner/`.
final class ProcessAligner: ForcedAligner {
    /// Tras una caída del proceso, la etapa 4 queda desactivada hasta reiniciar la app.
    private var disabled = false
    private let lock = NSLock()

    var isAvailable: Bool {
        lock.lock(); defer { lock.unlock() }
        return !disabled && Paths.binary("lyrics-aligner") != nil
    }

    private func disable() {
        lock.lock(); defer { lock.unlock() }
        disabled = true
    }

    private struct Request: Encodable {
        let audioPath: String
        let language: String?
        let lines: [String]
    }

    struct Response: Decodable {
        struct Word: Decodable { let w: String; let s: Double; let e: Double; let p: Double? }
        struct Line: Decodable { let index: Int; let start: Double; let end: Double; let words: [Word]? }
        let lines: [Line]
        let ok: Bool
    }

    func align(audio: URL, lines: [String], language: String?, duration: TimeInterval) async throws -> [LyricLine] {
        guard let binary = Paths.binary("lyrics-aligner") else { throw ToolError(message: "Falta el alineador") }
        let input = try JSONEncoder().encode(Request(audioPath: audio.path, language: language, lines: lines))
        do {
            // Límite: tres veces la duración de la canción.
            let output = try await Self.run(binary, input: input, timeout: max(60, duration * 3))
            let response = try JSONDecoder().decode(Response.self, from: output)
            guard response.ok else { throw ToolError(message: "El alineador no pudo alinear la letra") }
            return try Self.validate(response, lines: lines, duration: duration)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !(error is AlignmentRejected) { disable() }
            throw error
        }
    }

    struct AlignmentRejected: Error, LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Los tiempos deben ser monótonos y caer dentro de la canción.
    static func validate(_ response: Response, lines: [String], duration: TimeInterval) throws -> [LyricLine] {
        let byIndex = Dictionary(response.lines.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [LyricLine] = []
        var previous = 0.0
        for (index, text) in lines.enumerated() {
            guard let line = byIndex[index] else { throw AlignmentRejected(reason: "alineación: falta la línea \(index + 1)") }
            guard line.start >= previous - 0.05, line.end >= line.start, line.start <= duration + 1 else {
                throw AlignmentRejected(reason: "alineación: tiempos fuera de orden en la línea \(index + 1)")
            }
            let probabilities = (line.words ?? []).compactMap(\.p)
            let mean = probabilities.isEmpty ? nil : probabilities.reduce(0, +) / Double(probabilities.count)
            let confidence = mean.map { $0 < 0.3 ? 0.3 : min(1, $0) }
            result.append(LyricLine(id: index, start: max(0, line.start), end: min(duration, line.end), text: text, confidence: confidence))
            previous = line.start
        }
        // Un alineador sin voz que seguir amontona las líneas en el mismo instante.
        let distinct = Set(result.map { Int($0.start * 2) }).count
        guard result.count < 4 || Double(distinct) >= 0.5 * Double(result.count) else {
            throw AlignmentRejected(reason: "alineación: líneas amontonadas")
        }
        return result
    }

    private static func run(_ executable: URL, input: Data, timeout: TimeInterval) async throws -> Data {
        let process = Process()
        let cancelled = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    process.executableURL = executable
                    let stdin = Pipe(), stdout = Pipe()
                    process.standardInput = stdin
                    process.standardOutput = stdout
                    process.standardError = FileHandle.nullDevice
                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: ToolError(message: "No se pudo ejecutar el alineador: \(error.localizedDescription)"))
                        return
                    }
                    var timedOut = false
                    let killer = DispatchWorkItem { timedOut = true; process.terminate() }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                    stdin.fileHandleForWriting.write(input)
                    try? stdin.fileHandleForWriting.close()
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    killer.cancel()
                    if cancelled.value {
                        continuation.resume(throwing: CancellationError())
                    } else if timedOut {
                        continuation.resume(throwing: ToolError(message: "El alineador excedió el tiempo límite"))
                    } else if process.terminationStatus != 0 {
                        continuation.resume(throwing: ToolError(message: "El alineador terminó con error \(process.terminationStatus)"))
                    } else {
                        continuation.resume(returning: data)
                    }
                }
            }
        } onCancel: {
            cancelled.value = true
            if process.isRunning { process.terminate() }
        }
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return flag }
            set { lock.lock(); flag = newValue; lock.unlock() }
        }
    }
}
