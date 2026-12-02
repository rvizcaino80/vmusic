import AVFoundation

/// Registro de diagnóstico del audio de los decks, en `audio-log.txt` dentro de la carpeta de datos.
/// Sirve para investigar canciones que suenan más agudas o rápidas de lo normal: guarda el formato de cada
/// archivo, cómo quedó conectado y la velocidad real a la que avanza la reproducción.
enum AudioLog {
    static let url = Paths.appSupport.appendingPathComponent("audio-log.txt")
    private static let maxBytes = 2_000_000
    private static let queue = DispatchQueue(label: "salsamania.audiolog", qos: .utility)
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func write(_ message: String) {
        let line = "\(stamp.string(from: Date())) \(message)\n"
        queue.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
                // Se conserva el registro anterior y se empieza uno nuevo.
                let old = url.deletingPathExtension().appendingPathExtension("old.txt")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    static func describe(_ format: AVAudioFormat?) -> String {
        guard let format else { return "—" }
        return "\(Int(format.sampleRate)) Hz \(format.channelCount) ch"
    }
}
