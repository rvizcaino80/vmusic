import SwiftUI

/// Editor de marcas de inicio y fin sobre la onda de la canción.
struct WavePanel: View {
    let songID: Int64
    @Environment(AppModel.self) private var model
    @State private var peaks: [Float] = []
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var playhead = 0.0
    @State private var zoom = 0.0
    /// Se está arrastrando el cursor de reproducción.
    @State private var scrubbing = false
    /// Al soltar el cursor hay que seguir reproduciendo desde ahí.
    @State private var resumeAfterScrub = false

    private var song: Song? { model.library.song(songID) }
    private var preview: PreviewPlayer { model.audio.preview }
    private var isPlaying: Bool { preview.source == "wave" && preview.isPlaying }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: song.map { "Marcas: \($0.name)" } ?? "Marcas")
            if let song {
                Text(song.artistsJoined).foregroundStyle(.secondary)
                GeometryReader { geo in
                    let width = max(geo.size.width - 72, duration * zoom)
                    ScrollView(.horizontal) {
                        editor(width: width, height: geo.size.height - 14).padding(.horizontal, 36)
                    }
                }
                .frame(maxHeight: .infinity)
                .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 14) {
                    Button {
                        isPlaying ? stop() : play(song)
                    } label: {
                        Label(isPlaying ? "Pausar" : "Reproducir", systemImage: isPlaying ? "pause.fill" : "play.fill")
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    Text("\(Song.format(seconds: isPlaying ? preview.position : playhead)) / \(Song.format(seconds: duration))").monospacedDigit()
                    Divider().frame(height: 18)
                    Text("Inicio \(Self.precise(start))").monospacedDigit()
                    Button("Aquí") { start = min(playheadNow, end - 0.01) }.tip("Poner el inicio en la posición actual")
                    Text("Fin \(Self.precise(end))").monospacedDigit()
                    Button("Aquí") { end = max(playheadNow, start + 0.01) }.tip("Poner el fin en la posición actual")
                    Button("Quitar marcas") {
                        start = 0
                        end = duration
                    }
                    
                    Spacer()
                    Image(systemName: "minus.magnifyingglass")
                    Slider(value: $zoom, in: 0...60).frame(width: 160)
                    Image(systemName: "plus.magnifyingglass")
                    Button("Cancelar") { model.closeDetail() }
                    Button("Guardar") { save() }.keyboardShortcut(.defaultAction).buttonStyle(PanelButtonStyle(primary: true))
                }
                Text("Arrastra los recuadros rojos de arriba para mover el inicio y el fin. Haz clic en la onda, o arrastra sobre ella, para mover el cursor de escucha. Suena por la salida secundaria.")
                    .font(.gl(.caption)).foregroundStyle(.secondary)
            } else {
                Text("La canción ya no existe.").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .onAppear(perform: load)
        .onDisappear { if preview.source == "wave" { preview.stop() } }
    }

    private var playheadNow: Double { isPlaying ? preview.position : playhead }

    static func precise(_ seconds: Double) -> String {
        String(format: "%d:%05.2f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }

    private func editor(width: CGFloat, height: CGFloat) -> some View {
        let scale = duration > 0 ? width / duration : 0
        return ZStack(alignment: .topLeading) {
            // La onda es solo dibujo: no cambia mientras se mueve el cursor (redibujarla entera en cada
            // movimiento era lo que hacía que el arrastre fuera a saltos) y no recibe clics.
            WaveformView(peaks: peaks, duration: duration, position: 0, start: start, end: end,
                         color: model.theme.waveA, onSeek: nil, showsCursor: false)
                .frame(width: width, height: height)
                .allowsHitTesting(false)
            // Clic en cualquier punto: el cursor salta ahí. Si se sigue arrastrando, el cursor acompaña al puntero.
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                .gesture(scrubGesture(scale: scale))
            playheadLine(scale: scale, height: height)
            marker("Inicio", at: start, scale: scale, height: height) { start = min(max(0, $0), end - 0.01) }
            marker("Fin", at: end, scale: scale, height: height) { end = max(min(duration, $0), start + 0.01) }
        }
        .frame(width: width, height: height)
        .coordinateSpace(name: "wave")
    }

    /// Arrastre del cursor de escucha, en coordenadas de la onda.
    private func scrubGesture(scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("wave")).onChanged { value in
            guard scale > 0 else { return }
            if !scrubbing {
                scrubbing = true
                // Mientras se arrastra, la escucha se detiene; al soltar sigue desde el punto nuevo.
                resumeAfterScrub = isPlaying
                if isPlaying { preview.stop() }
            }
            playhead = min(max(0, Double(value.location.x / scale)), duration)
        }.onEnded { _ in
            scrubbing = false
            if resumeAfterScrub, let song { play(song) }
            resumeAfterScrub = false
        }
    }

    /// Cursor de escucha: línea blanca que se puede agarrar y arrastrar. Sobre ella el puntero cambia
    /// al de mover a los lados, igual que en los recuadros de inicio y fin.
    private func playheadLine(scale: CGFloat, height: CGFloat) -> some View {
        Rectangle().fill(Color.white).frame(width: 2, height: height)
            .frame(width: 16, height: height)
            .contentShape(Rectangle())
            .offset(x: CGFloat(playheadNow) * scale - 8)
            .gesture(scrubGesture(scale: scale))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .accessibilityLabel("Cursor de escucha")
            .accessibilityValue(Song.format(seconds: playheadNow))
    }

    /// Marca de inicio o de fin. Solo se arrastra desde el recuadro de arriba; la línea no responde al
    /// puntero, así que un clic sobre ella mueve el cursor como en el resto de la onda.
    private func marker(_ label: String, at seconds: Double, scale: CGFloat, height: CGFloat, move: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.gl(.caption2).weight(.bold)).foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Color.red.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave")).onChanged { value in
                    guard scale > 0 else { return }
                    move(Double(value.location.x / scale))
                })
                .onHover { inside in
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .accessibilityLabel("Marca de \(label.lowercased())")
            Rectangle().fill(Color.red.opacity(0.85)).frame(width: 2).allowsHitTesting(false)
        }
        .frame(width: 64, height: height)
        .offset(x: CGFloat(seconds) * scale - 32)
    }

    private func load() {
        guard let song else { return }
        duration = Double(song.duration)
        start = song.start ?? 0
        end = song.end ?? duration
        playhead = start
        DispatchQueue.global(qos: .userInitiated).async {
            let result = AudioAnalysis.peaks(for: song)
            DispatchQueue.main.async {
                peaks = result
                // La duración exacta sale de la onda (50 picos por segundo).
                let exact = Double(result.count) / AudioAnalysis.peaksPerSecond
                if exact > 0 {
                    if song.end == nil || end > exact { end = exact }
                    duration = exact
                }
            }
        }
    }

    private func play(_ song: Song) {
        let from = playhead >= end - 0.05 ? start : playhead
        preview.start(song: song, source: "wave", from: from, stopAt: end)
    }

    private func stop() {
        playhead = preview.position
        preview.stop()
    }

    private func save() {
        if preview.source == "wave" { preview.stop() }
        let hasEnd = end < duration - 0.25
        model.saveMarkers(songID: songID, start: start > 0.01 ? start : nil, end: hasEnd ? end : nil)
    }
}
