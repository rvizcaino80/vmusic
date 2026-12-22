import Foundation

/// Etapa 3: corrige los tiempos de un LRC con las palabras transcritas del audio real.
/// Empareja palabras, saca un par (tiempo LRC, tiempo real) por línea y corrige con una recta o por tramos.
enum TimingCorrector {
    /// Línea del LRC con pareja suficiente en lo transcrito.
    struct Anchor: Equatable {
        let line: Int
        /// `start` del LRC.
        let x: Double
        /// Tiempo real estimado del inicio de la línea.
        var y: Double
        /// Estimación alternativa, sin las primeras palabras cuando el transcriptor las adelantó
        /// (suele estirar la primera palabra de una frase hacia atrás, dentro del tramo instrumental).
        var alternative: Double?
    }

    struct Alignment {
        /// Para cada línea, índice de la palabra transcrita emparejada con cada token (nil si no tiene pareja).
        var matches: [[Int?]]
        var anchors: [Anchor]
    }

    struct Outcome {
        var result: StageResult
        /// Mejor informe conseguido aunque se rechace, para comparar candidatos.
        var report: QualityReport
    }

    // MARK: Etapa completa

    /// Decide entre corrección lineal y por tramos. Si ninguna pasa los umbrales, rechaza con el motivo.
    static func correct(lines: [LyricLine], words: [TimedWord], thresholds: LyricsThresholds = .standard) -> Outcome {
        // La banda se centra en el desfase global más votado: así aguanta intros de cualquier duración.
        let shift = estimateOffset(lines: lines, words: words)
        var alignment = align(lines: lines, words: words, band: thresholds.bandSeconds, shift: shift, lead: thresholds.unmatchedWordLead)
        // Sin parejas dentro de la banda se reintenta sin límite de distancia.
        if alignment.anchors.count < thresholds.offsetOnlyAnchors {
            let wide = align(lines: lines, words: words, band: nil, lead: thresholds.unmatchedWordLead)
            if wide.anchors.count > alignment.anchors.count { alignment = wide }
        }
        alignment.anchors = resolveAlternatives(alignment.anchors)
        let textLines = max(1, lines.count)
        let ratio = Double(alignment.anchors.count) / Double(textLines)
        var rejections: [String] = []

        // 3.3 Corrección lineal
        var linearReport = QualityReport(matchedRatio: ratio, meanError: .infinity, slope: 1, intercept: 0, method: .none, anchors: alignment.anchors.count)
        if let fit = fitLine(alignment.anchors, thresholds: thresholds) {
            let residuals = alignment.anchors.map { abs($0.y - (fit.slope * $0.x + fit.intercept)) }
            // Unas pocas anclas erróneas no deben tumbar una recta buena: se dejan fuera del error
            // las que se alejan mucho, siempre que sean una minoría.
            let inliers = residuals.filter { $0 <= thresholds.outlierSeconds }
            let tolerable = Double(residuals.count - inliers.count) <= thresholds.piecewiseDiscarded * Double(residuals.count)
            let measured = tolerable ? inliers : residuals
            let meanError = measured.reduce(0, +) / Double(max(1, measured.count))
            linearReport = QualityReport(matchedRatio: ratio, meanError: meanError, slope: fit.slope, intercept: fit.intercept, method: .linear, anchors: alignment.anchors.count)
            let minimum = fit.offsetOnly ? thresholds.offsetOnlyAnchors : thresholds.linearAnchors
            if !thresholds.slopeRange.contains(fit.rawSlope) {
                rejections.append(String(format: "lineal: pendiente %.3f fuera de rango", fit.rawSlope))
            } else if alignment.anchors.count < minimum {
                rejections.append("lineal: \(alignment.anchors.count) anclas (mínimo \(minimum))")
            } else if ratio < thresholds.linearMatchedRatio {
                rejections.append(String(format: "lineal: %.0f %% de líneas emparejadas", ratio * 100))
            } else if meanError > thresholds.linearMeanError {
                rejections.append(String(format: "lineal: error medio %.2f s", meanError))
            } else {
                var corrected = lines
                let range = anchorRange(alignment.anchors)
                let errorByLine = Dictionary(uniqueKeysWithValues: zip(alignment.anchors.map(\.line), residuals))
                for index in corrected.indices {
                    corrected[index].start = max(0, fit.slope * lines[index].start + fit.intercept)
                    if let error = errorByLine[index], error < 0.2 {
                        corrected[index].confidence = 1.0
                    } else {
                        corrected[index].confidence = range.contains(index) ? 0.6 : 0.3
                    }
                }
                setEnds(&corrected, matches: alignment.matches, words: words)
                linearReport.resolvedBy = "lineal"
                return Outcome(result: .accepted(SyncedLyrics(lines: corrected, source: .lrclibCorrected, quality: linearReport)), report: linearReport)
            }
        } else {
            rejections.append("lineal: \(alignment.anchors.count) anclas (mínimo \(thresholds.offsetOnlyAnchors))")
        }

        // 3.4 Corrección por tramos
        let kept = dropLocalOutliers(monotonic(alignment.anchors), limit: thresholds.outlierSeconds)
        let discarded = alignment.anchors.count - kept.count
        let keptRatio = Double(kept.count) / Double(textLines)
        let looError = leaveOneOutError(kept)
        var report = QualityReport(matchedRatio: keptRatio, meanError: looError, slope: linearReport.slope, intercept: linearReport.intercept,
                                   method: .dtw, anchors: kept.count, discarded: discarded)
        if kept.count < thresholds.piecewiseAnchors {
            rejections.append("tramos: \(kept.count) anclas (mínimo \(thresholds.piecewiseAnchors))")
        } else if keptRatio < thresholds.piecewiseMatchedRatio {
            rejections.append(String(format: "tramos: %.0f %% de líneas emparejadas", keptRatio * 100))
        } else if Double(discarded) / Double(max(1, alignment.anchors.count)) > thresholds.piecewiseDiscarded {
            rejections.append("tramos: \(discarded) de \(alignment.anchors.count) anclas fuera de orden")
        } else if looError > thresholds.piecewiseMeanError {
            rejections.append(String(format: "tramos: error medio %.2f s", looError))
        } else {
            var corrected = piecewise(lines: lines, anchors: kept)
            setEnds(&corrected, matches: alignment.matches, words: words)
            report.resolvedBy = "tramos"
            report.rejections = rejections
            return Outcome(result: .accepted(SyncedLyrics(lines: corrected, source: .lrclibCorrected, quality: report)), report: report)
        }

        // Para comparar candidatos se informa del intento que quedó más cerca.
        var best = linearReport.meanError.isFinite ? linearReport : report
        if !best.meanError.isFinite { best.meanError = 999 }
        best.method = .none
        best.rejections = rejections
        return Outcome(result: .rejected(reason: rejections.joined(separator: "; "), partial: nil), report: best)
    }

    // MARK: 3.1 Alineación de palabras

    /// Alineación global y monótona (Needleman–Wunsch) entre los tokens del LRC y las palabras transcritas.
    /// La monotonía resuelve los coros repetidos: cada repetición solo puede emparejarse con la que le toca en orden.
    static func align(lines: [LyricLine], words: [TimedWord], band: Double?, shift: Double = 0, lead: Double = 0.3) -> Alignment {
        // Tokens del LRC, con la línea a la que pertenecen y su tiempo esperado.
        var tokens: [(text: String, line: Int, index: Int, time: Double)] = []
        var counts: [Int] = []
        for (lineIndex, line) in lines.enumerated() {
            let parts = LyricsText.tokens(line.text)
            counts.append(parts.count)
            let next = lineIndex + 1 < lines.count ? lines[lineIndex + 1].start : line.start + 4
            let span = min(8, max(0.5, next - line.start))
            for (i, part) in parts.enumerated() {
                tokens.append((part, lineIndex, i, line.start + span * Double(i) / Double(max(1, parts.count))))
            }
        }
        var matches = counts.map { [Int?](repeating: nil, count: $0) }
        let n = tokens.count, m = words.count
        guard n > 0, m > 0 else { return Alignment(matches: matches, anchors: []) }

        // Puntuación por pareja de palabras distintas, calculada una sola vez por combinación.
        var vocabulary: [String: Int] = [:]
        func identifier(_ text: String) -> Int {
            if let id = vocabulary[text] { return id }
            vocabulary[text] = vocabulary.count
            return vocabulary.count - 1
        }
        let tokenIDs = tokens.map { identifier($0.text) }
        let wordIDs = words.map { identifier($0.text) }
        let names = vocabulary.sorted { $0.value < $1.value }.map(\.key)
        let size = names.count
        var scoreCache = [Int8](repeating: Int8.min, count: size * size)
        func pairScore(_ a: Int, _ b: Int) -> Int32 {
            if a == b { return 2 }
            let key = a * size + b
            if scoreCache[key] == Int8.min {
                scoreCache[key] = LyricsText.similarity(names[a], names[b]) >= 0.75 ? 1 : -1
            }
            return Int32(scoreCache[key])
        }

        let gap: Int32 = -1
        let width = m + 1
        var previous = (0...m).map { Int32($0) * gap }
        var current = [Int32](repeating: 0, count: width)
        // 0 = diagonal, 1 = arriba (token sin pareja), 2 = izquierda (palabra sin pareja)
        var trace = [UInt8](repeating: 0, count: (n + 1) * width)
        for j in 1...m { trace[j] = 2 }
        for i in 1...n {
            current[0] = Int32(i) * gap
            trace[i * width] = 1
            let token = tokenIDs[i - 1], expected = tokens[i - 1].time + shift
            for j in 1...m {
                var best = previous[j] + gap
                var move: UInt8 = 1
                let left = current[j - 1] + gap
                if left > best { best = left; move = 2 }
                if band == nil || abs(words[j - 1].start - expected) <= band! {
                    let diagonal = previous[j - 1] + pairScore(token, wordIDs[j - 1])
                    if diagonal >= best { best = diagonal; move = 0 }
                }
                current[j] = best
                trace[i * width + j] = move
            }
            swap(&previous, &current)
        }

        var i = n, j = m
        while i > 0 || j > 0 {
            switch trace[i * width + j] {
            case 0:
                // Una sustitución (palabras distintas) no cuenta como pareja.
                if pairScore(tokenIDs[i - 1], wordIDs[j - 1]) > 0 { matches[tokens[i - 1].line][tokens[i - 1].index] = j - 1 }
                i -= 1; j -= 1
            case 1: i -= 1
            default: j -= 1
            }
        }

        // 3.2 Anclas: líneas con al menos la mitad de sus palabras emparejadas (mínimo 2).
        var anchors: [Anchor] = []
        for (lineIndex, lineMatches) in matches.enumerated() {
            let matched = lineMatches.compactMap { $0 }
            guard matched.count >= 2, Double(matched.count) >= 0.5 * Double(lineMatches.count),
                  let firstIndex = lineMatches.firstIndex(where: { $0 != nil }), let word = lineMatches[firstIndex] else { continue }
            // Las palabras sin pareja antes de la primera emparejada ya habían sonado.
            var anchor = Anchor(line: lineIndex, x: lines[lineIndex].start, y: words[word].start - lead * Double(firstIndex))
            // Si entre una palabra y la siguiente emparejada hay un hueco que no cabe en una frase cantada,
            // esa primera palabra está adelantada: la alternativa arranca en la siguiente.
            let positions = lineMatches.indices.filter { lineMatches[$0] != nil }
            var first = 0
            while first + 1 < positions.count, first < 2 {
                let a = positions[first], b = positions[first + 1]
                guard words[lineMatches[b]!].start - words[lineMatches[a]!].start > 1.0 + 0.6 * Double(b - a) else { break }
                first += 1
            }
            if first > 0 { anchor.alternative = words[lineMatches[positions[first]]!].start - lead * Double(positions[first]) }
            anchors.append(anchor)
        }
        return Alignment(matches: matches, anchors: anchors)
    }

    /// Desfase global aproximado (tiempo real − tiempo del LRC): el más votado entre las palabras iguales.
    /// Solo votan las palabras poco repetidas, que son las que distinguen una posición de otra.
    static func estimateOffset(lines: [LyricLine], words: [TimedWord], bin: Double = 2) -> Double {
        var wordTimes: [String: [Double]] = [:]
        for word in words { wordTimes[word.text, default: []].append(word.start) }
        var votes: [Int: Int] = [:]
        for line in lines {
            for token in LyricsText.tokens(line.text) {
                guard let times = wordTimes[token], times.count <= 6 else { continue }
                for time in times { votes[Int(((time - line.start) / bin).rounded()), default: 0] += 1 }
            }
        }
        // Se suman los vecinos: el desfase real suele caer entre dos casillas.
        guard let best = votes.keys.max(by: { a, b in
            let va = votes[a]! + (votes[a - 1] ?? 0) + (votes[a + 1] ?? 0), vb = votes[b]! + (votes[b - 1] ?? 0) + (votes[b + 1] ?? 0)
            return va != vb ? va < vb : abs(a) > abs(b)
        }) else { return 0 }
        return Double(best) * bin
    }

    /// Pendiente aproximada del conjunto, para comparar anclas vecinas sin que un LRC estirado las separe.
    private static func trend(_ anchors: [Anchor]) -> Double {
        var slopes: [Double] = []
        // Solo entre anclas cercanas: así un salto de versión afecta a un par y no a la mediana.
        for i in anchors.indices {
            for j in (i + 1)..<min(anchors.count, i + 4) where anchors[j].x - anchors[i].x > 1 {
                slopes.append((anchors[j].y - anchors[i].y) / (anchors[j].x - anchors[i].x))
            }
        }
        let slope = slopes.isEmpty ? 1 : median(slopes)
        return (0.7...1.4).contains(slope) ? slope : 1
    }

    /// Desfase que predicen las anclas vecinas (mediana de hasta tres a cada lado), descontada la pendiente.
    private static func neighbourOffset(_ anchors: [Anchor], around index: Int, slope: Double, side: Int? = nil) -> Double? {
        var values: [Double] = []
        for j in max(0, index - 3)...min(anchors.count - 1, index + 3) where j != index {
            if let side, (j - index).signum() != side { continue }
            values.append(anchors[j].y - slope * anchors[j].x)
        }
        return values.isEmpty ? nil : median(values)
    }

    /// Entre las dos estimaciones del inicio de una línea se elige la que mejor encaja con las líneas vecinas.
    static func resolveAlternatives(_ anchors: [Anchor]) -> [Anchor] {
        guard anchors.count >= 2, anchors.contains(where: { $0.alternative != nil }) else { return anchors }
        let slope = trend(anchors)
        var resolved = anchors
        for index in anchors.indices {
            guard let alternative = anchors[index].alternative, let expected = neighbourOffset(anchors, around: index, slope: slope) else { continue }
            let predicted = slope * anchors[index].x + expected
            if abs(alternative - predicted) < abs(anchors[index].y - predicted) { resolved[index].y = alternative }
        }
        return resolved
    }

    /// Quita las anclas que no encajan con sus vecinas de ningún lado. En un cambio de versión (un verso de más
    /// o de menos) el ancla del borde encaja con uno de los dos lados y se conserva.
    static func dropLocalOutliers(_ anchors: [Anchor], limit: Double) -> [Anchor] {
        guard anchors.count >= 4 else { return anchors }
        let slope = trend(anchors)
        return anchors.indices.filter { index in
            let own = anchors[index].y - slope * anchors[index].x
            let before = neighbourOffset(anchors, around: index, slope: slope, side: -1), after = neighbourOffset(anchors, around: index, slope: slope, side: 1)
            let offBefore = before.map { abs(own - $0) > limit } ?? true
            let offAfter = after.map { abs(own - $0) > limit } ?? true
            return !(offBefore && offAfter)
        }.map { anchors[$0] }
    }

    // MARK: 3.3 Recta robusta

    struct LineFit {
        /// Pendiente usada (1 cuando hay pocas anclas).
        let slope: Double
        let intercept: Double
        /// Pendiente estimada antes de aplicar restricciones.
        let rawSlope: Double
        let offsetOnly: Bool
    }

    /// Theil–Sen: mediana de las pendientes entre pares de anclas. Unas pocas anclas erróneas no lo estropean.
    static func fitLine(_ anchors: [Anchor], thresholds: LyricsThresholds = .standard) -> LineFit? {
        guard anchors.count >= thresholds.offsetOnlyAnchors else { return nil }
        if anchors.count < thresholds.linearAnchors {
            return LineFit(slope: 1, intercept: median(anchors.map { $0.y - $0.x }), rawSlope: 1, offsetOnly: true)
        }
        var slopes: [Double] = []
        slopes.reserveCapacity(anchors.count * (anchors.count - 1) / 2)
        for i in 0..<anchors.count {
            for j in (i + 1)..<anchors.count where abs(anchors[j].x - anchors[i].x) > 1 {
                slopes.append((anchors[j].y - anchors[i].y) / (anchors[j].x - anchors[i].x))
            }
        }
        guard !slopes.isEmpty else {
            return LineFit(slope: 1, intercept: median(anchors.map { $0.y - $0.x }), rawSlope: 1, offsetOnly: true)
        }
        let slope = median(slopes)
        return LineFit(slope: slope, intercept: median(anchors.map { $0.y - slope * $0.x }), rawSlope: slope, offsetOnly: false)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    // MARK: 3.4 Por tramos

    /// Descarta las anclas que rompen el orden. Se queda con la secuencia creciente más larga,
    /// para que un ancla errónea no arrastre a las correctas que la siguen.
    static func monotonic(_ anchors: [Anchor]) -> [Anchor] {
        guard anchors.count > 1 else { return anchors }
        var length = [Int](repeating: 1, count: anchors.count)
        var parent = [Int](repeating: -1, count: anchors.count)
        for i in 1..<anchors.count {
            for j in 0..<i where anchors[j].y < anchors[i].y && length[j] + 1 > length[i] {
                length[i] = length[j] + 1
                parent[i] = j
            }
        }
        var index = length.indices.max { length[$0] < length[$1] } ?? 0
        var kept: [Anchor] = []
        while index >= 0 {
            kept.append(anchors[index])
            index = parent[index]
        }
        return kept.reversed()
    }

    /// Error de cada ancla frente a lo que predicen sus vecinas. Las anclas en sí no tienen residuo
    /// (toman su tiempo real), así que la calidad de los tramos se mide por lo bien que se predicen entre ellas.
    /// Se usa la mediana: un cambio de versión (un verso de más o de menos) da un error enorme solo en la línea del salto.
    static func leaveOneOutError(_ anchors: [Anchor]) -> Double {
        guard anchors.count >= 3 else { return .infinity }
        var errors: [Double] = []
        for i in 1..<(anchors.count - 1) {
            let a = anchors[i - 1], b = anchors[i + 1], current = anchors[i]
            let span = b.x - a.x
            let predicted = span > 0 ? a.y + (current.x - a.x) / span * (b.y - a.y) : a.y
            errors.append(abs(current.y - predicted))
        }
        return median(errors)
    }

    static func piecewise(lines: [LyricLine], anchors: [Anchor]) -> [LyricLine] {
        var corrected = lines
        guard let first = anchors.first, let last = anchors.last else { return corrected }
        var next = 0
        for index in corrected.indices {
            while next < anchors.count, anchors[next].line < index { next += 1 }
            let x = lines[index].start
            if next < anchors.count, anchors[next].line == index {
                corrected[index].start = max(0, anchors[next].y)
                corrected[index].confidence = 1.0
            } else if index < first.line {
                corrected[index].start = max(0, x + first.y - first.x)
                corrected[index].confidence = 0.3
            } else if index > last.line {
                corrected[index].start = max(0, x + last.y - last.x)
                corrected[index].confidence = 0.3
            } else {
                // Entre dos anclas: interpolación que conserva las proporciones del LRC original.
                let a = anchors[next - 1], b = anchors[next]
                let span = b.x - a.x
                corrected[index].start = span > 0 ? a.y + (x - a.x) / span * (b.y - a.y) : a.y
                corrected[index].confidence = 0.6
            }
        }
        // Los tiempos nunca retroceden.
        for index in corrected.indices.dropFirst() where corrected[index].start < corrected[index - 1].start {
            corrected[index].start = corrected[index - 1].start
        }
        return corrected
    }

    // MARK: 3.5 Fin de línea

    static func setEnds(_ lines: inout [LyricLine], matches: [[Int?]], words: [TimedWord]) {
        for index in lines.indices {
            let nextStart = index + 1 < lines.count ? lines[index + 1].start : nil
            if index < matches.count, let last = matches[index].compactMap({ $0 }).last {
                let end = max(lines[index].start, words[last].end + 0.5)
                lines[index].end = nextStart.map { min(end, max($0, lines[index].start)) } ?? end
            } else {
                lines[index].end = nextStart
            }
        }
    }

    private static func anchorRange(_ anchors: [Anchor]) -> ClosedRange<Int> {
        guard let first = anchors.first, let last = anchors.last else { return 0...0 }
        return first.line...max(first.line, last.line)
    }

    // MARK: Letra sin tiempos

    /// Pone tiempos a una letra que no los trae, emparejando su texto con lo transcrito.
    /// Es el respaldo cuando no hay alineador: nil si no hay suficientes líneas emparejadas.
    static func placePlain(_ texts: [String], words: [TimedWord], thresholds: LyricsThresholds = .standard) -> SyncedLyrics? {
        let lines = texts.enumerated().map { LyricLine(id: $0.offset, start: 0, end: nil, text: $0.element, confidence: nil) }
        let alignment = align(lines: lines, words: words, band: nil, lead: thresholds.unmatchedWordLead)
        let kept = monotonic(alignment.anchors)
        let ratio = Double(kept.count) / Double(max(1, lines.count))
        guard kept.count >= thresholds.piecewiseAnchors, ratio >= thresholds.piecewiseMatchedRatio else { return nil }
        // Sin tiempos de partida, la posición de cada línea es su número por la separación típica entre líneas.
        let spacings = zip(kept, kept.dropFirst()).map { ($1.y - $0.y) / Double($1.line - $0.line) }
        let spacing = max(0.5, median(spacings))
        var positioned = lines
        for index in positioned.indices { positioned[index].start = Double(index) * spacing }
        var placed = piecewise(lines: positioned, anchors: kept.map { Anchor(line: $0.line, x: Double($0.line) * spacing, y: $0.y) })
        setEnds(&placed, matches: alignment.matches, words: words)
        let report = QualityReport(matchedRatio: ratio, meanError: 0, slope: 1, intercept: 0, method: .dtw, anchors: kept.count,
                                   discarded: alignment.anchors.count - kept.count, resolvedBy: "texto y transcripción")
        return SyncedLyrics(lines: placed, source: .forcedAlignment, quality: report)
    }

    // MARK: Sin letra

    /// Modo `whisperOnly`: agrupa las palabras transcritas en líneas, cortando en las pausas o cada 8 palabras.
    static func linesFromWords(_ words: [TimedWord], pause: Double = 0.6, maxWords: Int = 8) -> [LyricLine] {
        var lines: [LyricLine] = []
        var group: [TimedWord] = []
        func flush() {
            guard let first = group.first, let last = group.last else { return }
            let text = group.map { $0.raw.isEmpty ? $0.text : $0.raw }.joined(separator: " ")
            let probability = group.map(\.probability).reduce(0, +) / Double(group.count)
            lines.append(LyricLine(id: lines.count, start: first.start, end: last.end + 0.5, text: text.prefix(1).uppercased() + text.dropFirst(), confidence: probability))
            group = []
        }
        for word in words {
            if let last = group.last, word.start - last.end > pause || group.count >= maxWords { flush() }
            group.append(word)
        }
        flush()
        for index in lines.indices.dropLast() {
            lines[index].end = min(lines[index].end ?? lines[index + 1].start, lines[index + 1].start)
        }
        return lines
    }
}
