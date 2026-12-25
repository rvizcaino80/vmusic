import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Letra de la canción del deck activo, sincronizada con lo que suena.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.lyrics
        let song = store.displayedSong
        let state = song.flatMap { store.states[$0.id] }
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Letra") {
                if let song, state?.lyrics != nil {
                    OffsetControl(song: song, offset: state?.offset ?? 0)
                }
                if let song {
                    Menu {
                        Button("Reprocesar letra") { store.reprocess(song) }
                        Button("Importar un archivo .lrc…") { importLRC(for: song) }
                        Button("Exportar como .lrc…") { exportLRC(for: song) }.disabled(state?.lyrics == nil)
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 16))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Más opciones de la letra")
                }
            }
            if let song {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.name).font(.gl(.title3).weight(.semibold)).lineLimit(1)
                        if !song.artistsJoined.isEmpty { Text(song.artistsJoined).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    if let state { SourceBadge(state: state) }
                }
                if let status = state?.status {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(status).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                content(song: song, state: state)
            } else {
                placeholder("Sin canción", "Carga una canción en un deck para ver su letra.", "music.note")
            }
        }
        .padding(20)
        .onAppear { store.startTracking() }
        .onDisappear { store.stopTracking() }
        .onChange(of: song?.id) { store.updateActiveLine() }
    }

    @ViewBuilder
    private func content(song: Song, state: LyricsStore.State?) -> some View {
        if let lyrics = state?.lyrics, !lyrics.lines.isEmpty {
            LyricsList(song: song, lines: lyrics.lines, canSeek: model.mixer.deck(holding: song.id)?.canSeek == true).id(song.id)
        } else if state?.status != nil {
            Spacer()
        } else if !model.settings.lyricsEnabled {
            placeholder("Letras desactivadas", "Actívalas en Ajustes → Letras.", "text.badge.xmark")
        } else if state?.entry?.instrumental == true {
            placeholder("Instrumental", "Esta canción no tiene letra.", "pianokeys")
        } else if let error = state?.error {
            placeholder("No se pudo preparar la letra", error, "exclamationmark.triangle")
        } else if state?.entry != nil {
            placeholder("Sin letra", "No se encontró la letra de esta canción. Puedes importar un archivo .lrc desde el menú.", "text.magnifyingglass")
        } else {
            placeholder("Letra pendiente", "Se buscará en cuanto termine la canción que se está preparando.", "hourglass")
        }
    }

    private func placeholder(_ title: String, _ message: String, _ icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.tertiary)
            Text(title).font(.gl(.title3).weight(.semibold))
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 30)
    }

    private func importLRC(for song: Song) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Elige el archivo .lrc de «\(song.name)»"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.lyrics.importLRC(url, for: song)
    }

    private func exportLRC(for song: Song) {
        guard let text = model.lyrics.lrcText(for: song) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(song.artistNames.isEmpty ? "" : song.artistNames + " - ")\(song.name).lrc".replacingOccurrences(of: "/", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            model.report(error)
        }
    }
}

/// Origen y calidad de la letra: corregida, aproximada o transcrita.
private struct SourceBadge: View {
    let state: LyricsStore.State

    private var info: (text: String, color: Color, help: String)? {
        guard let lyrics = state.lyrics else { return nil }
        if state.entry == nil { return ("Sin corregir", Ink.gray(0.45), "Letra tal como viene de LRCLIB, mientras se ajustan sus tiempos") }
        switch lyrics.source {
        case .lrclibCorrected:
            let detail = lyrics.quality.map { String(format: "Error medio %.2f s en %d líneas de referencia", $0.meanError, $0.anchors) } ?? ""
            return ("Corregida", Ink.success, "Tiempos ajustados al audio de este archivo. \(detail)")
        case .forcedAlignment: return ("Alineada", Ink.success, "Tiempos sacados del audio de este archivo")
        case .whisperOnly: return ("Transcrita", Ink.warning, "No se encontró la letra: es una transcripción automática y puede tener errores")
        case .userImported: return ("Importada", Ink.gray(0.45), "Letra importada desde un archivo .lrc")
        case .lrclibRaw:
            return state.entry?.correctionAttempted == true
                ? ("Sincronización aproximada", Ink.warning, "No se pudieron ajustar los tiempos al audio: se muestran los de LRCLIB, que pueden ir desfasados. Usa los botones de ajuste")
                : ("Sin corregir", Ink.gray(0.45), "Tiempos de LRCLIB, sin ajustar al audio")
        }
    }

    var body: some View {
        if let info {
            Text(info.text)
                .font(.gl(.callout).weight(.medium)).foregroundStyle(info.color)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule().fill(info.color.opacity(0.12)))
                .tip(info.help)
        }
    }
}

/// Ajuste manual del desfase, en pasos de medio segundo. Se guarda por canción.
private struct OffsetControl: View {
    let song: Song
    let offset: Double
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Button("−0,5 s") { model.lyrics.nudge(song, by: -LyricsStore.offsetStep) }
                .tip("La letra aparece antes (⌘[)")
            Button { model.lyrics.resetOffset(song) } label: {
                Text(offset == 0 ? "0,0 s" : String(format: "%+.1f s", offset).replacingOccurrences(of: ".", with: ","))
                    .monospacedDigit().frame(minWidth: 52)
            }
            .disabled(offset == 0)
            .tip("Ajuste de esta canción. Clic para quitarlo")
            Button("+0,5 s") { model.lyrics.nudge(song, by: LyricsStore.offsetStep) }
                .tip("La letra aparece después (⌘])")
        }
    }
}

private struct LyricsList: View {
    let song: Song
    let lines: [LyricLine]
    let canSeek: Bool
    @Environment(AppModel.self) private var model
    /// Momento del último desplazamiento a mano: el seguimiento automático se pausa 3 s.
    @State private var lastManualScroll = Date.distantPast
    @State private var scrollMonitor: Any?
    @State private var hovering = false

    var body: some View {
        let active = model.lyrics.activeIndex
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(lines) { line in
                        LyricRow(line: line, isActive: line.id == active, isPast: active.map { line.id < $0 } ?? false, canSeek: canSeek) {
                            lastManualScroll = .distantPast
                            model.lyrics.seek(to: line, in: song)
                        }
                        .id(line.id)
                    }
                }
                .padding(.vertical, 120)
            }
            .onHover { hovering = $0 }
            .onChange(of: active, initial: true) { _, index in
                guard let index, Date().timeIntervalSince(lastManualScroll) > 3 else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(index, anchor: .center) }
            }
            .task(id: lastManualScroll) {
                // Tres segundos después del último desplazamiento a mano, la lista vuelve a la línea que suena.
                guard lastManualScroll != .distantPast else { return }
                try? await Task.sleep(nanoseconds: 3_050_000_000)
                guard !Task.isCancelled, let index = model.lyrics.activeIndex else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(index, anchor: .center) }
            }
        }
        .onAppear {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                if hovering, event.scrollingDeltaY != 0 { lastManualScroll = Date() }
                return event
            }
        }
        .onDisappear {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
        }
    }
}

private struct LyricRow: View {
    let line: LyricLine
    let isActive: Bool
    let isPast: Bool
    let canSeek: Bool
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            Text(line.text)
                .font(.gl(size: isActive ? 24 : 19, weight: isActive ? .bold : .medium))
                .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(isPast ? 0.6 : 0.3)))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering && canSeek ? Ink.gray(0.9) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSeek)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: isActive)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Línea de la letra que suena en un deck. Al cambiar de línea, la nueva entra desde abajo y la anterior
/// sale por arriba; mientras suena, se va coloreando de izquierda a derecha con el color del deck.
/// SwiftUI solo interviene al cambiar de línea: el coloreado lo mueve una capa que sigue al deck.
struct DeckLyricLine: View {
    let deck: Deck
    let color: Color
    @Environment(AppModel.self) private var model
    @State private var tracker = LineTracker()

    /// Tras este silencio después de una línea se muestra la pausa instrumental.
    static let gap = 4.0

    private struct Source: Equatable {
        var lines: [LyricLine]
        var offset: Double
    }

    var body: some View {
        let state = deck.song.flatMap { model.lyrics.states[$0.id] }
        let source = Source(lines: state?.lyrics?.lines ?? [], offset: state?.offset ?? 0)
        let lines = source.lines
        // Al cambiar de canción, el índice puede ser todavía el de la letra anterior.
        let shown = tracker.index.flatMap { lines.indices.contains($0) ? $0 : nil }
        ZStack(alignment: .leading) {
            if let shown {
                Sweep(deck: deck, text: lines[shown].text, color: color) { position in
                    Self.progress(lines, shown, position - source.offset + LyricsStore.lead)
                }
                .id(shown)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .move(edge: .top).combined(with: .opacity)))
            } else if !lines.isEmpty {
                Image(systemName: "music.note").font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.fg.opacity(0.3))
                    .transition(.opacity)
            } else if let status = state?.status {
                Text(status).font(.gl(.callout)).foregroundStyle(Ink.fg.opacity(0.4)).lineLimit(1).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
        .clipped()
        .animation(.spring(duration: 0.4, bounce: 0.15), value: shown)
        .onChange(of: source, initial: true) { tracker.follow(deck, lines: source.lines, offset: source.offset) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown.map { lines[$0].text } ?? "")
    }

    /// Fin de la línea y comienzo de la siguiente.
    private static func bounds(_ lines: [LyricLine], _ index: Int) -> (end: Double, next: Double) {
        let line = lines[index]
        let next = index + 1 < lines.count ? lines[index + 1].start : line.start + 6
        // Sin fin medido, la línea dura hasta la siguiente (como mucho 8 s).
        return (max(line.start + 0.8, min(line.end ?? next, next, line.start + 8)), next)
    }

    /// Línea a la vista en `time`; nil antes de la primera y en las pausas largas entre líneas.
    static func visibleLine(_ lines: [LyricLine], at time: Double) -> Int? {
        guard let index = LyricsStore.activeLine(in: lines, at: time) else { return nil }
        let (end, next) = bounds(lines, index)
        return time > end + gap && next - end > gap ? nil : index
    }

    /// Cuánto se ha cantado de la línea (0…1).
    static func progress(_ lines: [LyricLine], _ index: Int, _ time: Double) -> Double {
        let start = lines[index].start
        return min(1, max(0, (time - start) / (bounds(lines, index).end - start)))
    }

    /// Sigue al deck y publica la línea a la vista solo cuando cambia.
    @Observable
    final class LineTracker: DeckFollower {
        private(set) var index: Int?
        @ObservationIgnored private var lines: [LyricLine] = []
        @ObservationIgnored private var offset = 0.0

        func follow(_ deck: Deck, lines: [LyricLine], offset: Double) {
            self.lines = lines
            self.offset = offset
            deck.addFollower(self)
            deckMoved(to: deck.position)
        }

        func deckMoved(to position: Double) {
            let current = DeckLyricLine.visibleLine(lines, at: position - offset + LyricsStore.lead)
            if current != index { index = current }
        }
    }

    private struct Label: View, Equatable {
        let text: String
        let color: Color

        var body: some View {
            Text(text).font(.gl(size: 20, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(color)
        }
    }

    /// El mismo texto dos veces, con el mismo espacio disponible para que coincidan: apagado debajo y de color encima.
    private struct Sweep: View {
        let deck: Deck
        let text: String
        let color: Color
        let progress: (Double) -> Double
        @State private var textWidth: CGFloat = 0

        var body: some View {
            let width = textWidth
            Label(text: text, color: Ink.fg.opacity(0.5))
                .background { GeometryReader { geo in Color.clear.onChange(of: geo.size.width, initial: true) { textWidth = $1 } } }
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay {
                    LiveReveal(deck: deck, shows: .played, content: Label(text: text, color: Ink.vivid(color))) { progress($0) * width }
                }
        }
    }
}
