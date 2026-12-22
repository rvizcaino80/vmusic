import CryptoKit
import Foundation

/// Lo que se guarda de cada pista. Cada pista se procesa una sola vez; la interfaz solo lee esto.
struct LyricsCacheEntry: Codable, Equatable {
    var pipelineVersion: Int = LyricsCache.pipelineVersion
    var lyrics: SyncedLyrics?
    var instrumental = false
    /// Letra sin tiempos de LRCLIB, por si más adelante hay alineador disponible.
    var plainLyrics: String?
    /// La búsqueda en LRCLIB falló por la red: hay que repetirla cuando haya conexión.
    var needsLookup = false
    /// Ya se intentó corregir los tiempos (con transcripción); no se repite hasta que cambie el algoritmo.
    var correctionAttempted = false
    var savedAt = Date()

    var isEmpty: Bool { lyrics == nil && !instrumental }
}

/// Caché de letras en disco, una por pista, con el hash del archivo como clave.
final class LyricsCache {
    /// Sube cuando cambia el algoritmo: se reprocesan las pistas con origen peor que «corregida».
    static let pipelineVersion = 1

    let directory: URL
    private let lock = NSLock()
    private var offsets: [String: Double]

    init(directory: URL = Paths.appSupport.appendingPathComponent("Lyrics")) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try? Data(contentsOf: directory.appendingPathComponent("offsets.json"))
        offsets = data.flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
    }

    private func url(_ hash: String) -> URL { directory.appendingPathComponent("\(hash).json") }

    func load(_ hash: String) -> LyricsCacheEntry? {
        guard let data = try? Data(contentsOf: url(hash)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LyricsCacheEntry.self, from: data)
    }

    func save(_ entry: LyricsCacheEntry, hash: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entry) else { return }
        try? data.write(to: url(hash), options: .atomic)
    }

    func remove(_ hash: String) { try? FileManager.default.removeItem(at: url(hash)) }

    // El ajuste manual va aparte del resultado automático: reprocesar una pista no lo pierde.

    func offset(_ hash: String) -> Double {
        lock.lock(); defer { lock.unlock() }
        return offsets[hash] ?? 0
    }

    func setOffset(_ value: Double, hash: String) {
        lock.lock()
        if abs(value) < 0.001 { offsets[hash] = nil } else { offsets[hash] = value }
        let data = try? JSONEncoder().encode(offsets)
        lock.unlock()
        try? data?.write(to: directory.appendingPathComponent("offsets.json"), options: .atomic)
    }

    /// SHA-256 del primer MB del archivo más su tamaño. nil si no se puede leer.
    static func fileHash(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1 << 20), !head.isEmpty else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        var hasher = SHA256()
        hasher.update(data: head)
        hasher.update(data: Data("\(size)".utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
