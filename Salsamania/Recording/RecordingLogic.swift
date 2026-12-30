import Foundation

/// Reglas de la grabación de sesiones que no necesitan ni ventana ni audio, para poder probarlas.
enum RecordingLogic {
    static let videoWidth = 1920, videoHeight = 1080
    static let fps = 30
    static let videoBitRate = 8_000_000, audioBitRate = 256_000
    /// Alto mínimo de la ventana principal (ver `SalsamaniaApp`).
    static let minContentHeight: CGFloat = 680
    /// Espacio que tiene que quedar libre: con menos no se empieza, y con menos del segundo se para y se guarda.
    static let minFreeToStart: Int64 = 2_000_000_000
    static let minFreeToContinue: Int64 = 700_000_000

    /// Mayor tamaño 16:9 exacto del contenido de la ventana (sin barra de título) que cabe en `available`.
    /// nil si la pantalla es demasiado pequeña para la ventana principal.
    static func contentSize(available: CGSize, titleBar: CGFloat) -> CGSize? {
        let units = min((available.width / 16).rounded(.down), ((available.height - titleBar) / 9).rounded(.down))
        let size = CGSize(width: units * 16, height: units * 9)
        return size.height >= minContentHeight ? size : nil
    }

    /// Marco de la ventana: centrado a lo ancho y pegado arriba del área libre.
    static func windowFrame(content: CGSize, titleBar: CGFloat, in area: CGRect) -> CGRect {
        let height = content.height + titleBar
        return CGRect(x: (area.midX - content.width / 2).rounded(), y: area.maxY - height, width: content.width, height: height)
    }

    /// «Cumple de Jane 2026-12-31 21.30»; sin nombre de evento, «Salsamanía 2026-12-31 21.30».
    static func defaultName(session: String, date: Date, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd HH.mm"
        return (session.nilIfEmpty ?? "Salsamanía") + " " + format.string(from: date)
    }

    /// Archivo donde se guarda, sin caracteres que el Finder no admite y sin pisar uno que ya exista.
    static func fileURL(folder: URL, name: String, exists: (URL) -> Bool) -> URL {
        var clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-").trimmed
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.lowercased().hasSuffix(".mp4") { clean = String(clean.dropLast(4)) }
        // El disco admite nombres de hasta 255 bytes, y una letra con tilde puede ocupar tres.
        while clean.decomposedStringWithCanonicalMapping.utf8.count > 230 { clean.removeLast() }
        clean = clean.trimmed.nilIfEmpty ?? "Salsamanía"
        var url = folder.appendingPathComponent(clean + ".mp4"), number = 2
        while exists(url) {
            url = folder.appendingPathComponent("\(clean) \(number).mp4")
            number += 1
        }
        return url
    }

    /// Segundo del video en que termina. `stop` es cuando se pidió parar; lo ya escrito en el archivo (`written`) no se
    /// puede quitar, y no puede pasar de lo que se ha recibido (`received`).
    static func end(stop: Double, written: Double, received: Double) -> Double { min(received, max(written, stop)) }

    /// Volumen (0…1) en el segundo `time` de un archivo que termina en `end` bajando durante `length`.
    static func fadeGain(at time: Double, end: Double, length: Double) -> Float {
        guard length > 0 else { return 1 }
        return Float(min(1, max(0, (end - time) / length)))
    }

    /// La música se acabó sola: terminó una canción hace poco y no queda nada sonando, cargado ni en cola.
    /// Vaciar la cola o los decks a mano no cuenta.
    static func musicEnded(sounding: Bool, decksEmpty: Bool, queueEmpty: Bool, sinceLastSongEnded: Double?) -> Bool {
        guard let since = sinceLastSongEnded, since < 5 else { return false }
        return !sounding && decksEmpty && queueEmpty
    }

    static func seconds(forBytes bytes: Int64) -> Double { Double(max(0, bytes)) * 8 / Double(videoBitRate + audioBitRate) }

    /// «3 h», «2 h 30 min», «45 min».
    static func describe(space bytes: Int64) -> String {
        let minutes = Int(seconds(forBytes: bytes - minFreeToContinue) / 60)
        if minutes < 60 { return "\(max(0, minutes)) min" }
        let rest = minutes % 60 / 10 * 10
        return minutes >= 600 || rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    /// «4:05», «1:02:33».
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return s < 3600 ? String(format: "%d:%02d", s / 60, s % 60) : String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}
