import AppKit
import SwiftUI

// Mini reproductor en el notch de la pantalla del MacBook: al pasar el ratón por el notch, este crece
// hacia los lados y hacia abajo y muestra portada, título, artista, la siguiente canción y los botones
// de pausa / reproducir, «Mezclar ahora» y abrir la app. Plegado no se ve nada: es el propio notch.
//
// Solo está activo en pantallas con notch, mientras hay una canción sonando o en pausa y cuando
// Salsamanía no está en primer plano.

/// Estado compartido entre la ventana y la vista: si está desplegado.
@Observable
final class NotchHUDState {
    var expanded = false
}

@MainActor
final class NotchHUDController {
    private let model: AppModel
    private let state = NotchHUDState()
    private var panel: NotchPanel?
    private var timer: Timer?
    private var mouseTimer: Timer?
    private var collapseWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?
    private var activeObservers: [NSObjectProtocol] = []

    /// Tamaño del desplegado.
    static let expandedExtra: CGFloat = 94
    static let expandedMinWidth: CGFloat = 460

    init(model: AppModel) {
        self.model = model
        // Comprueba cada medio segundo si tiene que estar a la vista (y en qué pantalla).
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Posición del ratón: si está sobre el notch (o sobre el recuadro desplegado).
        let mouseTimer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }
        RunLoop.main.add(mouseTimer, forMode: .common)
        self.mouseTimer = mouseTimer
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        // Al pasar a primer plano o dejarlo, se aplica al momento.
        activeObservers = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    /// Pantalla con notch: la que tiene zona segura arriba.
    private var notchScreen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } }

    private var shouldShow: Bool {
        // Con Salsamanía en primer plano no hace falta: todo está en su ventana.
        guard model.settings.showNotch, notchScreen != nil, !NSApp.isActive else { return false }
        return model.audio.decks.contains { [.playing, .fading, .paused].contains($0.status) }
    }

    private func refresh() {
        if shouldShow {
            if panel == nil { makePanel() }
            layout()
            panel?.orderFrontRegardless()
        } else if let panel {
            panel.orderOut(nil)
            collapseWork?.cancel()
            setExpanded(false)
        }
    }

    private func makePanel() {
        let panel = NotchPanel()
        let host = NotchHostingView(rootView: NotchHUDView(model: model, state: state, geometry: { [weak self] in self?.geometry ?? .zero }))
        // El tamaño de la ventana lo decide el controlador, no el contenido.
        host.sizingOptions = []
        panel.contentView = host
        // Plegada no capta clics: lo que hay debajo (la barra de menús) sigue funcionando.
        panel.ignoresMouseEvents = true
        self.panel = panel
    }

    /// Medidas del notch en la pantalla actual.
    var geometry: NotchGeometry {
        guard let screen = notchScreen else { return .zero }
        let left = screen.auxiliaryTopLeftArea?.width ?? (screen.frame.width / 2 - 100)
        let right = screen.auxiliaryTopRightArea?.width ?? (screen.frame.width / 2 - 100)
        return NotchGeometry(width: max(0, screen.frame.width - left - right), height: screen.safeAreaInsets.top)
    }

    /// La ventana tiene siempre el tamaño del desplegado y no cambia nunca durante la animación:
    /// así el recuadro crece desde el notch sin moverse. Plegada es transparente y deja pasar los clics.
    private func layout() {
        guard let panel, let screen = notchScreen else { return }
        let g = geometry
        let width = max(g.width, Self.expandedMinWidth)
        let height = g.height + Self.expandedExtra
        let frame = NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// Zona que despliega (el notch) o que mantiene desplegado (el recuadro entero), en coordenadas de pantalla.
    private var hotRect: NSRect? {
        guard let screen = notchScreen else { return nil }
        let g = geometry
        let width = state.expanded ? max(g.width, Self.expandedMinWidth) : g.width
        let height = state.expanded ? g.height + Self.expandedExtra : g.height
        return NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height + 1)
    }

    private func trackMouse() {
        guard let panel, panel.isVisible, let hot = hotRect else { return }
        hover(hot.contains(NSEvent.mouseLocation))
    }

    private func setExpanded(_ expanded: Bool) {
        guard state.expanded != expanded else { return }
        state.expanded = expanded
        panel?.ignoresMouseEvents = !expanded
    }

    private func hover(_ inside: Bool) {
        if inside {
            collapseWork?.cancel()
            collapseWork = nil
            setExpanded(true)
        } else if state.expanded, collapseWork == nil {
            // Un respiro antes de plegar: salir un instante por el borde no lo cierra.
            let work = DispatchWorkItem { [weak self] in
                self?.collapseWork = nil
                self?.setExpanded(false)
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }
}

struct NotchGeometry {
    var width: CGFloat
    var height: CGFloat
    static let zero = NotchGeometry(width: 0, height: 0)
}

/// Ventana sin bordes por encima de la barra de menús, en todos los escritorios y sin robar el foco.
private final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// macOS baja las ventanas para que no tapen la barra de menús; esta tiene que quedar pegada arriba, sobre el notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Los botones responden al primer clic aunque la app no esté activa.
private final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Vista

private struct NotchHUDView: View {
    let model: AppModel
    let state: NotchHUDState
    let geometry: () -> NotchGeometry

    private var decks: [Deck] { [model.audio.deckA, model.audio.deckB] }

    /// El deck principal: el que suena sin estar saliendo; si no, el que sale; si no, el que está en pausa.
    private var current: Deck? {
        decks.first { $0.status == .playing } ?? decks.first { $0.status == .fading } ?? decks.first { $0.status == .paused }
    }

    private func color(_ deck: Deck) -> Color { deck === model.audio.deckA ? model.theme.waveA : model.theme.waveB }

    var body: some View {
        let g = geometry()
        let expanded = state.expanded
        let cardWidth = max(g.width, NotchHUDController.expandedMinWidth)
        let cardHeight = g.height + NotchHUDController.expandedExtra
        // Nace del propio notch (su ancho y su alto) y crece hacia los lados y hacia abajo.
        NotchShape(radius: expanded ? 24 : 10).fill(Color.black)
            .frame(width: expanded ? cardWidth : g.width, height: expanded ? cardHeight : g.height)
            .overlay(alignment: .top) {
                if expanded {
                    expandedContent
                        .padding(.horizontal, 22)
                        .padding(.top, g.height + 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.7, anchor: .top)))
                }
            }
            .clipShape(NotchShape(radius: expanded ? 24 : 10))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.spring(response: 0.38, dampingFraction: 0.8), value: expanded)
            .environment(\.colorScheme, .dark)
            .font(.gl(.callout))
    }

    // MARK: Desplegado

    private var nextSong: Song? {
        if let deck = current, let other = decks.first(where: { $0 !== deck }), other.status.isLoadedIdle, let song = other.song { return song }
        return model.mixer.queue.first?.song
    }

    @ViewBuilder private var expandedContent: some View {
        if let deck = current, let song = deck.song {
            HStack(alignment: .center, spacing: 14) {
                Group {
                    if let cover = deck.cover {
                        Image(nsImage: cover).resizable().scaledToFill()
                    } else {
                        color(deck).opacity(0.35).overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.7)))
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    // Título y artista con los botones arriba, a su altura.
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.name).font(.gl(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text(song.artistsJoined).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        buttons
                    }
                    // La siguiente ocupa toda la línea de abajo.
                    HStack(spacing: 5) {
                        Text("Sig:").foregroundStyle(.white.opacity(0.45))
                        if let next = nextSong {
                            (Text(next.name).foregroundStyle(.white.opacity(0.85))
                             + Text(next.artistsJoined.isEmpty ? "" : " · \(next.artistsJoined)").foregroundStyle(.white.opacity(0.5)))
                                .lineLimit(1)
                        } else {
                            Text("cola vacía").foregroundStyle(Color(hex: 0xf87171))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            let mixer = model.mixer
            NotchButton(systemImage: mixer.isAnySounding ? "pause.fill" : "play.fill", help: mixer.isAnySounding ? "Pausar" : "Reproducir",
                        enabled: mixer.isAnySounding ? mixer.canPause : mixer.canPlay) { mixer.togglePlayPause() }
            NotchButton(systemImage: "arrow.left.arrow.right", help: "Mezclar ahora", enabled: mixer.canNext) { mixer.mixNow() }
            NotchButton(systemImage: "macwindow", help: "Abrir Salsamanía", enabled: true) {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
            }
        }
    }
}

private struct NotchButton: View {
    let systemImage: String
    let help: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Forma pegada al borde superior: esquinas de arriba rectas y de abajo redondeadas, como el notch.
private struct NotchShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
