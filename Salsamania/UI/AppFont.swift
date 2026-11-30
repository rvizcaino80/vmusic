import SwiftUI
import CoreText

/// Tipografía de la app: GitLab Sans (variable, incluida en el bundle).
enum AppFont {
    static let family = "GitLab Sans"

    /// Registra las fuentes incluidas para este proceso. Llamar antes de crear vistas.
    static func register() {
        for (name, ext) in [("GitLabSans", "woff2"), ("GitLabSans-Italic", "woff2"), ("Lobster-Regular", "ttf")] {
            guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
                NSLog("Falta la fuente \(name)")
                continue
            }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Tamaño mínimo de cualquier texto de la app.
    static let minimum: CGFloat = 14

    /// Tamaños de los estilos de texto. Ninguno baja de 14 pt.
    static func size(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: return 28
        case .title: return 24
        case .title2: return 20
        case .title3: return 17
        default: return minimum
        }
    }
}

extension Font {
    /// Estilo de texto del sistema, en GitLab Sans.
    static func gl(_ style: Font.TextStyle) -> Font {
        let font = Font.custom(AppFont.family, size: AppFont.size(style), relativeTo: style)
        return style == .headline ? font.weight(.semibold) : font
    }

    static func gl(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.custom(AppFont.family, fixedSize: max(AppFont.minimum, size)).weight(weight)
    }
}
