import SwiftUI

struct DeckView: View {
    let deck: Deck
    let color: Color
    let waveOnTop: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            if waveOnTop { DeckWave(deck: deck, color: color) }
            header
            if !waveOnTop { DeckWave(deck: deck, color: color) }
        }
        .opacity(deck.status == .playing ? 1 : 0.4)
        .animation(.easeInOut(duration: 0.3), value: deck.status)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            CDView(cover: deck.cover, zoom: deck.song?.coverZoom ?? 0, color: color, spinning: deck.status == .playing,
                   canEject: deck.canEject, eject: deck.eject)
                .frame(width: 190, height: 190)

            VStack(alignment: .leading, spacing: 6) {
                artists
                title
                controls.padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Fila de controles: letra del deck, pre-escucha, velocidad y tiempo.
    private var controls: some View {
        HStack(spacing: 10) {
            Text(deck.name)
                .font(.gl(size: 15, weight: .bold)).foregroundStyle(Ink.onDeck)
                .frame(width: 30, height: 30).background(color, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityLabel("Deck \(deck.name)")
            if deck.status == .loading { ProgressView().controlSize(.small) }
            if let error = deck.loadError { Text(error).font(.gl(.callout)).foregroundStyle(.red) }
            if deck.song != nil {
                if !deck.status.isSounding { previewButton }
                speed
                Spacer()
                DeckTime(deck: deck)
            }
        }
    }

    @ViewBuilder private var artists: some View {
        if let song = deck.song {
            HStack(spacing: 6) {
                if song.artists.isEmpty {
                    Text("Sin artista").foregroundStyle(Ink.fg.opacity(0.6))
                } else {
                    ForEach(Array(song.artists.enumerated()), id: \.element.id) { index, artist in
                        Button(artist.name + (index < song.artists.count - 1 ? "," : "")) {
                            model.library.showOnly(artistID: artist.id)
                            model.panel = .library
                        }
                        .buttonStyle(.plain)
                        .tip("Ver canciones de este artista")
                    }
                }
                if let cantante = song.cantante {
                    Label(cantante, systemImage: "music.mic").foregroundStyle(Ink.fg.opacity(0.7))
                }
            }
            .font(.gl(.title3))
            .lineLimit(1)
        }
    }

    @ViewBuilder private var title: some View {
        if let song = deck.song {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button(song.name) { model.panel = .edit(song.id) }
                    .buttonStyle(.plain)
                    .font(.gl(size: 26, weight: .semibold))
                    .tip("Editar información")
                if let compositor = song.compositor, !song.artists.isEmpty {
                    Text("(\(compositor))").font(.gl(.title3)).foregroundStyle(Ink.fg.opacity(0.5))
                }
            }
            .lineLimit(1)
        } else {
            Text("Sin canción").font(.gl(size: 30, weight: .semibold)).foregroundStyle(Ink.fg.opacity(0.5))
        }
    }

    private var previewButton: some View {
        let active = model.audio.preview.source == "deck-\(deck.name)"
        return HoldButton(onPress: { _ in
            if let song = deck.song { model.audio.preview.start(song: song, source: "deck-\(deck.name)") }
        }, onRelease: { model.audio.preview.stop() }) {
            Image(systemName: "headphones").font(.system(size: 15)).foregroundStyle(active ? color : Ink.fg)
        }
        .frame(width: 34, height: 30)
        .background(DarkButtonBackground(shape: RoundedRectangle(cornerRadius: 7)))
        .tip("Mantén pulsado para escuchar en la salida secundaria")
        .accessibilityLabel("Pre-escucha del deck \(deck.name)")
    }

    private var speed: some View {
        HStack(spacing: 6) {
            DeckSpeedControl(deck: deck, color: color, baseSpeed: model.settings.baseSpeed)
            if model.settings.baseSpeed != 0 {
                Text("Base \(model.settings.baseSpeed > 0 ? "+" : "")\(model.settings.baseSpeed)")
                    .font(.gl(size: 15, weight: .medium)).foregroundStyle(Ink.fg.opacity(0.75))
                    .padding(.leading, 6)
                    .tip("Velocidad base, definida en Ajustes")
            }
        }
    }
}

/// Onda del deck. Vista aparte: es lo único que se refresca con cada avance de la reproducción.
struct DeckWave: View {
    let deck: Deck
    let color: Color
    var height: CGFloat = 132

    var body: some View {
        WaveformView(peaks: deck.peaks, duration: deck.duration, position: deck.position,
                     start: deck.startMark, end: deck.endMark, color: color,
                     cursor: deck.status == .fading ? .red : Ink.fg, shade: Ink.fg,
                     onSeek: deck.canSeek ? { deck.seek(to: $0) } : nil)
            .frame(height: height)
            .opacity(deck.status == .empty ? 0 : 1)
    }
}

/// Control de velocidad del deck: − valor +. Normalmente el valor es el ajuste guardado de la canción.
/// Mientras actúa el tempo igualado muestra la velocidad real de ese momento, en el color del deck, y los
/// botones quedan bloqueados hasta que vuelve sola al valor guardado.
/// Vista aparte porque durante ese regreso cambia en cada fotograma.
struct DeckSpeedControl: View {
    let deck: Deck
    let color: Color
    let baseSpeed: Int

    var body: some View {
        let synced = deck.isTempoSynced
        // Mismas unidades que el ajuste manual: puntos porcentuales sobre la velocidad base.
        let shown = synced ? Int(((deck.rate - 1) * 100 - Double(baseSpeed)).rounded()) : deck.speedAdded
        HStack(spacing: 6) {
            button("minus", delta: -1, label: "Bajar velocidad", locked: synced)
            Text(shown > 0 ? "+\(shown)" : "\(shown)")
                .font(.gl(size: 17, weight: .semibold).monospacedDigit())
                .foregroundStyle(synced ? color : shown > 0 ? .green : shown < 0 ? .red : Ink.fg)
                .frame(minWidth: 38)
                .onTapGesture(count: 2) { deck.resetSpeed() }
                .tip(synced
                     ? "Tempo igualado: la canción entró con la velocidad ajustada para acercarse a la que salía. Vuelve sola a \(deck.speedAdded > 0 ? "+" : "")\(deck.speedAdded); mientras tanto el control está bloqueado."
                     : "Velocidad (doble clic para restablecer)")
                .accessibilityLabel(synced ? "Velocidad \(shown), tempo igualado" : "Velocidad \(shown)")
            button("plus", delta: 1, label: "Subir velocidad", locked: synced)
        }
    }

    private func button(_ icon: String, delta: Int, label: String, locked: Bool) -> some View {
        Button { deck.changeSpeed(by: delta) } label: {
            Image(systemName: icon).font(.system(size: 13, weight: .bold)).foregroundStyle(Ink.fg)
                .frame(width: 34, height: 30)
                .background(DarkButtonBackground(shape: RoundedRectangle(cornerRadius: Ink.radius(7, modern: 15))))
                .contentShape(Rectangle())
                .opacity(locked ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .tip(locked ? "Bloqueado mientras dura el tempo igualado" : label)
        .accessibilityLabel("\(label) del deck \(deck.name)")
    }
}

struct DeckTime: View {
    let deck: Deck

    var body: some View {
        Text("\(Song.format(seconds: deck.position)) / \(Song.format(seconds: deck.endMark))")
            .font(.gl(.callout).monospacedDigit()).foregroundStyle(Ink.fg.opacity(0.7))
    }
}

/// CD con la portada, que gira en sentido antihorario mientras suena (8 s por vuelta).
struct CDView: View {
    let cover: NSImage?
    let zoom: Double
    let color: Color
    let spinning: Bool
    var canEject = false
    var eject: () -> Void = {}
    @State private var hovering = false
    @State private var rendered: CGImage?

    /// Cambia cuando cambia lo que se ve en el disco.
    private var artKey: String {
        "\(cover.map { ObjectIdentifier($0).hashValue } ?? 0)|\(zoom)|\(color.description)"
    }

    var body: some View {
        // El giro lo hace Core Animation en su propio hilo: no depende de que la interfaz esté libre,
        // así que no da saltos cuando se abre un panel o se escribe en un campo.
        SpinningDisc(image: rendered, spinning: spinning)
            .task(id: artKey) { rendered = DiscArt.render(cover: cover, zoom: zoom, color: color) }
        .overlay { shine }
        .shadow(color: .black.opacity(0.50), radius: 14, y: 8)
        .overlay {
            if hovering && canEject {
                Circle().fill(.black.opacity(0.55))
                Image(systemName: "eject.fill").font(.gl(.largeTitle)).foregroundStyle(.white)
            }
        }
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .onTapGesture { if canEject { eject() } }
        .tip(canEject ? "Expulsar disco" : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disco")
        .accessibilityAddTraits(canEject ? .isButton : [])
        .accessibilityAction { if canEject { eject() } }
    }

    /// Parte fija: brillo, aro y eje. La luz no gira con el disco.
    private var shine: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                // Reflejos opuestos, como en un disco real.
                Circle().fill(AngularGradient(stops: [
                    .init(color: .clear, location: 0.00), .init(color: .white.opacity(0.26), location: 0.07), .init(color: .clear, location: 0.15),
                    .init(color: .clear, location: 0.50), .init(color: .white.opacity(0.16), location: 0.57), .init(color: .clear, location: 0.65),
                    .init(color: .clear, location: 1.00),
                ], center: .center, angle: .degrees(-60)))
                .blendMode(.screen)
                // Oscurecido suave hacia el borde para dar volumen.
                Circle().fill(RadialGradient(colors: [.clear, .black.opacity(0.28)], center: .center, startRadius: size * 0.36, endRadius: size * 0.5))
                // Aro exterior.
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.12), .white.opacity(0.35)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: max(1.5, size * 0.012))
                // Eje: zona translúcida, anillo y agujero.
                Circle().fill(.black.opacity(0.28)).frame(width: size * 0.30, height: size * 0.30)
                Circle().strokeBorder(.white.opacity(0.38), lineWidth: 1.2).frame(width: size * 0.30, height: size * 0.30)
                Circle().fill(LinearGradient(colors: [Color(white: 0.92), Color(white: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: size * 0.15, height: size * 0.15)
                Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1).frame(width: size * 0.15, height: size * 0.15)
                Circle().fill(Color(white: 0.05)).frame(width: size * 0.075, height: size * 0.075)
                Circle().strokeBorder(.white.opacity(0.30), lineWidth: 1).frame(width: size * 0.075, height: size * 0.075)
                DiscGlint(size: size, active: spinning)
            }
            .frame(width: size, height: size)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .allowsHitTesting(false)
    }
}

/// Imagen de la parte que gira: la portada (o un vinilo del color del deck si no hay portada).
private struct DiscArt: View {
    static let side: CGFloat = 220

    let cover: NSImage?
    let zoom: Double
    let color: Color

    var body: some View {
        let size = Self.side
        ZStack {
            if let cover {
                Image(nsImage: cover).resizable().scaledToFill()
                    .scaleEffect(1 + zoom * 0.05)
                    .frame(width: size, height: size)
            } else {
                Circle().fill(RadialGradient(colors: [color.opacity(0.95), color.opacity(0.55), Color(white: 0.06)],
                                             center: .center, startRadius: size * 0.10, endRadius: size * 0.5))
                // Surcos.
                Canvas { context, canvas in
                    let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
                    var radius = canvas.width * 0.20
                    var index = 0
                    while radius < canvas.width * 0.49 {
                        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                        context.stroke(Path(ellipseIn: rect), with: .color(.black.opacity(index % 3 == 0 ? 0.22 : 0.10)), lineWidth: 1)
                        radius += 4
                        index += 1
                    }
                }
            }
            // Una marca fina que deja ver el giro incluso con portadas muy uniformes.
            Capsule().fill(.white.opacity(0.22)).frame(width: 2, height: size * 0.07).offset(y: -size * 0.455)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    @MainActor static func render(cover: NSImage?, zoom: Double, color: Color) -> CGImage? {
        let renderer = ImageRenderer(content: DiscArt(cover: cover, zoom: zoom, color: color))
        renderer.scale = 2
        return renderer.cgImage
    }
}

/// Capa que gira en sentido antihorario (8 s por vuelta). Se pausa y reanuda sin perder el ángulo.
private struct SpinningDisc: NSViewRepresentable {
    let image: CGImage?
    let spinning: Bool

    func makeNSView(context: Context) -> SpinView { SpinView() }

    func updateNSView(_ view: SpinView, context: Context) {
        view.setImage(image)
        view.setSpinning(spinning)
    }

    final class SpinView: NSView {
        private let disc = CALayer()
        private var spinning = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(disc)
            disc.contentsGravity = .resizeAspect
            disc.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let side = min(bounds.width, bounds.height)
            disc.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            disc.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Las animaciones se pierden al salir de la ventana: se vuelve a crear al entrar.
            if window != nil { ensureAnimation() }
        }

        func setImage(_ image: CGImage?) {
            guard disc.contents as AnyObject? !== image else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            disc.contents = image
            CATransaction.commit()
        }

        private func ensureAnimation() {
            guard disc.animation(forKey: "spin") == nil else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.byValue = Double.pi * 2
            spin.duration = 8
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            disc.add(spin, forKey: "spin")
            if !spinning { freeze() }
        }

        private func freeze() {
            let now = disc.convertTime(CACurrentMediaTime(), from: nil)
            disc.speed = 0
            disc.timeOffset = now
        }

        func setSpinning(_ value: Bool) {
            ensureAnimation()
            guard value != spinning else { return }
            spinning = value
            if value {
                let paused = disc.timeOffset
                disc.speed = 1
                disc.timeOffset = 0
                disc.beginTime = 0
                disc.beginTime = disc.convertTime(CACurrentMediaTime(), from: nil) - paused
            } else {
                freeze()
            }
        }
    }
}

/// Destello breve que aparece de vez en cuando sobre el disco mientras gira, como un reflejo de luz.
private struct DiscGlint: View {
    let size: CGFloat
    let active: Bool
    @State private var offset = CGSize.zero
    @State private var visible = false
    @State private var scale = 0.9

    var body: some View {
        ZStack {
            // Halo suave y dos rayos cruzados.
            Circle().fill(RadialGradient(colors: [.white.opacity(0.9), .white.opacity(0)], center: .center, startRadius: 0, endRadius: size * 0.055))
                .frame(width: size * 0.11, height: size * 0.11)
            Capsule().fill(LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing))
                .frame(width: size * 0.20, height: 1.6)
            Capsule().fill(LinearGradient(colors: [.clear, .white, .clear], startPoint: .top, endPoint: .bottom))
                .frame(width: 1.6, height: size * 0.20)
        }
        .rotationEffect(.degrees(18))
        .scaleEffect(visible ? scale : 0.2)
        .opacity(visible ? 1 : 0)
        .blendMode(.screen)
        .offset(offset)
        .task(id: active) {
            guard active else {
                visible = false
                return
            }
            while !Task.isCancelled {
                // -testGlint YES acorta la espera para poder verlo en pruebas.
                let wait = UserDefaults.standard.bool(forKey: "testGlint") ? 0.5 : Double.random(in: 5...12)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if Task.isCancelled { break }
                // Aparece sobre la franja de brillo fija (arriba a la derecha) o en la opuesta.
                let base = Bool.random() ? -35.0 : 145.0
                let angle = (base + Double.random(in: -14...14)) * .pi / 180
                let radius = size * CGFloat.random(in: 0.26...0.45)
                offset = CGSize(width: cos(angle) * radius, height: sin(angle) * radius)
                scale = Double.random(in: 0.8...1.25)
                withAnimation(.easeOut(duration: 0.28)) { visible = true }
                try? await Task.sleep(nanoseconds: 420_000_000)
                withAnimation(.easeIn(duration: 0.55)) { visible = false }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Barras de la onda. Solo se redibujan si cambian los picos, el color o el tamaño.
private struct WaveBars: View, Equatable {
    let peaks: [Float]
    let color: Color

    static func == (a: WaveBars, b: WaveBars) -> Bool {
        a.color == b.color && a.peaks.count == b.peaks.count
            && a.peaks.withUnsafeBufferPointer { $0.baseAddress } == b.peaks.withUnsafeBufferPointer { $0.baseAddress }
    }

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty else { return }
            let barWidth: CGFloat = 2
            let gap: CGFloat = 1
            let count = max(1, Int(size.width / (barWidth + gap)))
            let mid = size.height / 2
            var path = Path()
            for i in 0..<count {
                let lo = i * peaks.count / count
                let hi = max(lo + 1, min(peaks.count, (i + 1) * peaks.count / count))
                var peak: Float = 0
                for j in lo..<hi where peaks[j] > peak { peak = peaks[j] }
                let h = max(1, CGFloat(peak) * (size.height - 4))
                path.addRect(CGRect(x: CGFloat(i) * (barWidth + gap), y: mid - h / 2, width: barWidth, height: h))
            }
            context.fill(path, with: .color(color))
        }
    }
}

/// Onda de la canción con progreso, cursor y zonas recortadas por las marcas.
struct WaveformView: View {
    let peaks: [Float]
    let duration: Double
    let position: Double
    let start: Double
    let end: Double
    let color: Color
    var cursor: Color = .white
    /// Color del velo sobre las zonas recortadas por las marcas.
    var shade: Color = .white
    var onSeek: ((Double) -> Void)?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let ready = duration > 0 && !peaks.isEmpty
            let playedX = ready ? CGFloat(min(max(0, position / duration), 1)) * width : 0
            ZStack(alignment: .topLeading) {
                // Lo ya reproducido se ve atenuado; lo pendiente, a color completo.
                EquatableView(content: WaveBars(peaks: peaks, color: color)).opacity(0.45)
                EquatableView(content: WaveBars(peaks: peaks, color: color))
                    .mask(alignment: .leading) { Rectangle().padding(.leading, playedX) }
                if ready {
                    // Zonas fuera de las marcas de inicio y fin.
                    if start > 0 {
                        Rectangle().fill(shade.opacity(0.28)).frame(width: CGFloat(start / duration) * width, height: height)
                    }
                    if end < duration - 0.01 {
                        let x = CGFloat(end / duration) * width
                        Rectangle().fill(shade.opacity(0.28)).frame(width: max(0, width - x), height: height).offset(x: x)
                    }
                    Rectangle().fill(cursor).frame(width: 2, height: height).offset(x: playedX - 1)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let onSeek, duration > 0 else { return }
                let seconds = Double(location.x / width) * duration
                // Un clic sobre una zona recortada no mueve la reproducción.
                guard seconds >= start, seconds <= end else { return }
                onSeek(seconds)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Onda de la canción")
            .accessibilityValue("\(Song.format(seconds: position)) de \(Song.format(seconds: duration))")
        }
    }
}
