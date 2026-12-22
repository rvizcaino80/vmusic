import Foundation

/// Identifica una pista por su contenido, no por su ruta: sobrevive a mover o renombrar el archivo.
struct TrackFingerprint: Hashable, Codable {
    /// SHA-256 del primer MB del archivo más su tamaño.
    let fileHash: String
    let duration: TimeInterval
    let artist: String
    let title: String
    let album: String?
}

struct LyricLine: Codable, Identifiable, Equatable {
    let id: Int
    /// Segundos desde el inicio del archivo.
    var start: TimeInterval
    var end: TimeInterval?
    let text: String
    /// 0...1; nil si no se midió.
    var confidence: Double?
}

enum LyricsSource: String, Codable {
    case lrclibCorrected, lrclibRaw, forcedAlignment, whisperOnly, userImported

    /// Orden de calidad: las peores que `.lrclibCorrected` se reprocesan cuando cambia el algoritmo.
    var isBelowCorrected: Bool { self == .lrclibRaw || self == .whisperOnly }
}

enum CorrectionMethod: String, Codable { case linear, dtw, none }

struct QualityReport: Codable, Equatable {
    /// Líneas ancla / líneas con texto.
    var matchedRatio: Double
    /// Media del error absoluto sobre las anclas, en segundos.
    var meanError: Double
    /// Pendiente `a` de la regresión.
    var slope: Double
    /// Término `b` de la regresión.
    var intercept: Double
    var method: CorrectionMethod
    var anchors: Int = 0
    /// Anclas descartadas por romper el orden (solo en la corrección por tramos).
    var discarded: Int = 0
    /// Etapa que resolvió la pista.
    var resolvedBy: String = ""
    /// Por qué se rechazaron las etapas anteriores. Es la base para ajustar los umbrales.
    var rejections: [String] = []
}

struct SyncedLyrics: Codable, Equatable {
    var lines: [LyricLine]
    var source: LyricsSource
    var quality: QualityReport?
}

/// Palabra transcrita con su tiempo en el audio real.
struct TimedWord: Codable, Equatable {
    /// Normalizada: minúsculas, sin puntuación ni tildes.
    let text: String
    let start: TimeInterval
    let end: TimeInterval
    let probability: Double
    /// Tal como la escribió el transcriptor, para mostrarla cuando no hay letra.
    var raw: String = ""
}

enum StageResult {
    case accepted(SyncedLyrics)
    case rejected(reason: String, partial: SyncedLyrics?)
}

/// Umbrales de aceptación. Son valores iniciales: se ajustan con el conjunto de prueba.
struct LyricsThresholds {
    var linearMatchedRatio = 0.60
    var linearMeanError = 0.30
    var linearAnchors = 5
    var offsetOnlyAnchors = 3
    var slopeRange = 0.95...1.05
    var piecewiseMatchedRatio = 0.40
    var piecewiseMeanError = 0.35
    var piecewiseAnchors = 6
    var piecewiseDiscarded = 0.20
    /// La alineación solo empareja palabras a menos de esta distancia de su posición esperada.
    var bandSeconds = 30.0
    /// Desfase estimado por cada palabra sin pareja antes de la primera emparejada de una línea.
    var unmatchedWordLead = 0.3
    /// Un ancla a más de esta distancia de lo esperado se considera errónea (mientras sean minoría).
    var outlierSeconds = 1.0

    static let standard = LyricsThresholds()
}

enum LyricsText {
    /// Misma normalización para la letra y para lo transcrito: minúsculas, sin tildes ni puntuación.
    static func normalize(_ word: String) -> String {
        let folded = word.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    static func tokens(_ line: String) -> [String] {
        line.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "—" }).map { normalize(String($0)) }.filter { !$0.isEmpty }
    }

    /// Similitud de Levenshtein normalizada (1 = iguales).
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        if x.isEmpty || y.isEmpty { return 0 }
        var previous = Array(0...y.count)
        var current = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            current[0] = i
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[y.count]) / Double(max(x.count, y.count))
    }
}
