import AVFoundation
import Accelerate

/// Estimación de tempo (BPM) y tonalidad de una canción. Son estimaciones: el tempo puede salir
/// al doble o a la mitad del que marcaría una persona, y la tonalidad puede confundirse con su relativa.
enum TrackAnalysis {
    struct Result: Equatable {
        let bpm: Double
        /// Tonalidad en notación corta: "C", "Am", "F#m"…
        let key: String
    }

    // MARK: - Tonalidades

    static let noteNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    private static let camelotMajor = ["C": "8B", "G": "9B", "D": "10B", "A": "11B", "E": "12B", "B": "1B",
                                       "F#": "2B", "C#": "3B", "Ab": "4B", "Eb": "5B", "Bb": "6B", "F": "7B"]
    private static let camelotMinor = ["A": "8A", "E": "9A", "B": "10A", "F#": "11A", "C#": "12A", "Ab": "1A",
                                       "Eb": "2A", "Bb": "3A", "F": "4A", "C": "5A", "G": "6A", "D": "7A"]

    /// Código Camelot ("8A", "11B"…), el que usan los DJ para saber qué tonalidades combinan.
    static func camelot(for key: String) -> String? {
        key.hasSuffix("m") ? camelotMinor[String(key.dropLast())] : camelotMajor[key]
    }

    /// Dos tonalidades combinan si son la misma, vecinas en la rueda Camelot o relativas (mismo número).
    static func keysAreCompatible(_ a: String, _ b: String) -> Bool {
        guard let ca = camelot(for: a), let cb = camelot(for: b),
              let na = Int(ca.dropLast()), let nb = Int(cb.dropLast()) else { return false }
        if na == nb { return true }
        guard ca.last == cb.last else { return false }
        let distance = abs(na - nb)
        return distance == 1 || distance == 11
    }

    // MARK: - Lectura del audio

    /// Audio en mono y a ~11 kHz. Se analiza un tramo central de hasta `maxSeconds`.
    static func loadMono(url: URL, maxSeconds: Double = 150) -> (samples: [Float], rate: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let sourceRate = format.sampleRate
        guard sourceRate > 0, file.length > 0 else { return nil }
        let factor = max(1, Int((sourceRate / 11025).rounded()))
        let total = Double(file.length) / sourceRate
        let start = total > maxSeconds + 20 ? min(total * 0.2, total - maxSeconds) : 0
        file.framePosition = AVAudioFramePosition(start * sourceRate)
        let wanted = Int(min(maxSeconds, total - start) * sourceRate)
        let chunk: AVAudioFrameCount = 65536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        var samples: [Float] = []
        samples.reserveCapacity(wanted / factor + 1)
        let channels = Int(format.channelCount)
        var read = 0, accumulated: Float = 0, count = 0
        while read < wanted {
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            for i in 0..<n {
                var value: Float = 0
                for c in 0..<channels { value += data[c][i] }
                accumulated += value / Float(channels)
                count += 1
                if count == factor {
                    samples.append(accumulated / Float(factor))
                    accumulated = 0
                    count = 0
                }
            }
            read += n
        }
        guard samples.count > 4096 else { return nil }
        return (samples, sourceRate / Double(factor))
    }

    // MARK: - Espectro

    /// Recorre el audio en ventanas y entrega la magnitud de cada una.
    private static func spectrogram(_ samples: [Float], size: Int, hop: Int, each frame: ([Float]) -> Void) {
        let log2n = vDSP_Length(log2(Double(size)).rounded())
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        let half = size / 2
        var real = [Float](repeating: 0, count: half), imag = [Float](repeating: 0, count: half)
        var windowed = [Float](repeating: 0, count: size)
        var magnitude = [Float](repeating: 0, count: half)
        var position = 0
        while position + size <= samples.count {
            samples.withUnsafeBufferPointer { source in
                vDSP_vmul(source.baseAddress! + position, 1, window, 1, &windowed, 1, vDSP_Length(size))
            }
            real.withUnsafeMutableBufferPointer { realPtr in
                imag.withUnsafeMutableBufferPointer { imagPtr in
                    var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                    windowed.withUnsafeBufferPointer { ptr in
                        ptr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                            vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &magnitude, 1, vDSP_Length(half))
                }
            }
            frame(magnitude)
            position += hop
        }
    }

    // MARK: - Tempo

    static func estimateBPM(samples: [Float], rate: Double) -> Double? {
        let size = 1024, hop = 256
        let fps = rate / Double(hop)
        // Flujo espectral: cuánta energía nueva aparece en cada instante (marca los golpes).
        var flux: [Float] = []
        var previous: [Float] = []
        spectrogram(samples, size: size, hop: hop) { magnitude in
            var compressed = magnitude.map { log1pf(100 * $0) }
            if !previous.isEmpty {
                var sum: Float = 0
                for i in 0..<compressed.count {
                    let delta = compressed[i] - previous[i]
                    if delta > 0 { sum += delta }
                }
                flux.append(sum)
            }
            swap(&previous, &compressed)
        }
        guard flux.count > Int(fps * 20) else { return nil }
        // Se resta la media local para quedarse solo con los picos.
        let window = max(3, Int(fps * 0.4))
        var envelope = [Float](repeating: 0, count: flux.count)
        var running: Float = 0
        for i in 0..<flux.count {
            running += flux[i]
            if i >= window { running -= flux[i - window] }
            envelope[i] = max(0, flux[i] - running / Float(min(i + 1, window)))
        }
        // Autocorrelación: a qué intervalos se repiten los golpes.
        let maxLag = Int(fps * 60 / 28) + 2
        var acf = [Float](repeating: 0, count: maxLag + 1)
        envelope.withUnsafeBufferPointer { ptr in
            for lag in 1...maxLag {
                var value: Float = 0
                vDSP_dotpr(ptr.baseAddress!, 1, ptr.baseAddress! + lag, 1, &value, vDSP_Length(envelope.count - lag))
                acf[lag] = value / Float(envelope.count - lag)
            }
        }
        func at(_ lag: Double) -> Double {
            let lower = Int(lag)
            guard lower >= 1, lower + 1 <= maxLag else { return 0 }
            let fraction = lag - Double(lower)
            return Double(acf[lower]) * (1 - fraction) + Double(acf[lower + 1]) * fraction
        }
        var best = 0.0, bestScore = -Double.infinity
        var bpm = 60.0
        while bpm <= 200 {
            let lag = fps * 60 / bpm
            // Un tempo real también se repite cada dos golpes; y hay preferencia suave por tempos medios.
            let prior = exp(-0.5 * pow(log2(bpm / 112) / 0.9, 2))
            let score = (at(lag) + 0.5 * at(lag * 2)) * prior
            if score > bestScore {
                bestScore = score
                best = bpm
            }
            bpm += 0.25
        }
        guard best > 0, bestScore > 0 else { return nil }
        return (best * 10).rounded() / 10
    }

    // MARK: - Tonalidad

    private static let majorProfile: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<a.count {
            num += (a[i] - ma) * (b[i] - mb)
            da += (a[i] - ma) * (a[i] - ma)
            db += (b[i] - mb) * (b[i] - mb)
        }
        return da > 0 && db > 0 ? num / (da * db).squareRoot() : 0
    }

    /// Tonalidad a partir de cuánta energía hay en cada una de las 12 notas.
    static func key(fromChroma chroma: [Double]) -> String? {
        guard chroma.count == 12, chroma.contains(where: { $0 > 0 }) else { return nil }
        var best = "", bestScore = -Double.infinity
        for tonic in 0..<12 {
            let rotated = (0..<12).map { chroma[($0 + tonic) % 12] }
            let major = correlation(rotated, majorProfile), minor = correlation(rotated, minorProfile)
            if major > bestScore {
                bestScore = major
                best = noteNames[tonic]
            }
            if minor > bestScore {
                bestScore = minor
                best = noteNames[tonic] + "m"
            }
        }
        return best.isEmpty ? nil : best
    }

    static func estimateKey(samples: [Float], rate: Double) -> String? {
        let size = 4096
        var chroma = [Double](repeating: 0, count: 12)
        let binWidth = rate / Double(size)
        // A qué nota corresponde cada franja de frecuencia (entre 100 y 2000 Hz).
        let pitchClass: [Int] = (0..<size / 2).map { bin in
            let frequency = Double(bin) * binWidth
            guard frequency >= 100, frequency <= 2000 else { return -1 }
            let midi = Int((12 * log2(frequency / 440) + 69).rounded())
            return ((midi % 12) + 12) % 12
        }
        spectrogram(samples, size: size, hop: size) { magnitude in
            for (bin, note) in pitchClass.enumerated() where note >= 0 { chroma[note] += Double(magnitude[bin]) }
        }
        return key(fromChroma: chroma)
    }

    // MARK: - Análisis completo

    static func analyze(url: URL) -> Result? {
        guard let audio = loadMono(url: url),
              let bpm = estimateBPM(samples: audio.samples, rate: audio.rate),
              let key = estimateKey(samples: audio.samples, rate: audio.rate) else { return nil }
        return Result(bpm: bpm, key: key)
    }
}
