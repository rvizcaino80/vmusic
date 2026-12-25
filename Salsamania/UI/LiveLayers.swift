import SwiftUI

// Piezas que se mueven con la reproducción sin pasar por SwiftUI. El deck avanza 30 veces por segundo: hacerlo
// con el estado de una vista recalcula la disposición de toda la ventana en cada avance. Aquí el contenido se
// dibuja una vez y lo único que cambia es el recuadro de una capa.

/// Capa que sigue la posición de un deck. `x` convierte la posición en puntos desde el borde izquierdo.
class DeckLayerView: NSView, DeckFollower {
    private weak var deck: Deck?
    private var x: (Double) -> CGFloat = { _ in 0 }
    private var placed: (x: CGFloat, size: CGSize)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    /// Los clics son de la vista de SwiftUI que hay detrás.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func follow(_ deck: Deck, x: @escaping (Double) -> CGFloat) {
        if self.deck !== deck {
            self.deck?.removeFollower(self)
            deck.addFollower(self)
            self.deck = deck
        }
        self.x = x
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    func deckMoved(to position: Double) {
        // Se redondea al píxel: si no se ha movido uno entero, no hay nada que repintar.
        let scale = window?.backingScaleFactor ?? 2
        let value = (x(position) * scale).rounded() / scale
        guard placed?.x != value || placed?.size != bounds.size else { return }
        placed = (value, bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(x: value)
        CATransaction.commit()
    }

    func refresh() {
        guard let deck else { return }
        deckMoved(to: deck.position)
    }

    /// Coloca la capa que se mueve.
    func place(x: CGFloat) {}
}

/// Contenido fijo del que solo se ve la parte ya reproducida o la pendiente.
struct LiveReveal<Content: View & Equatable>: NSViewRepresentable {
    enum Part { case played, pending }

    let deck: Deck
    let shows: Part
    let content: Content
    let x: (Double) -> CGFloat

    func makeNSView(context: Context) -> RevealView { RevealView(content: content, shows: shows) }

    func updateNSView(_ view: RevealView, context: Context) {
        view.show(content)
        view.follow(deck, x: x)
    }

    final class RevealView: DeckLayerView {
        private let host: NSHostingView<Framed>
        private let reveal = CALayer()
        private let shows: Part

        struct Framed: View {
            let content: Content
            var body: some View { content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading) }
        }

        init(content: Content, shows: Part) {
            host = NSHostingView(rootView: Framed(content: content))
            self.shows = shows
            super.init(frame: .zero)
            // El tamaño lo decide la vista de SwiftUI que la contiene.
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            host.setAccessibilityHidden(true)
            addSubview(host)
            reveal.backgroundColor = .black
            layer?.mask = reveal
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

        func show(_ content: Content) {
            if content != host.rootView.content { host.rootView = Framed(content: content) }
        }

        override func place(x: CGFloat) {
            let x = min(max(0, x), bounds.width)
            reveal.frame = shows == .played ? CGRect(x: 0, y: 0, width: x, height: bounds.height)
                : CGRect(x: x, y: 0, width: bounds.width - x, height: bounds.height)
        }
    }
}

/// Línea vertical que marca la posición del deck.
struct LiveCursor: NSViewRepresentable {
    let deck: Deck
    let color: Color
    let x: (Double) -> CGFloat

    func makeNSView(context: Context) -> CursorView { CursorView(frame: .zero) }

    func updateNSView(_ view: CursorView, context: Context) {
        view.line.backgroundColor = NSColor(color).cgColor
        view.follow(deck, x: x)
    }

    final class CursorView: DeckLayerView {
        let line = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            layer?.addSublayer(line)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

        override func place(x: CGFloat) { line.frame = CGRect(x: x - 1, y: 0, width: 2, height: bounds.height) }
    }
}
