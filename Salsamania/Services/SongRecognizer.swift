import Accelerate
import AVFoundation
import Foundation
import zlib

/// Canción identificada a partir de unos segundos de audio.
struct RecognizedSong: Equatable {
    var title: String
    var artist: String
}

struct RecognitionError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Huella de audio con el formato de Shazam. Adaptación a Swift del algoritmo de SongRec
/// (https://github.com/marin-m/SongRec, GPL-3.0).
enum AudioSignature {
    static let sampleRate = 16000

    struct Peak: Equatable {
        var pass: UInt32
        var magnitude: UInt16
        var bin: UInt16
    }

    /// Picos de frecuencia por banda (250-520, 520-1450, 1450-3500 y 3500-5500 Hz) de un audio mono a 16 kHz.
    static func peaks(samples: [Int16]) -> [[Peak]] {
        let size = 2048, bins = 1025, history = 256
        var result = [[Peak]](repeating: [], count: 4)
        guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else { return result }
        defer { vDSP_DFT_DestroySetup(setup) }
        let window = (0..<size).map { Float(0.5 * (1 - cos(2 * Double.pi * Double($0 + 1) / Double(size + 1)))) }
        var ring = [Float](repeating: 0, count: size)
        var ringIndex = 0
        var input = [Float](repeating: 0, count: size)
        let zeros = [Float](repeating: 0, count: size)
        var real = [Float](repeating: 0, count: size), imaginary = [Float](repeating: 0, count: size)
        // Anillos con los últimos 256 espectros: el original y el «extendido» en frecuencia y tiempo.
        var spectra = [Float](repeating: 0, count: history * bins)
        var spread = [Float](repeating: 0, count: history * bins)
        var index = 0
        var done: UInt32 = 0
        func row(_ position: Int) -> Int { (position & (history - 1)) * bins }
        func level(_ value: Float) -> Float { max(log(value), 1.0 / 64.0) * 1477.3 + 6144.0 }

        var offset = 0
        while offset + 128 <= samples.count {
            for i in 0..<128 { ring[ringIndex + i] = Float(samples[offset + i]) }
            offset += 128
            ringIndex = (ringIndex + 128) & (size - 1)
            for i in 0..<size { input[i] = ring[(i + ringIndex) & (size - 1)] * window[i] }
            vDSP_DFT_Execute(setup, input, zeros, &real, &imaginary)

            let current = row(index)
            for i in 0..<bins { spectra[current + i] = max((real[i] * real[i] + imaginary[i] * imaginary[i]) / Float(1 << 17), 0.0000000001) }
            for i in 0..<bins { spread[current + i] = spectra[current + i] }
            for i in 0...1022 { spread[current + i] = max(spread[current + i], spread[current + i + 1], spread[current + i + 2]) }
            for former in [1, 3, 6] {
                let other = row(index - former)
                for i in 0..<bins { spread[other + i] = max(spread[other + i], spread[current + i]) }
            }
            index = (index + 1) & (history - 1)
            done += 1
            guard done >= 46 else { continue }

            let now = row(index - 46), past = row(index - 49)
            for bin in 10...1014 {
                let value = spectra[now + bin]
                guard value >= 1.0 / 64.0, value >= spread[past + bin - 1] else { continue }
                var neighbor: Float = 0
                for step in [-10, -7, -4, -3, 1, 2, 5, 8] { neighbor = max(neighbor, spread[past + bin + step]) }
                guard value > neighbor else { continue }
                for step in [-53, -45, 165, 172, 179, 186, 193, 200, 214, 221, 228, 235, 242, 249] {
                    neighbor = max(neighbor, spread[row(index + step) + bin - 1])
                }
                guard value > neighbor else { continue }
                let magnitude = level(value), before = level(spectra[now + bin - 1]), after = level(spectra[now + bin + 1])
                let variation = magnitude * 2 - before - after
                guard variation > 0 else { continue }
                let corrected = bin * 64 + Int((after - before) * 32 / variation)
                let hz = Int(Float(corrected) * (16000.0 / 2.0 / 1024.0 / 64.0))
                let band: Int
                switch hz {
                case 250..<520: band = 0
                case 520..<1450: band = 1
                case 1450..<3500: band = 2
                case 3500...5500: band = 3
                default: continue
                }
                result[band].append(Peak(pass: done - 46, magnitude: UInt16(clamping: Int(magnitude)), bin: UInt16(clamping: corrected)))
            }
        }
        return result
    }

    /// Pasa una grabación en coma flotante a muestras de 16 bits subiéndole el volumen hasta un nivel normal.
    /// La huella descarta los picos por debajo de un nivel fijo: la música lejana, o con el volumen de entrada
    /// del micrófono bajo, casi no dejaría picos sin esto. Se amplifica antes de pasar a 16 bits para no perder detalle.
    static func pcm(normalizing samples: [Float]) -> [Int16] {
        guard samples.count > 1000 else { return samples.map { Int16(max(-32768, min(32767, ($0 * 32767).rounded()))) } }
        // Nivel de referencia: el que solo supera una de cada mil muestras, para que un golpe aislado no mande.
        let levels = samples.map { abs($0) }.sorted()
        let reference = levels[levels.count - 1 - levels.count / 1000]
        // Hasta 60 dB de subida; por debajo de eso es silencio y se deja como está.
        let gain = reference > 0 ? min(0.6 / reference, 1000) : 1
        return samples.map { Int16(max(-32768, min(32767, ($0 * gain * 32767).rounded()))) }
    }

    /// Mensaje binario de la huella, tal como lo espera el servicio.
    static func encode(peaks: [[Peak]], sampleCount: Int) -> Data {
        var data = Data()
        func put(_ value: UInt32, into target: inout Data) { withUnsafeBytes(of: value.littleEndian) { target.append(contentsOf: $0) } }
        func put16(_ value: UInt16, into target: inout Data) { withUnsafeBytes(of: value.littleEndian) { target.append(contentsOf: $0) } }
        put(0xcafe2580, into: &data)
        put(0, into: &data) // suma de comprobación: se escribe al final
        put(0, into: &data) // tamaño sin cabecera: se escribe al final
        put(0x94119c00, into: &data)
        for _ in 0..<3 { put(0, into: &data) }
        put(3 << 27, into: &data) // 16 kHz
        for _ in 0..<2 { put(0, into: &data) }
        put(UInt32(sampleCount) + UInt32(Float(sampleRate) * 0.24), into: &data)
        put((15 << 19) + 0x40000, into: &data)
        put(0x40000000, into: &data)
        put(0, into: &data) // tamaño sin cabecera, otra vez
        for (band, list) in peaks.enumerated() where !list.isEmpty {
            var buffer = Data()
            var pass: UInt32 = 0
            for peak in list {
                if peak.pass - pass >= 255 {
                    buffer.append(0xff)
                    put(peak.pass, into: &buffer)
                    pass = peak.pass
                }
                buffer.append(UInt8(peak.pass - pass))
                put16(peak.magnitude, into: &buffer)
                put16(peak.bin, into: &buffer)
                pass = peak.pass
            }
            put(0x60030040 + UInt32(band), into: &data)
            put(UInt32(buffer.count), into: &data)
            data.append(buffer)
            data.append(contentsOf: [UInt8](repeating: 0, count: (4 - buffer.count % 4) % 4))
        }
        func set(_ value: UInt32, at position: Int) {
            withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(position..<position + 4, with: $0) }
        }
        set(UInt32(data.count - 48), at: 8)
        set(UInt32(data.count - 48), at: 52)
        let sum = data.dropFirst(8).withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
        set(UInt32(sum), at: 4)
        return data
    }
}

/// Identifica la canción de un fragmento de audio consultando el catálogo de Shazam.
enum SongRecognizer {
    /// Interpreta la respuesta del servicio. Sin coincidencia devuelve nil.
    static func parse(_ data: Data) -> RecognizedSong? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let track = root["track"] as? [String: Any],
              let title = (track["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return RecognizedSong(title: title, artist: (track["subtitle"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Consulta un fragmento mono a 16 kHz. Devuelve nil si el servicio no lo reconoce.
    static func identify(samples: [Int16]) async throws -> RecognizedSong? {
        let peaks = AudioSignature.peaks(samples: samples)
        // Silencio o casi: no hay nada que consultar.
        guard peaks.reduce(0, { $0 + $1.count }) >= 20 else { return nil }
        let signature = AudioSignature.encode(peaks: peaks, sampleCount: samples.count)
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let body: [String: Any] = [
            "geolocation": ["altitude": 300, "latitude": 45, "longitude": 2],
            "signature": ["samplems": samples.count * 1000 / AudioSignature.sampleRate, "timestamp": now,
                          "uri": "data:audio/vnd.shazam.sig;base64," + signature.base64EncodedString()],
            "timestamp": now, "timezone": "Europe/Paris",
        ]
        let address = "https://amp.shazam.com/discovery/v5/en/US/android/-/tag/\(UUID().uuidString)/\(UUID().uuidString.lowercased())"
            + "?sync=true&webv3=true&sampling=true&connected=&shazamapiversion=v3&sharehub=true&video=v3"
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("en_US", forHTTPHeaderField: "Content-Language")
        request.setValue("Dalvik/2.1.0 (Linux; U; Android 6.0.1; SM-G920F Build/MMB29K)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw RecognitionError(message: "Demasiadas consultas seguidas. Espera un momento y vuelve a intentarlo.") }
        guard status == 200 else { throw RecognitionError(message: "El servicio de reconocimiento no respondió (\(status)).") }
        return parse(data)
    }

    /// Escucha por el micrófono hasta reconocer la canción: consulta a los 5, 9 y 13 segundos con lo grabado hasta entonces.
    /// Devuelve nil si no la reconoce. Cancelar la tarea detiene la grabación.
    static func listen() async throws -> RecognizedSong? {
        guard await MicRecorder.allowed() else {
            throw RecognitionError(message: "Salsamanía no tiene permiso para usar el micrófono. Actívalo en Ajustes del Sistema › Privacidad y seguridad › Micrófono.")
        }
        let recorder = MicRecorder()
        try await recorder.start()
        defer { recorder.stop() }
        var heard = false
        for seconds in [5, 9, 13] {
            while recorder.count < seconds * AudioSignature.sampleRate {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            let samples = recorder.latest(12 * AudioSignature.sampleRate)
            if samples.contains(where: { abs($0) > 0.0002 }) { heard = true }
            if let song = try await identify(samples: AudioSignature.pcm(normalizing: samples)) { return song }
            try Task.checkCancellation()
        }
        if !heard { throw RecognitionError(message: "El micrófono no captó sonido. Revisa cuál es el micrófono de entrada en Ajustes del Sistema › Sonido.") }
        return nil
    }
}

/// Graba el micrófono de entrada del sistema en mono a 16 kHz, en coma flotante. No toca las salidas de audio de la app.
final class MicRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "salsamania.mic")
    private let lock = NSLock()
    private var samples: [Float] = []

    static func allowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return samples.count
    }

    /// Las últimas `limit` muestras grabadas.
    func latest(_ limit: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return Array(samples.suffix(limit))
    }

    func start() async throws {
        guard let device = AVCaptureDevice.default(for: .audio) else { throw RecognitionError(message: "No hay ningún micrófono disponible.") }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioSignature.sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecognitionError(message: "No se pudo abrir el micrófono.") }
        session.addInput(input)
        session.addOutput(output)
        // Arrancar la captura bloquea unas décimas: se hace fuera del hilo principal.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.session.startRunning()
                continuation.resume()
            }
        }
        guard session.isRunning else { throw RecognitionError(message: "No se pudo abrir el micrófono.") }
    }

    func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length >= 4 else { return }
        var chunk = [Float](repeating: 0, count: length / 4)
        let status = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        guard status == kCMBlockBufferNoErr else { return }
        lock.lock()
        samples.append(contentsOf: chunk)
        lock.unlock()
    }
}
