import AppKit
import CoreImage
import SwiftUI
import Vision

// Tarjeta de canción: una imagen que se ve bien en un chat y lleva la ficha dentro, en un código QR.
// El QR va dibujado (no en los metadatos) porque las apps de mensajería recomprimen las fotos y borran
// los metadatos; un QR grande y con pocos datos sobrevive a la recompresión y a una reducción a la mitad.

extension SharedSong {
    private static let cardPrefix = "salsamania:"

    /// Ficha en su forma más corta, para que el QR tenga pocos módulos y se lea aunque la imagen pierda calidad.
    /// Deja fuera la nota y el compositor; el archivo `.salsamania` sí los lleva.
    func cardPayload() -> String {
        var object: [String: Any] = ["v": Self.formatVersion, "y": videoID, "t": String(title.prefix(80))]
        if !artists.isEmpty { object["a"] = artists.prefix(4).map { String($0.prefix(40)) } }
        if !tags.isEmpty { object["g"] = Array(tags.prefix(6)) }
        if let cantante { object["c"] = String(cantante.prefix(40)) }
        if let start { object["s"] = (start * 10).rounded() / 10 }
        if let end { object["e"] = (end * 10).rounded() / 10 }
        if speed != 0 { object["p"] = speed }
        if noCrossfade { object["x"] = 1 }
        if noCrossfadeIn { object["i"] = 1 }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        // En base64: el texto del QR queda en caracteres simples y las tildes llegan intactas.
        return Self.cardPrefix + data.base64EncodedString()
    }

    /// Lee la ficha del texto de un QR. Devuelve nil si ese QR no es de una tarjeta de Salsamanía.
    init?(cardPayload text: String) {
        guard text.hasPrefix(Self.cardPrefix), let data = Data(base64Encoded: String(text.dropFirst(Self.cardPrefix.count))),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["v"] as? Int ?? 1) <= Self.formatVersion,
              let video = object["y"] as? String, video.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil,
              let title = (object["t"] as? String)?.trimmed, !title.isEmpty else { return nil }
        self.init(videoID: video, title: title, artists: object["a"] as? [String] ?? [], cantante: object["c"] as? String, compositor: nil,
                  tags: object["g"] as? [String] ?? [], start: object["s"] as? Double, end: object["e"] as? Double,
                  speed: min(50, max(-50, object["p"] as? Int ?? 0)), noCrossfade: (object["x"] as? Int ?? 0) == 1,
                  noCrossfadeIn: (object["i"] as? Int ?? 0) == 1, note: nil)
    }
}

enum SongCard {
    /// Lado de la tarjeta, en píxeles.
    static let side: CGFloat = 1080
    /// Lado del QR. Con menos de unos 4 px por módulo deja de leerse tras recomprimir la imagen.
    static let qrSide: CGFloat = 400

    static func qr(_ text: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let raw = filter.outputImage, raw.extent.width > 0 else { return nil }
        // Ampliación sin suavizado: los módulos deben quedar con bordes nítidos.
        let scale = (qrSide / raw.extent.width).rounded(.down)
        let scaled = raw.transformed(by: CGAffineTransform(scaleX: max(1, scale), y: max(1, scale))).samplingNearest()
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }

    /// Dibuja la tarjeta y la devuelve como PNG.
    @MainActor
    static func png(song: Song, shared: SharedSong, peaks: [Float], theme: ColorScheme11) -> Data? {
        guard let code = qr(shared.cardPayload()) else { return nil }
        let renderer = ImageRenderer(content: SongCardView(song: song, shared: shared, peaks: peaks, theme: theme, code: code))
        renderer.scale = 1
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Texto de los códigos QR que haya en una imagen.
    static func texts(_ image: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.compactMap(\.payloadStringValue) ?? []
    }

    static func texts(_ image: NSImage) -> [String] {
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil).map { texts($0) } ?? []
    }

    /// Busca en una imagen el QR de una tarjeta y devuelve su ficha.
    static func read(_ image: CGImage) -> SharedSong? {
        texts(image).compactMap { SharedSong(cardPayload: $0) }.first
    }

    static func read(_ image: NSImage) -> SharedSong? {
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil).flatMap(read)
    }
}

/// Diseño de la tarjeta: fondo oscuro, la onda de la canción con sus marcas, los datos y el QR.
private struct SongCardView: View {
    let song: Song
    let shared: SharedSong
    let peaks: [Float]
    let theme: ColorScheme11
    let code: CGImage

    private let ink = Color.white
    private var facts: [String] {
        var items: [String] = shared.tags.prefix(3).map { $0 }
        if let bpm = song.bpm { items.append(String(format: "%.0f BPM", bpm)) }
        if let key = song.musicalKey { items.append(TrackAnalysis.camelot(for: key).map { "\($0) · \(key)" } ?? key) }
        items.append(song.durationText)
        return items
    }

    var body: some View {
        ZStack {
            Color(hex: 0x0b0b0d)
            // Dos manchas de color, las de los decks, para que el fondo no sea plano.
            RadialGradient(colors: [theme.waveA.opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 760)
            RadialGradient(colors: [theme.waveB.opacity(0.32), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 820)
            VStack(alignment: .leading, spacing: 0) {
                Text("SALSAMANÍA").font(.gl(size: 26, weight: .bold)).kerning(6).foregroundStyle(ink.opacity(0.55))
                Spacer().frame(height: 44)
                Text(shared.title).font(.gl(size: 84, weight: .bold)).foregroundStyle(ink)
                    .lineLimit(2).minimumScaleFactor(0.5).fixedSize(horizontal: false, vertical: true)
                Spacer().frame(height: 14)
                Text(shared.artists.isEmpty ? "Sin artista" : shared.artists.joined(separator: ", "))
                    .font(.gl(size: 40, weight: .medium)).foregroundStyle(ink.opacity(0.72)).lineLimit(1).minimumScaleFactor(0.6)
                Spacer().frame(height: 46)
                wave.frame(height: 190)
                Spacer(minLength: 30)
                HStack(alignment: .bottom, spacing: 36) {
                    VStack(alignment: .leading, spacing: 18) {
                        FlowLayout(spacing: 12) {
                            ForEach(facts, id: \.self) { fact in
                                Text(fact).font(.gl(size: 26, weight: .semibold)).foregroundStyle(ink).lineLimit(1)
                                    .padding(.horizontal, 20).frame(height: 50)
                                    .background(Capsule().fill(ink.opacity(0.12)))
                            }
                        }
                        Text("Suelta esta imagen en Salsamanía, o cópiala y pégala, para agregar la canción.")
                            .font(.gl(size: 24, weight: .regular)).foregroundStyle(ink.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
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

    /// Onda de la canción en barras, con lo que queda fuera de las marcas atenuado.
    private var wave: some View {
        Canvas { context, size in
            guard !peaks.isEmpty else { return }
            let bar: CGFloat = 6, gap: CGFloat = 4
            let count = max(1, Int(size.width / (bar + gap)))
            let total = Double(peaks.count) / AudioAnalysis.peaksPerSecond
            let from = total > 0 ? (shared.start ?? 0) / total : 0
            let to = total > 0 ? (shared.end ?? total) / total : 1
            for index in 0..<count {
                let lo = index * peaks.count / count
                let hi = max(lo + 1, min(peaks.count, (index + 1) * peaks.count / count))
                var peak: Float = 0
                for sample in lo..<hi where peaks[sample] > peak { peak = peaks[sample] }
                let height = max(6, CGFloat(peak) * size.height)
                let position = Double(index) / Double(count)
                let inside = position >= from && position <= to
                // El color va de un deck al otro a lo largo de la canción.
                let rect = CGRect(x: CGFloat(index) * (bar + gap), y: (size.height - height) / 2, width: bar, height: height)
                let shading = GraphicsContext.Shading.linearGradient(Gradient(colors: [theme.waveA, theme.waveB]),
                                                                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
                context.opacity = inside ? 1 : 0.28
                context.fill(Path(roundedRect: rect, cornerRadius: 3), with: shading)
            }
        }
    }
}

/// Tarjeta lista para mostrarse y copiarse.
struct ShareCard: Identifiable {
    let id = UUID()
    let title: String
    let image: NSImage
    let png: Data
}

extension AppModel {
    /// Crea la tarjeta de la canción (imagen con QR) y la muestra en una ventana propia, con un botón para copiarla.
    func shareSongCard(_ song: Song) {
        guard let shared = SharedSong(song: song) else {
            showToast("Esta canción no vino de YouTube, así que no se puede compartir", error: true)
            return
        }
        let theme = self.theme
        Task { @MainActor in
            // La onda puede tardar un instante si es la primera vez que se calcula.
            let peaks = await Task.detached(priority: .userInitiated) { AudioAnalysis.peaks(for: song) }.value
            guard let data = SongCard.png(song: song, shared: shared, peaks: peaks, theme: theme), let image = NSImage(data: data) else {
                self.showToast("No se pudo crear la tarjeta", error: true)
                return
            }
            self.shareCard = ShareCard(title: shared.title, image: image, png: data)
        }
    }

    /// Copia la tarjeta al portapapeles como imagen y cierra la ventana.
    func copyShareCard() {
        guard let card = shareCard else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // Como imagen para las apps de mensajería, y además en PNG para las que piden ese formato.
        pasteboard.writeObjects([card.image])
        pasteboard.setData(card.png, forType: .png)
        shareCard = nil
        showToast("Tarjeta copiada: pégala en el chat")
    }

    /// Busca una tarjeta (de canción o de efecto) en una imagen y, si la hay, la abre. Devuelve false si la imagen no es una tarjeta.
    @discardableResult
    func openSharedImage(_ image: NSImage) -> Bool {
        let texts = SongCard.texts(image)
        // Un efecto se agrega directamente, sin pasar por ningún formulario.
        if let effect = texts.compactMap({ SharedEffect(cardPayload: $0) }).first {
            openShared(effect)
            return true
        }
        guard let shared = texts.compactMap({ SharedSong(cardPayload: $0) }).first else { return false }
        openShared(shared)
        return true
    }

    /// ⌘V: si en el portapapeles hay una tarjeta (la imagen copiada o su archivo), la abre.
    func pasteSharedSong() -> Bool {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            if let file = urls.first(where: { $0.pathExtension.lowercased() == SharedSong.fileExtension }) {
                openSharedSong(file)
                return true
            }
            for url in urls { if let image = NSImage(contentsOf: url), openSharedImage(image) { return true } }
        }
        if let image = NSImage(pasteboard: pasteboard), openSharedImage(image) { return true }
        return false
    }
}
