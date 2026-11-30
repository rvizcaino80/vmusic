import SwiftUI

/// Colores y formas comunes según el tema de la interfaz.
///
/// - Clásico: ventana principal oscura con el esquema de color elegido y paneles siempre claros.
/// - Moderno: superficies planas; ventana y paneles comparten esquema (oscuro o claro).
///
/// Lee los ajustes en uso, que son observables: las vistas que usan `Ink` se repintan al cambiar el tema.
enum Ink {
    static var modern: Bool { AppSettings.current?.isModern ?? false }
    /// La ventana principal es oscura (siempre en Clásico).
    static var windowDark: Bool { !modern || (AppSettings.current?.modernIsDark ?? true) }
    /// Los paneles y diálogos son oscuros (solo en Moderno oscuro).
    static var panelDark: Bool { modern && (AppSettings.current?.modernIsDark ?? true) }

    // MARK: Ventana principal

    /// Color de texto e iconos sobre el fondo de la ventana principal.
    static var fg: Color { windowDark ? .white : Color(hex: 0x17171a) }
    static var windowBackground: Color { windowDark ? Color(hex: 0x0b0b0d) : Color(hex: 0xf3f3f1) }
    /// Tarjetas del tema Moderno (decks, cola).
    static var card: Color { windowDark ? Color(hex: 0x151518) : .white }
    static var cardLine: Color { windowDark ? Color(hex: 0x2a2a31) : Color(hex: 0xe0e0dc) }

    /// Texto sobre el color de acento (botones principales, casillas marcadas).
    static var onAccent: Color { .white }
    /// Texto sobre el color de un deck.
    static var onDeck: Color { modern && !windowDark ? .white : .black }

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
    static var success: Color { panelDark ? Color(hex: 0x4ade80) : Color(hex: 0x15803d) }

    // MARK: Formas

    /// Radio de las esquinas: en Moderno los controles son más redondeados.
    static func radius(_ classic: CGFloat, modern value: CGFloat) -> CGFloat { modern ? value : classic }
    /// Las sombras de los controles solo existen en Clásico; Moderno es plano.
    static var controlShadow: Double { modern ? 0 : 1 }
}
