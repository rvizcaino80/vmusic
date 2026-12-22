import Foundation

/// Convierte un `.lrc` en líneas con tiempo y viceversa.
enum LRCParser {
    /// Lee un LRC. Aplica la etiqueta `[offset:]`, expande las líneas con varias marcas y descarta
    /// las líneas sin texto (pausas instrumentales).
    static func parse(_ text: String) -> [LyricLine] {
        var offset = 0.0
        var entries: [(time: Double, text: String, order: Int)] = []
        var order = 0
        for rawLine in text.components(separatedBy: .newlines) {
            var rest = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []
            // Una línea puede empezar con varias marcas seguidas: [00:12.00][01:30.00]texto
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = parseTime(tag) {
                    times.append(time)
                } else if let value = metadata(tag, key: "offset"), let ms = Double(value) {
                    // Milisegundos; un valor positivo adelanta la letra.
                    offset = ms / 1000
                } else if times.isEmpty, !isMetadata(tag) {
                    break
                }
                rest = rest[rest.index(after: close)...]
            }
            guard !times.isEmpty else { continue }
            // Marcas por palabra del formato ampliado (<00:12.50>): se quitan, v1 no hace karaoke.
            let content = stripWordTags(String(rest)).trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { continue }
            for time in times {
                entries.append((time, content, order))
                order += 1
            }
        }
        entries.sort { $0.time != $1.time ? $0.time < $1.time : $0.order < $1.order }
        return entries.enumerated().map { index, entry in
            LyricLine(id: index, start: max(0, entry.time - offset), end: nil, text: entry.text, confidence: nil)
        }
    }

    /// Texto sin tiempos: una línea por verso.
    static func parsePlain(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func serialize(_ lines: [LyricLine], offset: TimeInterval = 0) -> String {
        lines.map { "[\(timeTag(max(0, $0.start + offset)))]\($0.text)" }.joined(separator: "\n") + "\n"
    }

    static func timeTag(_ seconds: Double) -> String {
        let hundredths = Int((seconds * 100).rounded())
        return String(format: "%02d:%02d.%02d", hundredths / 6000, (hundredths / 100) % 60, hundredths % 100)
    }

    /// `mm:ss`, `mm:ss.xx`, `mm:ss.xxx` o `mm:ss:xx`.
    private static func parseTime(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, let minutes = Int(parts[0]), minutes >= 0 else { return nil }
        if parts.count == 3 {
            guard let seconds = Int(parts[1]), let fraction = Int(parts[2]), parts[2].count <= 3 else { return nil }
            return Double(minutes) * 60 + Double(seconds) + Double(fraction) / pow(10, Double(parts[2].count))
        }
        guard let seconds = Double(parts[1].replacingOccurrences(of: ",", with: ".")), seconds >= 0, seconds < 60 else { return nil }
        return Double(minutes) * 60 + seconds
    }

    private static func metadata(_ tag: Substring, key: String) -> String? {
        guard let colon = tag.firstIndex(of: ":"), tag[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == key else { return nil }
        return tag[tag.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }

    private static func isMetadata(_ tag: Substring) -> Bool {
        guard let colon = tag.firstIndex(of: ":") else { return false }
        let key = tag[..<colon]
        return !key.isEmpty && key.allSatisfy { $0.isLetter || $0 == "#" }
    }

    private static func stripWordTags(_ text: String) -> String {
        guard text.contains("<") else { return text }
        return text.replacingOccurrences(of: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "  ", with: " ")
    }
}
