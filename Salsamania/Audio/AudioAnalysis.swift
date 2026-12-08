import AVFoundation

enum AudioAnalysis {
    static let peaksPerSecond = 50.0

    /// Picos de amplitud (0…1) a 50 por segundo. Se calculan una vez y se guardan en caché por ytid.
    static func peaks(for song: Song) -> [Float] {
        let cache = Paths.peaks.appendingPathComponent("\(song.ytid).bin")
        if let data = try? Data(contentsOf: cache), !data.isEmpty {
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let result = computePeaks(url: song.fileURL)
        if !result.isEmpty {
            try? result.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: cache)
        }
        return result
    }

    static func computePeaks(url: URL) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let format = file.processingFormat
        let window = max(1, Int(format.sampleRate / peaksPerSecond))
        let chunk = AVAudioFrameCount(window * 512)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return [] }
        var peaks: [Float] = []
        peaks.reserveCapacity(Int(Double(file.length) / Double(window)) + 1)
        var current: Float = 0
        var filled = 0
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let channels = buffer.floatChannelData else { break }
            let channelCount = Int(format.channelCount)
            for i in 0..<n {
                var v: Float = 0
                for c in 0..<channelCount { v = max(v, abs(channels[c][i])) }
                if v > current { current = v }
                filled += 1
                if filled == window {
                    peaks.append(current)
                    current = 0
                    filled = 0
                }
            }
        }
        if filled > 0 { peaks.append(current) }
        let top = peaks.max() ?? 0
        if top > 0 { for i in peaks.indices { peaks[i] /= top } }
        return peaks
    }

    /// Onda en detalle para el editor de marcas: mínimo y máximo de la señal, 1000 tramos por segundo.
    /// No se guarda en caché: solo hace falta mientras el editor está abierto.
    static func detail(url: URL, rate: Double = 1000) -> WaveDetail {
        let empty = WaveDetail(rate: rate, mins: [], maxs: [])
        guard let file = try? AVAudioFile(forReading: url) else { return empty }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0, file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768) else { return empty }
        let total = Int((Double(file.length) * rate / sampleRate).rounded(.up))
        var mins = [Float](repeating: 0, count: total)
        var maxs = [Float](repeating: 0, count: total)
        let channelCount = Int(format.channelCount)
        var frame = 0
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: 32768) } catch { break }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let channels = buffer.floatChannelData else { break }
            for i in 0..<n {
                var low = channels[0][i]
                var high = low
                for c in 1..<max(1, channelCount) {
                    let v = channels[c][i]
                    if v < low { low = v }
                    if v > high { high = v }
                }
                let slot = min(total - 1, Int(Double(frame + i) * rate / sampleRate))
                if low < mins[slot] { mins[slot] = low }
                if high > maxs[slot] { maxs[slot] = high }
            }
            frame += n
        }
        var top: Float = 0
        for i in 0..<total { top = max(top, max(maxs[i], -mins[i])) }
        if top > 0 {
            for i in 0..<total {
                mins[i] /= top
                maxs[i] /= top
            }
        }
        return WaveDetail(rate: rate, mins: mins, maxs: maxs)
    }

    /// Detecta un fade natural en los últimos 10 s. Devuelve el segundo donde empieza, o nil.
    /// Mismo criterio que la versión original (perfil v11).
    static func fadeStart(url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let duration = Double(file.length) / sampleRate
        let tailDuration = min(10, max(1, duration))
        let tailStart = max(0, duration - tailDuration)
        file.framePosition = AVAudioFramePosition(tailStart * sampleRate)
        let frames = AVAudioFrameCount(file.length - file.framePosition)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData else { return nil }
        let n = Int(buffer.frameLength)
        let channelCount = Int(format.channelCount)
        let frameSec = 0.2
        let window = max(256, Int(sampleRate * frameSec))
        var rms: [Double] = []
        var i = 0
        while i + window <= n {
            var sum = 0.0
            for j in i..<(i + window) {
                var mono: Float = 0
                for c in 0..<channelCount { mono += channels[c][j] }
                let v = Double(mono) / Double(channelCount)
                sum += v * v
            }
            rms.append((sum / Double(window)).squareRoot())
            i += window
        }
        guard rms.count >= 16 else { return nil }
        let smooth = rms.indices.map { k -> Double in
            let lo = max(0, k - 1), hi = min(rms.count - 1, k + 1)
            return rms[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        }
        guard let baseline = smooth.max(), baseline > 0 else { return nil }
        let threshold = 0.5 * baseline
        let sustain = 5
        var crossing: Int?
        for k in smooth.indices where smooth[k] <= threshold {
            let end = min(smooth.count, k + 1 + sustain)
            if end - (k + 1) >= sustain, smooth[(k + 1)..<end].allSatisfy({ $0 <= threshold * 1.05 }) {
                crossing = k
                break
            }
        }
        guard let k = crossing, let last = smooth.last else { return nil }
        if last > threshold * 0.9 { return nil }
        let preRange = max(0, k - 6)..<k
        let preLevel = preRange.isEmpty ? baseline : smooth[preRange].reduce(0, +) / Double(preRange.count)
        if preLevel - last < 0.15 * baseline { return nil }
        if smooth[(k + 1)...].filter({ $0 > threshold * 1.02 }).count > 1 { return nil }
        let fadeStart = tailStart + Double(k) * frameSec
        if duration - fadeStart <= 1.05 { return nil }
        return (fadeStart * 1000).rounded() / 1000
    }
}
