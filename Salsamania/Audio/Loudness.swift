import AVFoundation

/// Sonoridad de una canción: qué tan fuerte se percibe en promedio, medida en LUFS según la norma
/// ITU-R BS.1770 (la misma que usan las plataformas de música para nivelar el volumen).
/// Con ese dato cada deck sube o baja la canción para que todas suenen a un nivel parecido.
enum Loudness {
    /// Nivel al que se lleva cada canción. Es el nivel típico de la biblioteca (las descargas ya vienen
    /// niveladas cerca de −18 LUFS), así que la mayoría apenas cambia y solo se corrigen las que se salen.
    static let target = -18.0
    /// Tope de subida en dB. Los picos que pasen del máximo los contiene el limitador de la salida.
    static let maxBoost = 9.0
    /// Tope de bajada en dB.
    static let maxCut = 12.0

    /// Decibelios que hay que sumar a una canción para llevarla al nivel común (0 si no se ha medido).
    static func gainDB(for loudness: Double?) -> Double {
        guard let loudness, loudness.isFinite else { return 0 }
        return min(maxBoost, max(-maxCut, target - loudness))
    }

    /// Sonoridad del archivo completo, o nil si no se puede leer o es silencio.
    static func measure(url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let chunk: AVAudioFrameCount = 65536
        guard format.sampleRate > 0, file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        var meter = Meter(rate: format.sampleRate, channels: Int(format.channelCount))
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            meter.add(data, frames: n)
        }
        return meter.integrated()
    }

    /// Medidor que recibe el audio por trozos.
    struct Meter {
        /// Filtro de segundo orden con su memoria.
        private struct Biquad {
            var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
            var z1 = 0.0, z2 = 0.0
        }

        private let channels: Int
        /// Muestras de cada tramo de 100 ms.
        private let slice: Int
        /// Dos filtros por canal: realce de agudos y corte de graves (ponderación K, que imita al oído).
        private var shelf: [Biquad]
        private var highPass: [Biquad]
        private var partial = 0.0
        private var filled = 0
        /// Energía media de cada tramo de 100 ms, sumados los canales.
        private var slices: [Double] = []

        init(rate: Double, channels: Int) {
            self.channels = max(1, channels)
            slice = max(1, Int((rate * 0.1).rounded()))
            // Coeficientes de la norma, calculados para la frecuencia de muestreo del archivo.
            var first = Biquad()
            do {
                let k = tan(Double.pi * 1681.974450955533 / rate), q = 0.7071752369554196
                let vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
                let a0 = 1 + k / q + k * k
                first.b0 = (vh + vb * k / q + k * k) / a0
                first.b1 = 2 * (k * k - vh) / a0
                first.b2 = (vh - vb * k / q + k * k) / a0
                first.a1 = 2 * (k * k - 1) / a0
                first.a2 = (1 - k / q + k * k) / a0
            }
            var second = Biquad()
            do {
                let k = tan(Double.pi * 38.13547087602444 / rate), q = 0.5003270373238773
                let a0 = 1 + k / q + k * k
                second.b0 = 1
                second.b1 = -2
                second.b2 = 1
                second.a1 = 2 * (k * k - 1) / a0
                second.a2 = (1 - k / q + k * k) / a0
            }
            shelf = Array(repeating: first, count: self.channels)
            highPass = Array(repeating: second, count: self.channels)
        }

        mutating func add(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
            var offset = 0
            while offset < frames {
                let take = min(slice - filled, frames - offset)
                for c in 0..<channels {
                    var f1 = shelf[c], f2 = highPass[c]
                    let source = data[c] + offset
                    var sum = 0.0
                    for i in 0..<take {
                        let x = Double(source[i])
                        let y = f1.b0 * x + f1.z1
                        f1.z1 = f1.b1 * x - f1.a1 * y + f1.z2
                        f1.z2 = f1.b2 * x - f1.a2 * y
                        let w = f2.b0 * y + f2.z1
                        f2.z1 = f2.b1 * y - f2.a1 * w + f2.z2
                        f2.z2 = f2.b2 * y - f2.a2 * w
                        sum += w * w
                    }
                    shelf[c] = f1
                    highPass[c] = f2
                    partial += sum
                }
                filled += take
                offset += take
                if filled == slice {
                    // Un archivo mono suena por los dos altavoces: cuenta como dos canales iguales.
                    slices.append(partial / Double(slice) * (channels == 1 ? 2 : 1))
                    partial = 0
                    filled = 0
                }
            }
        }

        /// Sonoridad de todo lo recibido. Se mide en bloques de 400 ms y se descartan los silencios
        /// y los pasajes muy por debajo del resto, para que una intro callada no falsee el resultado.
        func integrated() -> Double? {
            guard slices.count >= 4 else { return nil }
            var blocks: [Double] = []
            blocks.reserveCapacity(slices.count - 3)
            for i in 0...(slices.count - 4) {
                blocks.append((slices[i] + slices[i + 1] + slices[i + 2] + slices[i + 3]) / 4)
            }
            func lufs(_ energy: Double) -> Double { -0.691 + 10 * log10(energy) }
            func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
            let audible = blocks.filter { $0 > 0 && lufs($0) > -70 }
            guard !audible.isEmpty else { return nil }
            let threshold = lufs(mean(audible)) - 10
            let kept = audible.filter { lufs($0) > threshold }
            guard !kept.isEmpty else { return nil }
            let result = lufs(mean(kept))
            return result.isFinite ? (result * 10).rounded() / 10 : nil
        }
    }
}
