import Foundation

struct Artist: Identifiable, Hashable {
    let id: Int64
    var name: String
    var songCount: Int = 0
}

struct Tag: Identifiable, Hashable {
    let id: Int64
    var name: String

    /// Etiqueta automática "agregado-reciente".
    static let recentID: Int64 = 9998
}

struct Song: Identifiable, Hashable {
    let id: Int64
    var ytid: String
    var folder: String
    var name: String
    var duration: Int
    var start: Double?
    var end: Double?
    /// Ajuste de velocidad en puntos porcentuales (−50…+50).
    var speed: Int
    var durationOriginal: String
    var createdAt: Date
    var playCount: Int
    var cantante: String?
    var compositor: String?
    var note: String?
    var coverZoom: Double
    /// Tempo estimado (nil si aún no se ha analizado).
    var bpm: Double?
    /// Tonalidad estimada en notación corta ("Am", "C"…).
    var musicalKey: String?
    /// La canción suena hasta su final y la siguiente entra justo después, sin mezclarse con ella.
    var noCrossfade = false
    /// La canción entra cuando la anterior llega a su final, sin mezclarse con ella.
    var noCrossfadeIn = false
    /// El tempo lo marcó el usuario a mano: los nuevos análisis no lo cambian.
    var bpmManual = false
    /// Sonoridad medida en LUFS (nil si aún no se ha medido). Con ella el deck nivela el volumen.
    var loudness: Double?
    /// Fragmento de Hora Loca puesto a mano (nil: lo propone la app).
    var partyStart: Double?
    var partyEnd: Double?
    var artists: [Artist] = []
    var tags: [Tag] = []

    var fileURL: URL { Paths.musicDir.appendingPathComponent(folder).appendingPathComponent("\(ytid).mp3") }

    var artistNames: String { artists.map(\.name).joined(separator: ", ") }

    /// "A, B con Cantante"
    var artistsJoined: String {
        let base = artistNames
        if let c = cantante, !c.isEmpty { return base.isEmpty ? "con \(c)" : "\(base) con \(c)" }
        return base
    }

    /// Para ordenar: las canciones sin analizar van al principio.
    var bpmValue: Double { bpm ?? 0 }
    var keyValue: String { musicalKey.flatMap { TrackAnalysis.camelot(for: $0) }.map { $0.count == 2 ? "0" + $0 : $0 } ?? "" }
    var bpmText: String { bpm.map { String(format: "%.0f", $0) } ?? "–" }
    /// "8A · Am"
    var keyText: String {
        guard let musicalKey else { return "–" }
        return TrackAnalysis.camelot(for: musicalKey).map { "\($0) · \(musicalKey)" } ?? musicalKey
    }

    var isRecent: Bool { tags.contains { $0.id == Tag.recentID } }
    var hasNote: Bool { !(note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var searchKey: String { (name + " " + artistsJoined).normalizedForSearch }

    var durationText: String {
        durationOriginal.isEmpty ? Song.format(seconds: Double(duration)) : durationOriginal
    }

    var youtubeURL: URL? { URL(string: "https://music.youtube.com/watch?v=\(ytid)") }

    /// Descargada de Apple Music (app Electron antigua): su identificador es el número del catálogo de
    /// Apple, de hasta 10 cifras. Los MP3 importados llevan 13 cifras de fecha más letras, y los de YouTube 11 caracteres.
    var isAppleMusic: Bool { (1...10).contains(ytid.count) && ytid.allSatisfy { $0.isASCII && $0.isNumber } }

    /// Segundos enteros que muestra `format(seconds:)`.
    static func wholeSeconds(_ seconds: Double) -> Int { max(0, Int(seconds.rounded())) }

    static func format(seconds: Double) -> String {
        let s = wholeSeconds(seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// Tramo de una canción que suena en la Hora Loca, en segundos del archivo.
struct SongClip: Hashable {
    var start: Double
    var end: Double
    /// Duración de la mezcla con que termina (nil: la de Ajustes).
    var fade: Double?

    var length: Double { max(0, end - start) }

    init(start: Double, end: Double, fade: Double? = nil) {
        self.start = start
        self.end = end
        self.fade = fade
    }

    /// Forma en que se guarda con la cola: inicio, fin y, si la tiene, la mezcla.
    var saved: [Double] { [start, end] + (fade.map { [$0] } ?? []) }

    init?(saved: [Double]) {
        guard saved.count >= 2, saved[0] >= 0, saved[1] > saved[0] else { return nil }
        self.init(start: saved[0], end: saved[1], fade: saved.count > 2 ? saved[2] : nil)
    }
}

struct Playlist: Identifiable, Hashable {
    let id: Int64
    var name: String
    var songCount: Int
    var createdAt: Date
}

struct HistoryEntry: Identifiable, Hashable {
    let id: Int64
    let song: Song
    let playedAt: Date
}

/// Canción que sonó en la sesión actual (no se guarda al cerrar la app).
struct SessionPlay: Identifiable, Hashable {
    let id = UUID()
    let songID: Int64
    let at: Date
}

extension String {
    /// Minúsculas y sin acentos, para búsquedas.
    var normalizedForSearch: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es")).lowercased()
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfEmpty: String? { trimmed.isEmpty ? nil : trimmed }
}

enum Paths {
    static let fm = FileManager.default

    static let appSupport: URL = {
        // -testDataDir <carpeta>: las pruebas automáticas trabajan sobre una copia, nunca sobre los datos reales.
        if let test = UserDefaults.standard.string(forKey: "testDataDir"), !test.isEmpty {
            let url = URL(fileURLWithPath: test)
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let url = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SalsamaniaNative")
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let database = appSupport.appendingPathComponent("salsamania.sqlite")

    private static func dir(_ name: String) -> URL {
        let url = appSupport.appendingPathComponent(name)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let covers = dir("covers")
    static let peaks = dir("peaks")
    static let backups = dir("db-backups")

    /// Carpeta de música, compartida con la app Electron.
    static var musicDir: URL {
        if let custom = UserDefaults.standard.string(forKey: "musicDir"), !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return fm.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("SalsamaniaLibrary")
    }

    /// Datos de la app Electron original.
    static let legacyAppSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("salsamania")

    static func binary(_ name: String) -> URL? {
        // yt-dlp va en su versión ya descomprimida (una carpeta con el ejecutable y sus bibliotecas):
        // arranca en décimas de segundo. La de un solo archivo se descomprimía en cada uso y tardaba unos 6 s.
        if name == "yt-dlp", let url = Bundle.main.url(forResource: "yt-dlp_macos", withExtension: nil, subdirectory: "bin/yt-dlp-dist"),
           fm.isExecutableFile(atPath: url.path) {
            return url
        }
        if let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "bin"), fm.isExecutableFile(atPath: url.path) {
            return url
        }
        for dir in ["/opt/homebrew/bin", "/usr/local/bin"] {
            let path = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }
}

enum SQLDate {
    /// Formato de Sequelize: `2025-04-28 14:56:48.930 +00:00`
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS xxx"
        return f
    }()

    static func string(_ date: Date = Date()) -> String { formatter.string(from: date) }

    static func date(_ string: String?) -> Date {
        // Una fecha ilegible no debe hacer pasar la canción por recién agregada.
        guard let string, let d = formatter.date(from: string) else { return .distantPast }
        return d
    }
}
