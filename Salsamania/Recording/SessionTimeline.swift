import Foundation

/// Qué sonó en cada momento de un video grabado: para cada tramo, el segundo del video y la posición en el archivo de la
/// canción. De aquí salen los capítulos y los subtítulos. Los tiempos son los del sonido dentro del video.
struct SessionTimeline: Codable, Equatable {
    struct Track: Codable, Equatable {
        let id: Int64
        let title: String
        let artists: String
        let file: String
    }

    struct Point: Codable, Equatable {
        var time: Double
        var position: Double
    }

    /// Tramo seguido de una canción: sin saltos ni pausas. Entre dos puntos la velocidad es constante.
    struct Span: Codable, Equatable {
        /// Número de la carga en el deck, en el orden en que empezaron a sonar. Pausar o saltar no lo cambia.
        let visit: Int
        let song: Int64
        var points: [Point]

        var start: Double { points.first?.time ?? 0 }
        var end: Double { points.last?.time ?? 0 }

        /// Segundos del video en que suena el trozo `from`…`to` del archivo; nil si no suena en este tramo.
        func times(from: Double, to: Double) -> ClosedRange<Double>? {
            guard let first = points.first, let last = points.last else { return nil }
            let a = max(from, first.position), b = min(to, last.position)
            guard a < b else { return nil }
            let start = time(at: a), end = time(at: b)
            return start < end ? start...end : nil
        }

        private func time(at position: Double) -> Double {
            guard let index = points.firstIndex(where: { $0.position >= position }) else { return end }
            guard index > 0 else { return points[0].time }
            let a = points[index - 1], b = points[index]
            return a.time + (b.time - a.time) * (position - a.position) / (b.position - a.position)
        }
    }

    private(set) var tracks: [Track] = []
    private(set) var spans: [Span] = []

    func track(_ id: Int64) -> Track? { tracks.first { $0.id == id } }

    /// Va anotando lo que hace cada deck. Se le informa unas 30 veces por segundo y solo guarda los cambios.
    struct Tracker {
        private struct Open {
            let span: Int
            /// Velocidad con que se espera que avance desde el último cambio.
            var rate: Double
        }

        private(set) var timeline = SessionTimeline()
        private var open: [Int: Open] = [:]
        private var visits: [Int: (number: Int, song: Int64)] = [:]
        private var lastVisit = 0

        /// Diferencia con lo previsto que se toma como un salto, y la que se corrige con un punto nuevo.
        static let jump = 0.25, drift = 0.03

        /// `track` es la canción cargada en el deck (nil si está vacío) y `time` el segundo del video en que se oye `position`.
        mutating func observe(deck: Int, time: Double, track: Track?, position: Double, rate: Double, sounding: Bool) {
            guard let track else {
                open[deck] = nil
                visits[deck] = nil
                return
            }
            guard sounding else {
                open[deck] = nil
                return
            }
            if visits[deck]?.song != track.id {
                lastVisit += 1
                visits[deck] = (lastVisit, track.id)
                open[deck] = nil
                if timeline.track(track.id) == nil { timeline.tracks.append(track) }
            }
            let now = Point(time: time, position: position)
            guard var current = open[deck], let last = timeline.spans[current.span].points.last else { return start(deck, at: now, rate: rate) }
            guard time > last.time else { return }
            let step = position - last.position
            guard abs(step - (time - last.time) * rate) <= Self.jump, step >= -Self.drift else { return start(deck, at: now, rate: rate) }
            let point = Point(time: time, position: max(position, last.position))
            let count = timeline.spans[current.span].points.count
            if count >= 2 {
                let anchor = timeline.spans[current.span].points[count - 2]
                if abs(anchor.position + (time - anchor.time) * current.rate - point.position) <= Self.drift {
                    timeline.spans[current.span].points[count - 1] = point
                    return
                }
            }
            timeline.spans[current.span].points.append(point)
            current.rate = rate
            open[deck] = current
        }

        private mutating func start(_ deck: Int, at point: Point, rate: Double) {
            guard let visit = visits[deck] else { return }
            timeline.spans.append(Span(visit: visit.number, song: visit.song, points: [point]))
            open[deck] = Open(span: timeline.spans.count - 1, rate: rate)
        }
    }
}

// MARK: - Capítulos

extension SessionTimeline {
    struct Chapter: Equatable {
        var time: Int
        let song: Int64
    }

    /// Reglas de YouTube: al menos tres capítulos, de 10 segundos o más, y el primero en 0:00.
    static let minChapters = 3, minChapterSeconds = 10

    /// Canción principal en cada momento, desde que entra. En una mezcla manda la que entra; en una pausa sigue la que sonaba.
    func songRuns(end: Double) -> [(time: Double, song: Int64)] {
        let edges = Set(spans.flatMap { [$0.start, $0.end] }.map { min(max($0, 0), end) }).sorted()
        var runs: [(time: Double, song: Int64)] = []
        for (a, b) in zip(edges, edges.dropFirst()) {
            let middle = (a + b) / 2
            guard let main = spans.filter({ $0.start <= middle && $0.end >= middle }).max(by: { $0.visit < $1.visit }) else { continue }
            if runs.last?.song != main.song { runs.append((a, main.song)) }
        }
        return runs
    }

    /// Un capítulo por canción. Los tramos de menos de 10 segundos se quedan dentro del anterior (o del siguiente, si es el primero).
    func chapters(end: Double) -> [Chapter] {
        var list = songRuns(end: end).map { Chapter(time: Int($0.time), song: $0.song) }
        guard !list.isEmpty else { return [] }
        list[0].time = 0
        while list.count > 1, let index = list.indices.first(where: { (($0 + 1 < list.count ? list[$0 + 1].time : Int(end)) - list[$0].time) < Self.minChapterSeconds }) {
            list.remove(at: index)
            list[0].time = 0
            // Al quitar el de en medio pueden quedar seguidos dos tramos de la misma canción.
            if index > 0, index < list.count, list[index].song == list[index - 1].song { list.remove(at: index) }
        }
        return list
    }

    func chapterText(_ chapters: [Chapter]) -> String {
        chapters.map { chapter in
            let track = track(chapter.song)
            let parts = [track.map { Self.clean(Metadata.cleanTitle($0.title)) }, track.map { Self.clean($0.artists) }].compactMap { $0?.nilIfEmpty }
            return RecordingLogic.clock(chapter.time) + " " + parts.joined(separator: " - ") + "\n"
        }.joined()
    }

    /// En una sola línea y sin los signos que YouTube no admite en la descripción.
    private static func clean(_ text: String) -> String {
        text.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: "<>")))
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

// MARK: - Letras

extension SessionTimeline {
    struct Lyrics {
        let lines: [LyricLine]
        /// Ajuste manual, en segundos del archivo.
        var offset = 0.0

        /// Solo la letra con tiempos fiables. La de «Sincronización aproximada» no coincidió con el audio: vale si el usuario la ajustó.
        init?(_ lyrics: SyncedLyrics?, offset: Double) {
            guard let lyrics, !lyrics.lines.isEmpty, lyrics.source != .lrclibRaw || offset != 0 else { return nil }
            lines = lyrics.lines.sorted { $0.start < $1.start }
            self.offset = offset
        }
    }

    /// Subtítulo, en milisegundos del video.
    struct Cue: Equatable {
        let start: Int
        var end: Int
        let text: String
        let song: Int64
    }

    /// Tiempo máximo de una línea en pantalla, y el mínimo para que valga la pena mostrarla.
    private static let maxLine = 10.0, minCue = 0.5

    /// Trozo del archivo en que se muestra cada línea.
    private static func windows(_ lyrics: Lyrics) -> [(from: Double, to: Double, text: String)] {
        lyrics.lines.enumerated().compactMap { index, line in
            let text = clean(line.text)
            guard !text.isEmpty, text != "♪" else { return nil }
            let next = index + 1 < lyrics.lines.count ? lyrics.lines[index + 1].start : .infinity
            // Sin final conocido, lo que se tarda en cantarla o leerla con calma.
            let length = line.end.map { max(1, $0 - line.start) } ?? min(8, 2.5 + Double(text.count) * 0.09)
            return (line.start + lyrics.offset, min(next, line.start + min(maxLine, length)) + lyrics.offset, text)
        }
    }

    /// Momentos en que no se muestra la letra de cada carga: en una mezcla se cambia a la que entra a mitad del crossfade,
    /// cuando la que sale ya va por la mitad de su volumen.
    private func hidden() -> [Int: [ClosedRange<Double>]] {
        var result: [Int: [ClosedRange<Double>]] = [:]
        for (visit, own) in Dictionary(grouping: spans, by: \.visit) {
            for (other, later) in Dictionary(grouping: spans.filter { $0.visit > visit }, by: \.visit) {
                let shared = own.flatMap { a in later.compactMap { b in
                    let from = max(a.start, b.start), to = min(a.end, b.end)
                    return from < to ? from...to : nil
                } }.sorted { $0.lowerBound < $1.lowerBound }
                var left = shared.reduce(0) { $0 + $1.upperBound - $1.lowerBound } / 2
                for piece in shared {
                    let change = piece.lowerBound + min(left, piece.upperBound - piece.lowerBound)
                    left -= change - piece.lowerBound
                    if change > piece.lowerBound { result[other, default: []].append(piece.lowerBound...change) }
                    if change < piece.upperBound { result[visit, default: []].append(change...piece.upperBound) }
                }
            }
        }
        return result
    }

    func cues(lyrics: [Int64: Lyrics], end: Double) -> [Cue] {
        let hidden = hidden(), windows = lyrics.mapValues(Self.windows)
        var cues: [Cue] = []
        for span in spans {
            for line in windows[span.song] ?? [] {
                guard let times = span.times(from: line.from, to: line.to) else { continue }
                var from = max(0, times.lowerBound), to = min(end, times.upperBound)
                for block in hidden[span.visit] ?? [] where block.lowerBound < to && block.upperBound > from {
                    // Queda el lado más largo de los dos que deja el corte.
                    if block.lowerBound - from > to - block.upperBound { to = block.lowerBound } else { from = block.upperBound }
                }
                guard to - from >= Self.minCue else { continue }
                cues.append(Cue(start: Int((from * 1000).rounded()), end: Int((to * 1000).rounded()), text: line.text, song: span.song))
            }
        }
        cues.sort { $0.start < $1.start }
        for index in cues.indices.dropLast() { cues[index].end = min(cues[index].end, cues[index + 1].start) }
        return cues.filter { Double($0.end - $0.start) / 1000 >= Self.minCue }
    }

    static func srt(_ cues: [Cue]) -> String {
        func stamp(_ ms: Int) -> String { String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000) }
        return cues.enumerated().map { "\($0 + 1)\n\(stamp($1.start)) --> \(stamp($1.end))\n\($1.text)\n\n" }.joined()
    }
}
