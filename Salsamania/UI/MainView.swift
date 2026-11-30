import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let theme = model.theme
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                Group {
                    if Ink.modern {
                        ModernLayout(theme: theme)
                    } else {
                        HStack(spacing: 0) {
                            VStack(spacing: 16) {
                                DeckView(deck: model.audio.deckA, color: theme.waveA, waveOnTop: true)
                                LogoView(theme: theme, text: model.settings.logoText.trimmed, original: model.settings.usesOriginalLogo)
                                DeckView(deck: model.audio.deckB, color: theme.waveB, waveOnTop: false)
                            }
                            .padding(24)
                            .frame(width: (geo.size.width - Sidebar.width) / 2)

                            QueueView()
                                .padding(16)
                                .frame(maxWidth: .infinity)

                            Sidebar()
                        }
                    }
                }
                .environment(\.colorScheme, Ink.windowScheme)
                // Con un panel abierto, la mezcla de detrás se desenfoca igual que con los diálogos.
                .blur(radius: model.panel == nil ? 0 : 5)
                // El desenfoque aparece de golpe: animar su radio obliga a recalcularlo en cada fotograma.
                .animation(nil, value: model.panel == nil)

                if let panel = model.panel {
                    Color.black.opacity(0.45)
                        .contentShape(Rectangle())
                        .onTapGesture { model.panel = nil }
                    // El panel sale junto a la barra lateral: por la derecha en Clásico y por la izquierda en Moderno.
                    PanelContainer(panel: panel)
                        .frame(width: (geo.size.width - Sidebar.width) * (panel.isWide ? 11.0 / 12.0 : 0.42))
                        .padding(Ink.modern ? .leading : .trailing, Sidebar.width)
                        .frame(maxWidth: Ink.modern ? .infinity : nil, alignment: .leading)
                        .transition(.move(edge: Ink.modern ? .leading : .trailing).combined(with: .opacity))
                    Sidebar().environment(\.colorScheme, Ink.windowScheme)
                        .frame(maxWidth: Ink.modern ? .infinity : nil, alignment: .leading)
                }

                if let toast = model.toast {
                    Text(toast)
                        .font(.gl(.callout).weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(model.toastIsError ? AnyShapeStyle(Color.red) : AnyShapeStyle(.regularMaterial), in: Capsule())
                        .foregroundStyle(model.toastIsError ? .white : .primary)
                        .shadow(radius: 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 18)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .background { if Ink.modern { Ink.windowBackground.ignoresSafeArea() } else { AppBackground(theme: theme) } }
            // Con un diálogo abierto, lo de detrás se desenfoca un poco.
            .blur(radius: model.dialog == nil ? 0 : 5)
            .overlay {
                if let dialog = model.dialog {
                    DialogOverlay(dialog: dialog, model: model).id(dialog.id).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: model.dialog?.id)
            .animation(.easeOut(duration: 0.18), value: model.panel)
            .animation(.easeOut(duration: 0.2), value: model.toast)
            .animation(.easeInOut(duration: 1), value: theme.id)
            .tint(theme.primary)
            .font(.gl(.body))
            // En Moderno la barra de título acompaña al esquema; en Clásico sigue la apariencia del sistema.
            .preferredColorScheme(Ink.modern ? Ink.windowScheme : nil)
            // Soltar archivos de audio desde Finder abre "Agregar MP3" con ellos.
            .dropDestination(for: URL.self) { urls, _ in model.importDropped(urls) }
        }
    }
}

/// Fondo: gradiente vertical de los colores de cada deck sobre negro, oscurecido a la izquierda.
struct AppBackground: View {
    let theme: ColorScheme11

    var body: some View {
        ZStack {
            Color.black
            LinearGradient(colors: [theme.waveA.opacity(0.35), theme.waveB.opacity(0.35)], startPoint: .top, endPoint: .bottom)
            LinearGradient(stops: [.init(color: .black.opacity(0.42), location: 0), .init(color: .clear, location: 0.52)], startPoint: .leading, endPoint: .trailing)
        }
        .ignoresSafeArea()
    }
}

/// Logo con el degradado del tema activo. Ocupa todo el alto libre entre los dos decks.
struct LogoView: View {
    let theme: ColorScheme11
    var text: String = AppSettings.defaultLogoText
    var original = true

    private var image: NSImage? {
        original ? LogoRenderer.image(for: theme) : LogoRenderer.image(text: text, theme: theme)
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .overlay { LogoShine(image: image).allowsHitTesting(false) }
            } else {
                Image("Logo").resizable().scaledToFit()
            }
        }
        .opacity(0.9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 22)
        .accessibilityLabel(original ? AppSettings.defaultLogoText : text)
    }
}

/// Franja de luz que cruza el logo cada pocos segundos, como en la app original.
/// Va con Core Animation para que no dependa del hilo principal.
struct LogoShine: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> ShineView { ShineView() }
    func updateNSView(_ view: ShineView, context: Context) { view.setImage(image) }

    final class ShineView: NSView {
        private let maskLayer = CALayer()
        private let band = CAGradientLayer()
        private var animatedSize = CGSize.zero
        private weak var shown: NSImage?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            maskLayer.contentsGravity = .resizeAspect
            band.colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(0.35).cgColor,
                           NSColor.white.withAlphaComponent(0).cgColor]
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.setAffineTransform(CGAffineTransform(rotationAngle: -18 * .pi / 180))
            layer?.addSublayer(band)
            layer?.mask = maskLayer
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func setImage(_ image: NSImage) {
            guard shown !== image else { return }
            shown = image
            maskLayer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            maskLayer.frame = bounds
            let width = max(60, bounds.width * 0.22)
            band.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height * 2.5)
            band.position = CGPoint(x: -width * 2, y: bounds.midY)
            CATransaction.commit()
            guard bounds.size != animatedSize, bounds.width > 0 else { return }
            animatedSize = bounds.size
            band.removeAllAnimations()
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            // Cruza el logo en algo más de un segundo y descansa el resto de los 4 s, como el original.
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -bounds.width * 0.4
            sweep.toValue = bounds.width * 3.2
            sweep.duration = 4
            sweep.repeatCount = .infinity
            sweep.isRemovedOnCompletion = false
            band.add(sweep, forKey: "sweep")
        }
    }
}

/// Genera el logo SVG sustituyendo los dos colores de su degradado por los del tema.
enum LogoRenderer {
    private static var cache: [String: NSImage] = [:]
    private static let source: String? = Bundle.main.url(forResource: "Logo", withExtension: "svg").flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private static func rgb(_ color: Color) -> String {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return "rgb(\(Int((c.redComponent * 255).rounded())),\(Int((c.greenComponent * 255).rounded())),\(Int((c.blueComponent * 255).rounded())))"
    }

    static func image(for theme: ColorScheme11) -> NSImage? {
        if let hit = cache[theme.id] { return hit }
        guard let source else { return nil }
        // El dibujo no llena su lienzo: se recorta al contenido para que el logo aproveche todo el alto.
        let svg = source.replacingOccurrences(of: "width=\"885\" height=\"286\" viewBox=\"0 0 885 286\"",
                                              with: "width=\"721\" height=\"260\" viewBox=\"74 11 721 260\"")
            .replacingOccurrences(of: "rgb(235,179,5)", with: rgb(theme.waveA))
            .replacingOccurrences(of: "rgb(236,72,153)", with: rgb(theme.waveB))
        guard let data = svg.data(using: .utf8), let vector = NSImage(data: data) else { return nil }
        // Se convierte una sola vez a mapa de bits: como SVG se volvía a trazar en cada redibujado de la ventana.
        let image = rasterize(vector, width: 1800) ?? vector
        cache[theme.id] = image
        return image
    }

    private static func rasterize(_ image: NSImage, width: Int) -> NSImage? {
        guard image.size.width > 0 else { return nil }
        let height = Int((CGFloat(width) * image.size.height / image.size.width).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = context.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: width, height: height))
    }

    // MARK: - Logo con texto libre

    private static var textCache: [String: NSImage] = [:]

    private static func cgColor(_ color: Color) -> CGColor {
        (NSColor(color).usingColorSpace(.sRGB) ?? .white).cgColor
    }

    /// Dibuja el texto con el estilo del logo: letra script, relleno con el degradado del tema,
    /// contorno negro con relieve, trazo inferior e inclinación hacia arriba.
    static func image(text: String, theme: ColorScheme11) -> NSImage? {
        let key = theme.id + "|" + text
        if let hit = textCache[key] { return hit }
        let font = CTFontCreateWithName("Lobster-Regular" as CFString, 220, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let letters = CGMutablePath()
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = (attributes[kCTFontAttributeName] as! CTFont?) ?? font
            for i in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) else { continue }
                letters.addPath(glyph, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
            }
        }
        let box = letters.boundingBoxOfPath
        guard !box.isNull, box.width > 1 else { return nil }

        // Trazo inferior: grueso a la izquierda y afinado hacia la derecha.
        let swoosh = CGMutablePath()
        let left = box.minX + box.width * 0.10, right = box.maxX + box.width * 0.02
        let top = box.minY - 34
        swoosh.move(to: CGPoint(x: left, y: top))
        swoosh.addQuadCurve(to: CGPoint(x: right, y: top + 26), control: CGPoint(x: (left + right) / 2, y: top - 18))
        swoosh.addQuadCurve(to: CGPoint(x: left - 10, y: top - 46), control: CGPoint(x: (left + right) / 2, y: top - 52))
        swoosh.closeSubpath()

        // Inclinación ascendente, como el logo original.
        var tilt = CGAffineTransform(rotationAngle: 0.105)
        guard let shape = { () -> CGPath? in
            let all = CGMutablePath()
            all.addPath(letters)
            all.addPath(swoosh)
            return all.copy(using: &tilt)
        }() else { return nil }

        let outline: CGFloat = 26, depth: CGFloat = 14
        let bounds = shape.boundingBoxOfPath.insetBy(dx: -(outline + depth + 8), dy: -(outline + depth + 8))
        let width = Int(bounds.width.rounded(.up)), height = Int(bounds.height.rounded(.up))
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
        ctx.setLineJoin(.round)

        // Contorno negro con relieve hacia abajo a la derecha.
        ctx.setFillColor(CGColor(gray: 0.04, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 0.04, alpha: 1))
        ctx.setLineWidth(outline)
        for step in stride(from: depth, through: 0, by: -2) {
            ctx.saveGState()
            ctx.translateBy(x: step, y: -step)
            ctx.addPath(shape)
            ctx.drawPath(using: .fillStroke)
            ctx.restoreGState()
        }
        // Relleno con el degradado del tema, de arriba abajo.
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        let fill = shape.boundingBoxOfPath
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [cgColor(theme.waveA), cgColor(theme.waveB)] as CFArray, locations: [0.15, 0.85]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: fill.midX, y: fill.maxY), end: CGPoint(x: fill.midX, y: fill.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
        guard let cg = ctx.makeImage() else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: width, height: height))
        if textCache.count > 40 { textCache.removeAll() }
        textCache[key] = image
        return image
    }
}

struct Sidebar: View {
    static let width: CGFloat = 44
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            item(.library, "asset:IconLibrary", "Biblioteca")
            item(.download, "asset:IconDownload", "Descargar", badge: model.downloads.activeCount)
            item(.addMP3, "asset:IconAddMP3", "Agregar MP3")
            item(.history, "asset:IconHistory", "Historial")
            item(.playlists, "asset:IconPlaylist", "Playlists")
            item(.effects, "asset:IconSound", "Efectos de ambiente")
            item(.automations, "asset:IconRobot", "Automatizaciones")
            Spacer()
            // Solo aparece cuando hay algo que arreglar.
            if !model.library.missingFiles.isEmpty {
                item(.problems, "asset:IconWarning", "Solución de problemas", badge: model.library.missingFiles.count, color: Color(hex: 0xfbbf24))
            }
            item(.artists, "asset:IconArtists", "Artistas")
            item(.tags, "asset:IconTags", "Etiquetas")
            item(.settings, "asset:IconSettings", "Ajustes")
        }
        .padding(.vertical, 12)
        .frame(width: Sidebar.width)
        .frame(maxHeight: .infinity)
        .background(Ink.modern ? Ink.windowBackground : Color.black.opacity(0.1))
    }

    private func isActive(_ panel: Panel) -> Bool {
        if model.panel == panel { return true }
        if panel == .library, case .wave = model.panel { return true }
        if panel == .library, case .batch = model.panel { return true }
        if panel == .download, case .downloadPlaylist = model.panel { return true }
        return false
    }

    private func item(_ panel: Panel, _ icon: String, _ help: String, badge: Int = 0, color: Color? = nil) -> some View {
        let active = isActive(panel)
        return Button {
            model.panel = active ? nil : panel
        } label: {
            Group {
                // "asset:Nombre" usa un icono propio del catálogo; el resto son símbolos del sistema.
                if icon.hasPrefix("asset:") {
                    Image(String(icon.dropFirst(6))).resizable().scaledToFit().frame(width: 20, height: 20)
                } else {
                    Image(systemName: icon).font(.system(size: 16))
                }
            }
                .frame(width: 32, height: 32)
                .background(active ? (Ink.modern ? model.theme.primary : Color.white.opacity(0.92)) : .clear,
                            in: RoundedRectangle(cornerRadius: Ink.radius(7, modern: 10), style: .continuous))
                .foregroundStyle(active ? (Ink.modern ? Ink.onAccent : Color.black) : (color ?? Ink.fg.opacity(0.6)))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)").font(.gl(size: 9, weight: .bold)).foregroundStyle(.white)
                            .frame(minWidth: 20, minHeight: 20).background(.red, in: Circle()).offset(x: 8, y: -8)
                    }
                }
        }
        .buttonStyle(.plain)
        .tip(help)
        .accessibilityLabel(help)
    }
}

/// Panel secundario superpuesto, con apariencia estándar de macOS.
struct PanelContainer: View {
    let panel: Panel
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch panel {
            case .library: LibraryPanel()
            case .history: HistoryPanel()
            case .download: DownloadPanel()
            case .addMP3: AddMP3Panel()
            case .playlists: PlaylistsPanel()
            case .artists: ArtistsPanel()
            case .tags: TagsPanel()
            case .settings: SettingsPanel()
            case .problems: ProblemsPanel()
            case .effects: EffectsPanel()
            case .automations: AutomationsPanel()
            case .edit(let id): EditPanel(songID: id).id(id)
            case .batch(let ids): BatchEditPanel(songIDs: ids).id(ids)
            case .downloadPlaylist(let list): PlaylistDownloadPanel(listID: list).id(list)
            case .wave(let id): WavePanel(songID: id).id(id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(panel.isWide ? Ink.gray(1) : Ink.gray(0.955))
        // Los paneles van siempre en claro, con controles estándar de macOS; la ventana principal conserva el tema.
        .buttonStyle(PanelButtonStyle())
        .environment(\.colorScheme, Ink.panelScheme)
    }
}

/// Encabezado común de los paneles.
struct PanelHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Text(title).font(.gl(.title2).weight(.semibold))
            Spacer()
            trailing
            // Los paneles se cierran haciendo clic fuera. Esc también los cierra: este botón no se ve.
            Button("Cerrar panel") { model.panel = nil }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.plain).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
    }
}

extension PanelHeader where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}

/// Botón de los paneles claros: fondo blanco con borde y sombra, para que se lea como botón.
struct PanelButtonStyle: ButtonStyle {
    /// Acción principal del panel: relleno con el color del tema y texto blanco.
    var primary = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, primary: primary) }

    private struct Face: View {
        let configuration: Configuration
        let primary: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Ink.radius(6, modern: 13), style: .continuous)
            let text: Color = primary ? Ink.onAccent : (configuration.role == .destructive ? (Ink.panelDark ? Color(hex: 0xf87171) : Color(hex: 0xb91c1c)) : Ink.gray(0.12))
            configuration.label
                .font(.gl(.body).weight(primary ? .semibold : .medium))
                .foregroundStyle(text)
                .lineLimit(1)
                .padding(.horizontal, primary ? 16 : 12)
                .frame(minHeight: 26)
                .background {
                    if primary {
                        shape.fill(.tint).brightness(configuration.isPressed ? -0.12 : hovering && enabled ? 0.06 : 0)
                    } else {
                        shape.fill(configuration.isPressed ? Ink.gray(0.86) : hovering && enabled ? Ink.gray(0.96) : Ink.gray(1))
                    }
                }
                .overlay { if !primary { shape.strokeBorder(Ink.gray(0.68), lineWidth: 1) } }
                .shadow(color: .black.opacity((primary ? 0.18 : 0.10) * Ink.controlShadow), radius: 1, y: 1)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}

/// Fondo común de los botones de la ventana principal (sobre el fondo oscuro del tema).
struct DarkButtonBackground<S: InsettableShape>: View {
    let shape: S
    var body: some View {
        if Ink.modern {
            shape.fill(Ink.fg.opacity(0.07)).overlay(shape.strokeBorder(Ink.fg.opacity(0.10), lineWidth: 1))
        } else {
            shape.fill(.white.opacity(0.16)).overlay(shape.strokeBorder(.white.opacity(0.28), lineWidth: 1))
        }
    }
}

/// Botón que actúa mientras se mantiene pulsado. Informa la posición horizontal (0…1) del clic.
struct HoldButton<Label: View>: View {
    var onPress: (Double) -> Void
    var onRelease: () -> Void
    @ViewBuilder var label: Label
    @State private var pressed = false

    var body: some View {
        GeometryReader { geo in
            label
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !pressed else { return }
                        pressed = true
                        onPress(geo.size.width > 0 ? Double(value.startLocation.x / geo.size.width) : 0)
                    }
                    .onEnded { _ in
                        pressed = false
                        onRelease()
                    })
        }
        .accessibilityAddTraits(.isButton)
    }
}
