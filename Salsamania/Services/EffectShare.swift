import AppKit
import SwiftUI

/// Ficha de un efecto de sonido para compartirlo con otra persona que use la app.
///
/// Viaja de dos formas, según de dónde salió el sonido:
/// - Si salió de YouTube, en una tarjeta (imagen con QR) que lleva el vídeo y el recorte; quien la recibe baja el audio.
/// - Si salió de un archivo, en un `.salsamania` que lleva el audio ya recortado dentro.
/// En los dos casos, quien lo recibe solo pega o suelta: el efecto se agrega sin preguntar nada.
struct SharedEffect: Equatable {
    /// Prefijo propio en el QR: las versiones que solo conocen tarjetas de canción no lo confunden con una.
    static let cardPrefix = "salsamania-fx:"

    var name: String
    /// Portada: un emoji o una letra.
    var emoji: String
    var volume: Double = 1
    /// Vídeo de YouTube con el sonido, y el tramo que se usa de él.
    var video: String?
    var start: Double?
    var end: Double?
    /// Audio ya recortado (solo en el archivo) y su formato.
    var audio: Data?
    var audioExtension = "m4a"

    private static func isVideo(_ text: String) -> Bool { text.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil }

    // MARK: Tarjeta

    func cardPayload() -> String {
        var object: [String: Any] = ["v": SharedSong.formatVersion, "t": String(name.prefix(60)), "m": emoji]
        if let video { object["y"] = video }
        if let start { object["s"] = (start * 100).rounded() / 100 }
        if let end { object["e"] = (end * 100).rounded() / 100 }
        let percent = Int((volume * 100).rounded())
        if percent != 100 { object["l"] = percent }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return Self.cardPrefix + data.base64EncodedString()
    }

    /// Lee la ficha del texto de un QR. Devuelve nil si ese QR no es de una tarjeta de efecto.
    init?(cardPayload text: String) {
        guard text.hasPrefix(Self.cardPrefix), let data = Data(base64Encoded: String(text.dropFirst(Self.cardPrefix.count))),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["v"] as? Int ?? 1) <= SharedSong.formatVersion,
              let video = object["y"] as? String, Self.isVideo(video),
              let name = (object["t"] as? String)?.trimmed, !name.isEmpty else { return nil }
        self.init(name: name, emoji: (object["m"] as? String)?.nilIfEmpty ?? "🎉",
                  volume: min(1, max(0, Double(object["l"] as? Int ?? 100) / 100)), video: video,
                  start: (object["s"] as? Double).flatMap { $0 > 0 ? $0 : nil }, end: (object["e"] as? Double).flatMap { $0 > 0 ? $0 : nil })
    }

    init(name: String, emoji: String, volume: Double = 1, video: String? = nil, start: Double? = nil, end: Double? = nil,
         audio: Data? = nil, audioExtension: String = "m4a") {
        self.name = name
        self.emoji = emoji
        self.volume = volume
        self.video = video
        self.start = start
        self.end = end
        self.audio = audio
        self.audioExtension = audioExtension
    }

    // MARK: Archivo

    func encodedFile() -> Data {
        var object: [String: Any] = ["salsamania": SharedSong.formatVersion, "tipo": "efecto", "nombre": name, "portada": emoji, "volumen": volume]
        if let audio {
            object["audio"] = audio.base64EncodedString()
            object["formato"] = audioExtension
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// Lee un `.salsamania`. Devuelve nil si el archivo no es de un efecto (será de una canción).
    static func decodeFile(_ data: Data) throws -> SharedEffect? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["tipo"] as? String == "efecto" else { return nil }
        if let version = object["salsamania"] as? Int, version > SharedSong.formatVersion {
            throw ToolError(message: "Este efecto se compartió desde una versión más nueva de Salsamanía. Actualiza la app para abrirlo.")
        }
        guard let name = (object["nombre"] as? String)?.trimmed, !name.isEmpty,
              let audio = (object["audio"] as? String).flatMap({ Data(base64Encoded: $0) }), !audio.isEmpty else {
            throw ToolError(message: "El archivo está incompleto: le falta el nombre o el sonido")
        }
        let format = (object["formato"] as? String ?? "m4a").lowercased()
        return SharedEffect(name: name, emoji: (object["portada"] as? String)?.nilIfEmpty ?? "🎉",
                            volume: min(1, max(0, object["volumen"] as? Double ?? 1)), audio: audio,
                            audioExtension: ["m4a", "mp3", "wav"].contains(format) ? format : "m4a")
    }

    var fileName: String {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: " ").trimmed
        return String(safe.prefix(120)) + "." + SharedSong.fileExtension
    }
}

/// Diseño de la tarjeta de un efecto: su portada en grande, el nombre y el QR.
private struct EffectCardView: View {
    let shared: SharedEffect
    let theme: ColorScheme11
    let code: CGImage

    /// Dibuja la tarjeta y la devuelve como PNG.
    @MainActor
    static func png(shared: SharedEffect, theme: ColorScheme11) -> Data? {
        guard let code = SongCard.qr(shared.cardPayload()) else { return nil }
        let renderer = ImageRenderer(content: EffectCardView(shared: shared, theme: theme, code: code))
        renderer.scale = 1
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private let ink = Color.white
    private var isLetter: Bool { shared.emoji.count == 1 && shared.emoji.allSatisfy { $0.isLetter || $0.isNumber } }

    var body: some View {
        ZStack {
            Color(hex: 0x0b0b0d)
            RadialGradient(colors: [theme.waveA.opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 760)
            RadialGradient(colors: [theme.waveB.opacity(0.32), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 820)
            VStack(alignment: .leading, spacing: 0) {
                Text("SALSAMANÍA · EFECTO DE SONIDO").font(.gl(size: 26, weight: .bold)).kerning(6).foregroundStyle(ink.opacity(0.55))
                Spacer().frame(height: 40)
                Group {
                    if isLetter {
                        Text(shared.emoji.uppercased()).font(.system(size: 200, weight: .heavy, design: .rounded)).foregroundStyle(theme.waveA)
                    } else {
                        Text(shared.emoji).font(.system(size: 200))
                    }
                }
                .frame(height: 240)
                Spacer().frame(height: 20)
                Text(shared.name).font(.gl(size: 84, weight: .bold)).foregroundStyle(ink)
                    .lineLimit(2).minimumScaleFactor(0.5).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 30)
                HStack(alignment: .bottom, spacing: 36) {
                    Text("Copia esta imagen y pégala en Salsamanía, o suéltala ahí, para agregar el efecto.")
                        .font(.gl(size: 24, weight: .regular)).foregroundStyle(ink.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Margen blanco alrededor: sin él, los lectores no encuentran el código.
                    Image(decorative: code, scale: 1).interpolation(.none).resizable()
                        .frame(width: SongCard.qrSide, height: SongCard.qrSide)
                        .padding(22)
                        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color.white))
                }
            }
            .padding(64)
        }
        .frame(width: SongCard.side, height: SongCard.side)
    }
}

extension AppModel {
    /// Comparte un efecto: con una tarjeta si su sonido salió de YouTube, o con un archivo que lleva el sonido dentro.
    func shareEffect(_ pad: SoundBoard.Pad) {
        if let video = pad.video {
            let shared = SharedEffect(name: pad.name, emoji: pad.emoji, volume: pad.volume, video: video, start: pad.start, end: pad.end)
            let theme = self.theme
            Task { @MainActor in
                guard let data = EffectCardView.png(shared: shared, theme: theme), let image = NSImage(data: data) else {
                    self.showToast("No se pudo crear la tarjeta", error: true)
                    return
                }
                self.shareCard = ShareCard(title: pad.name, image: image, png: data)
            }
            return
        }
        // Sin vídeo no hay de dónde bajar el sonido: va dentro de un archivo, ya recortado y comprimido.
        let source = audio.effects.fileURL(for: pad)
        Task { @MainActor in
            do {
                let fm = FileManager.default
                let ffmpeg = try Tools.require("ffmpeg")
                // La carpeta no se borra: el archivo tiene que seguir ahí mientras esté en el portapapeles.
                let work = fm.temporaryDirectory.appendingPathComponent("salsamania-share-\(UUID().uuidString)")
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                let clip = work.appendingPathComponent("audio.m4a")
                let from = max(0, pad.start ?? 0)
                let length = min(SoundBoard.maxSeconds, pad.end.map { max(0.05, $0 - from) } ?? SoundBoard.maxSeconds)
                let result = try await Tools.run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-ss", String(from), "-i", source.path, "-vn",
                                                          "-t", String(length), "-c:a", "aac", "-b:a", "128k", clip.path])
                guard result.status == 0, let sound = try? Data(contentsOf: clip), !sound.isEmpty else {
                    throw ToolError(message: "No se pudo preparar el sonido para compartirlo")
                }
                try? fm.removeItem(at: clip)
                let shared = SharedEffect(name: pad.name, emoji: pad.emoji, volume: pad.volume, audio: sound)
                let file = work.appendingPathComponent(shared.fileName)
                try shared.encodedFile().write(to: file)
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.writeObjects([file as NSURL])
                self.showToast("Efecto copiado como archivo: pégalo en el chat")
            } catch {
                self.report(error)
            }
        }
    }

    /// Recibe un efecto compartido (de una tarjeta o de un archivo) y lo agrega al panel de efectos, sin preguntar.
    func openShared(_ effect: SharedEffect) {
        let board = audio.effects
        shareCard = nil
        if board.pads.contains(where: { $0.name == effect.name && $0.video == effect.video && $0.start == effect.start && $0.end == effect.end }) {
            showToast("Ya tienes el efecto «\(effect.name)»")
            return
        }
        // Del archivo: el sonido viene dentro.
        if let sound = effect.audio {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("salsamania-fx-\(UUID().uuidString).\(effect.audioExtension)")
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try sound.write(to: temp)
                try board.add(name: effect.name, emoji: effect.emoji, file: temp, volume: effect.volume)
                showToast("Efecto «\(effect.name)» agregado")
            } catch {
                report(error)
            }
            return
        }
        // De la tarjeta: se baja el audio del vídeo y se le pone el mismo recorte.
        guard let video = effect.video else { return }
        let key = effect.cardPayload()
        guard !incomingEffects.contains(key) else {
            showToast("El efecto «\(effect.name)» ya se está bajando")
            return
        }
        incomingEffects.insert(key)
        showToast("Bajando el efecto «\(effect.name)»…")
        Task { @MainActor in
            defer { self.incomingEffects.remove(key) }
            do {
                let file = try await DownloadManager.downloadEffectAudio(videoID: video)
                defer { try? FileManager.default.removeItem(at: file) }
                try board.add(name: effect.name, emoji: effect.emoji, file: file, volume: effect.volume, video: video, start: effect.start, end: effect.end)
                self.showToast("Efecto «\(effect.name)» agregado")
            } catch {
                self.report(error)
            }
        }
    }
}
