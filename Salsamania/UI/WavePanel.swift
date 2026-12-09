import SwiftUI

/// Editor de marcas de inicio y fin sobre la onda de la canción.
/// Arriba, la canción entera; debajo, el tramo ampliado donde se colocan las marcas.
struct WavePanel: View {
    let songID: Int64
    @Environment(AppModel.self) private var model
    @State private var editor = WaveEditor()

    private var song: Song? { model.library.song(songID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: song.map { "Marcas: \($0.name)" } ?? "Marcas")
            if let song {
                Text(song.artistsJoined).foregroundStyle(.secondary)
                WaveEditorView(editor: editor, color: model.theme.waveA, onCancel: { model.closeDetail() }, onSave: save)
            } else {
                Text("La canción ya no existe.").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .onAppear {
            if let song { editor.open(source: .song(song), preview: model.audio.preview, settings: model.settings) }
        }
        .onDisappear { editor.close() }
        .unsavedChanges(editor.canUndo, "Las marcas que has movido no se han guardado.")
    }

    private func save() {
        editor.pause()
        let marks = editor.marks
        model.saveMarkers(songID: songID, start: marks.start > 0.01 ? marks.start : nil, end: editor.hasEnd ? marks.end : nil)
    }
}

/// Editor de onda: vista general, tramo ampliado con las marcas y controles de escucha y zoom.
/// Lo usan el panel de marcas de una canción y el recorte de un efecto.
struct WaveEditorView: View {
    @Bindable var editor: WaveEditor
    let color: Color
    /// Texto extra al final de la ayuda.
    var note = ""
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            overview.frame(height: 44)
            waveArea.frame(maxHeight: .infinity)
            transportRow
            testRow
            Text("Arrastra los recuadros rojos para mover el inicio y el fin; haz clic o arrastra sobre la onda para mover el cursor de escucha. Zoom: pellizco o ⌘ + rueda. Teclas: espacio reproduce, I y O ponen el inicio y el fin en el cursor, ← → mueven la marca resaltada 10 ms (con ⇧, 100 ms) y ⌘Z deshace. Suena por la salida secundaria.\(note.isEmpty ? "" : " " + note)")
                .font(.gl(.caption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: editor.position) { old, new in editor.playbackMoved(from: old, to: new) }
    }

    static func precise(_ seconds: Double) -> String {
        String(format: "%d:%05.2f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }

    // MARK: - Vista general

    /// La canción entera, con un recuadro sobre el tramo que se ve abajo. Clic o arrastre: mover ese tramo.
    private var overview: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let duration = editor.duration
            ZStack(alignment: .topLeading) {
                WaveformView(peaks: editor.peaks, duration: duration, position: 0, start: editor.marks.start, end: editor.marks.end,
                             color: color, onSeek: nil, showsCursor: false)
                    .allowsHitTesting(false)
                if duration > 0, width > 0 {
                    let viewport = editor.viewport
                    let boxWidth = min(width, max(4, CGFloat(viewport.visible / duration) * width))
                    let boxX = min(width - boxWidth, max(0, CGFloat(viewport.offset / duration) * width))
                    RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.14))
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.9), lineWidth: 1) }
                        .frame(width: boxWidth, height: height)
                        .offset(x: boxX)
                    Rectangle().fill(Color.white).frame(width: 1, height: height)
                        .offset(x: CGFloat(editor.position / duration) * width)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { editor.overviewDrag(x: $0.location.x, width: width) })
        }
        .background(Color.black.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Vista general de la canción")
    }

    // MARK: - Onda ampliada

    private var waveArea: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let viewport = editor.viewport
            let top = WaveMetrics.ruler
            ZStack(alignment: .topLeading) {
                // La onda solo se redibuja al cambiar el zoom, el desplazamiento o los datos; no con el cursor ni las marcas.
                EquatableView(content: WaveCanvas(detail: editor.detail, version: editor.detailVersion, viewport: viewport, color: color))
                // Zonas que quedan fuera de las marcas.
                let startX = min(width, max(0, CGFloat(viewport.x(editor.marks.start))))
                if startX > 0 {
                    Rectangle().fill(Color.white.opacity(0.22)).frame(width: startX, height: max(0, height - top)).offset(y: top)
                }
                let endX = min(width, max(0, CGFloat(viewport.x(editor.marks.end))))
                if editor.marks.end < editor.duration - 0.01, endX < width {
                    Rectangle().fill(Color.white.opacity(0.22)).frame(width: width - endX, height: max(0, height - top)).offset(x: endX, y: top)
                }
                marker(.start, viewport: viewport, height: height)
                marker(.end, viewport: viewport, height: height)
                let cursorX = CGFloat(viewport.x(editor.position))
                if cursorX >= -2, cursorX <= width + 2 {
                    Rectangle().fill(Color.white).frame(width: 2, height: height).offset(x: cursorX - 1)
                        .accessibilityLabel("Cursor de escucha")
                        .accessibilityValue(WaveEditorView.precise(editor.position))
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { editor.drag(at: $0.location, from: $0.startLocation) }
                .onEnded { _ in editor.dragEnded() })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): editor.hover(at: point)
                case .ended: editor.hover(at: nil)
                }
            }
            .onAppear { editor.viewport.resize(width: Double(width)) }
            .onChange(of: width) { _, new in editor.viewport.resize(width: Double(new)) }
        }
        .background(Color.black.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Marca de inicio o de fin: línea roja y recuadro con su nombre, que es de donde se arrastra.
    /// El recuadro del inicio cae a la derecha de su línea y el del fin a la izquierda, para que nunca queden cortados.
    @ViewBuilder
    private func marker(_ mark: WaveEditor.Mark, viewport: WaveViewport, height: CGFloat) -> some View {
        let x = CGFloat(viewport.x(editor.time(of: mark)))
        if x > -80, x < CGFloat(viewport.width) + 80 {
            let isStart = mark == .start
            let flagWidth = isStart ? WaveMetrics.startFlagWidth : WaveMetrics.endFlagWidth
            let selected = editor.selected == mark
            Rectangle().fill(Color.red.opacity(0.9))
                .frame(width: 2, height: max(0, height - WaveMetrics.ruler))
                .offset(x: x - 1, y: WaveMetrics.ruler)
            Text(isStart ? "Inicio" : "Fin").font(.gl(.caption2).weight(.bold)).foregroundStyle(.white)
                .frame(width: flagWidth, height: WaveMetrics.flagHeight)
                .background(Color.red.opacity(selected ? 1 : 0.7), in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white, lineWidth: 1.5) }
                }
                .offset(x: isStart ? x : x - flagWidth, y: WaveMetrics.ruler)
                .accessibilityLabel("Marca de \(isStart ? "inicio" : "fin")")
                .accessibilityValue(WaveEditorView.precise(editor.time(of: mark)))
        }
    }

    // MARK: - Controles

    private var transportRow: some View {
        HStack(spacing: 12) {
            Button {
                editor.togglePlay()
            } label: {
                Label(editor.isPlaying ? "Pausar" : "Reproducir", systemImage: editor.isPlaying ? "pause.fill" : "play.fill")
            }
            Text("\(WaveEditorView.precise(editor.position)) / \(WaveEditorView.precise(editor.duration))").monospacedDigit()
            Divider().frame(height: 18)
            Text("Inicio \(WaveEditorView.precise(editor.marks.start))").monospacedDigit()
            Button("Aquí") { editor.setHere(.start) }.tip("Poner el inicio en la posición del cursor (tecla I)")
            Text("Fin \(WaveEditorView.precise(editor.marks.end))").monospacedDigit()
            Button("Aquí") { editor.setHere(.end) }.tip("Poner el fin en la posición del cursor (tecla O)")
            Button("Quitar marcas") { editor.clearMarks() }
            Button {
                editor.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!editor.canUndo).tip("Deshacer el último cambio de marcas (⌘Z)").accessibilityLabel("Deshacer")
            Button {
                editor.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!editor.canRedo).tip("Rehacer (⇧⌘Z)").accessibilityLabel("Rehacer")
            Spacer()
            Button("Cancelar", action: onCancel)
            Button("Guardar", action: onSave).keyboardShortcut(.defaultAction).buttonStyle(PanelButtonStyle(primary: true))
        }
    }

    private var testRow: some View {
        HStack(spacing: 12) {
            Button {
                editor.toggleTest(.start)
            } label: {
                Label("Probar inicio", systemImage: editor.testing == .start ? "stop.fill" : "play.circle")
            }
            .tip("Escuchar los primeros 5 segundos desde la marca de inicio")
            Button {
                editor.toggleTest(.end)
            } label: {
                Label("Probar final", systemImage: editor.testing == .end ? "stop.fill" : "play.circle")
            }
            .tip("Escuchar los últimos segundos antes de la marca de fin, apagándose como lo hará el deck")
            Toggle("Repetir", isOn: $editor.loop).toggleStyle(.checkbox)
                .tip("Repetir la prueba en bucle. Cada vuelta usa las marcas como estén en ese momento.")
            if editor.source?.isSong == true {
                Text(editor.crossfade > 0 ? "El final se apaga en \(Int(editor.crossfade.rounded())) s, como al mezclar." : "El final termina de golpe, sin crossfade.")
                    .font(.gl(.caption)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Ver todo") { editor.viewport.fit() }.disabled(editor.viewport.fitted)
            Button {
                editor.zoomStep(0.5)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .tip("Alejar").accessibilityLabel("Alejar")
            Slider(value: $editor.zoomLevel, in: 0...1).frame(width: 160).accessibilityLabel("Zoom")
            Button {
                editor.zoomStep(2)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .tip("Acercar").accessibilityLabel("Acercar")
        }
    }

}

/// Onda del tramo visible, con la regla de tiempo arriba. Dibuja una columna por píxel a partir del
/// mínimo y el máximo de la señal, así que cuesta lo mismo con cualquier zoom.
private struct WaveCanvas: View, Equatable {
    let detail: WaveDetail
    let version: Int
    let viewport: WaveViewport
    let color: Color

    static func == (a: WaveCanvas, b: WaveCanvas) -> Bool {
        a.version == b.version && a.viewport == b.viewport && a.color == b.color
    }

    var body: some View {
        Canvas { context, size in
            let top = WaveMetrics.ruler
            guard viewport.scale > 0, size.height > top + 8 else { return }
            drawRuler(&context, size: size)
            guard !detail.isEmpty else { return }
            let mid = top + (size.height - top) / 2
            let amplitude = (size.height - top) / 2 - 4
            let columns = Int(size.width.rounded(.up))
            let length = detail.duration
            var path = Path()
            for column in 0..<max(0, columns) {
                let t0 = viewport.seconds(x: Double(column))
                let t1 = viewport.seconds(x: Double(column + 1))
                guard t1 > 0, t0 < length else { continue }
                let range = detail.range(from: t0, to: t1)
                let y0 = mid - CGFloat(range.max) * amplitude
                let y1 = mid - CGFloat(range.min) * amplitude
                path.addRect(CGRect(x: CGFloat(column), y: y0, width: 1, height: max(1, y1 - y0)))
            }
            context.fill(path, with: .color(color))
        }
    }

    private func drawRuler(_ context: inout GraphicsContext, size: CGSize) {
        let top = WaveMetrics.ruler
        let step = WaveViewport.tickStep(scale: viewport.scale)
        let first = Int((viewport.offset / step).rounded(.down))
        let last = Int(((viewport.offset + viewport.visible) / step).rounded(.up))
        guard last >= first, last - first < 400 else { return }
        var ticks = Path()
        for index in first...last {
            let seconds = Double(index) * step
            let x = CGFloat(viewport.x(seconds))
            ticks.addRect(CGRect(x: x, y: top - 7, width: 1, height: 7))
            context.draw(Text(WaveViewport.tickLabel(seconds, step: step)).font(.gl(size: 10)).foregroundColor(.white.opacity(0.6)),
                         at: CGPoint(x: x + 4, y: top / 2), anchor: .leading)
        }
        context.fill(ticks, with: .color(.white.opacity(0.4)))
        context.fill(Path(CGRect(x: 0, y: top - 1, width: size.width, height: 1)), with: .color(.white.opacity(0.15)))
    }
}
