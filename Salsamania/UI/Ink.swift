import SwiftUI

/// Colores comunes de la interfaz: superficies planas, con la ventana y los paneles en el mismo
/// esquema (oscuro o claro).
///
/// Lee los ajustes en uso, que son observables: las vistas que usan `Ink` se repintan al cambiar el esquema.
enum Ink {
    /// La ventana principal es oscura.
    static var windowDark: Bool { AppSettings.current?.modernIsDark ?? true }
    /// Los paneles y diálogos son oscuros: siempre igual que la ventana.
    static var panelDark: Bool { windowDark }

    // MARK: Ventana principal

    /// Color de texto e iconos sobre el fondo de la ventana principal.
    static var fg: Color { windowDark ? .white : Color(hex: 0x17171a) }
    static var windowBackground: Color { windowDark ? Color(hex: 0x0b0b0d) : Color(hex: 0xf3f3f1) }
    /// Tarjetas (decks, cola).
    static var card: Color { windowDark ? Color(hex: 0x151518) : .white }
    static var cardLine: Color { windowDark ? Color(hex: 0x2a2a31) : Color(hex: 0xe0e0dc) }

    /// Texto sobre el color de acento (botones principales, casillas marcadas).
    static var onAccent: Color { .white }
    /// Texto sobre el color de un deck.
    static var onDeck: Color { windowDark ? .black : .white }

    /// Color de un deck aclarado hacia el del texto, para letras que deben leerse bien sobre la tarjeta.
    static func vivid(_ color: Color, by amount: Double = 0.85) -> Color {
        guard let base = NSColor(color).usingColorSpace(.sRGB),
              let mixed = base.blended(withFraction: amount, of: NSColor(fg).usingColorSpace(.sRGB) ?? .white) else { return color }
        return Color(nsColor: mixed)
    }

    // MARK: Paneles

    /// Gris de los paneles, escrito como en el tema claro (0 = negro, 1 = blanco).
    /// En un panel oscuro se convierte en su equivalente: las superficies pasan a casi negro
    /// (las más claras siguen quedando por encima) y textos y bordes se invierten.
    static func gray(_ white: Double) -> Color {
        guard panelDark else { return Color(white: white) }
        if white >= 0.9 { return Color(white: 0.06 + (white - 0.9) * 0.7) }
        return Color(white: min(0.95, 1.03 - white))
    }

    static var panelBackground: Color { gray(0.955) }
    static var panelScheme: ColorScheme { panelDark ? .dark : .light }
    static var windowScheme: ColorScheme { windowDark ? .dark : .light }

    /// Avisos y confirmaciones dentro de los paneles.
    static var warning: Color { panelDark ? Color(hex: 0xfbbf24) : Color(hex: 0xb45309) }
    /// Lo que se va a quitar o borrar.
    static var danger: Color { panelDark ? Color(hex: 0xef4444) : Color(hex: 0xdc2626) }
    static var success: Color { panelDark ? Color(hex: 0x4ade80) : Color(hex: 0x15803d) }
}
