import SwiftUI

struct ColorScheme11: Identifiable, Hashable {
    let id: String
    let label: String
    let primary: Color
    let waveA: Color
    let waveB: Color
    let body: Color

    // Mismos identificadores, nombres y colores que la app original (Settings.vue y main.css).
    static let all: [ColorScheme11] = [
        .init(id: "sunset", label: "Atardecer", primary: Color(hex: 0xea580c), waveA: Color(hex: 0xf59e0b), waveB: Color(hex: 0xf43f5e), body: Color(hex: 0x2f1723)),
        .init(id: "ocean", label: "Aurora", primary: Color(hex: 0x14b8a6), waveA: Color(hex: 0x2dd4bf), waveB: Color(hex: 0x22d3ee), body: Color(hex: 0x082025)),
        .init(id: "bosque", label: "Bosque", primary: Color(hex: 0x2f855a), waveA: Color(hex: 0x65a30d), waveB: Color(hex: 0x0ea5a4), body: Color(hex: 0x13251c)),
        .init(id: "linen", label: "Campo", primary: Color(hex: 0xfdbb2d), waveA: Color(hex: 0xfdbb2d), waveB: Color(hex: 0x22c1c3), body: Color(hex: 0x211d18)),
        .init(id: "aurora", label: "Chicle", primary: Color(hex: 0x00bbff), waveA: Color(hex: 0xff00ae), waveB: Color(hex: 0x00bbff), body: Color(hex: 0x101820)),
        .init(id: "tormenta_cobre", label: "Cobre", primary: Color(hex: 0xa05a2c), waveA: Color(hex: 0xd1925b), waveB: Color(hex: 0x7a4a2a), body: Color(hex: 0x201710)),
        .init(id: "monochrome", label: "Deportivo", primary: Color(hex: 0x3b82f6), waveA: Color(hex: 0x3b82f6), waveB: Color(hex: 0xef4444), body: Color(hex: 0x171717)),
        // Propio de la versión nativa: fondo casi negro neutro con acentos violeta y cian.
        .init(id: "neon", label: "Neón", primary: Color(hex: 0x6366f1), waveA: Color(hex: 0x8b5cf6), waveB: Color(hex: 0x22d3ee), body: Color(hex: 0x09090f)),
        .init(id: "oceano", label: "Océano", primary: Color(hex: 0x0284c7), waveA: Color(hex: 0x38bdf8), waveB: Color(hex: 0x0369a1), body: Color(hex: 0x03111a)),
        .init(id: "orquidea", label: "Orquídea", primary: Color(hex: 0x9333ea), waveA: Color(hex: 0xc084fc), waveB: Color(hex: 0x7e22ce), body: Color(hex: 0x1a1024)),
        .init(id: "nocturno", label: "Playa", primary: Color(hex: 0x006fff), waveA: Color(hex: 0xdeb900), waveB: Color(hex: 0x006fff), body: Color(hex: 0x010014)),
        .init(id: "coral", label: "Rubí", primary: Color(hex: 0xdc2626), waveA: Color(hex: 0xef4444), waveB: Color(hex: 0xbe123c), body: Color(hex: 0x2a1115)),
    ]

    // Tema Moderno: los colores de cada deck y el acento son fijos; solo cambia oscuro o claro.
    static let modernDark = ColorScheme11(id: "modern-dark", label: "Oscuro", primary: Color(hex: 0x3d7bff), waveA: Color(hex: 0x8b7cf6), waveB: Color(hex: 0x3ecbe0), body: Color(hex: 0x0b0b0d))
    static let modernLight = ColorScheme11(id: "modern-light", label: "Claro", primary: Color(hex: 0x2563eb), waveA: Color(hex: 0x5b4bd6), waveB: Color(hex: 0x0b8ea3), body: Color(hex: 0xf3f3f1))
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255, opacity: opacity)
    }
}

/// Ajustes de la app, guardados en UserDefaults.
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var crossfaderTime: Double { didSet { defaults.set(crossfaderTime, forKey: "crossfaderTime"); onChange?() } }
    var recentHours: Int { didSet { defaults.set(recentHours, forKey: "recentHours"); onChange?() } }
    var historyLimit: Int { didSet { defaults.set(historyLimit, forKey: "historyLimit"); onChange?() } }
    var baseSpeed: Int { didSet { defaults.set(baseSpeed, forKey: "baseSpeed"); onChange?() } }
    var deckDeviceUID: String { didSet { defaults.set(deckDeviceUID, forKey: "deckDeviceUID"); onChange?() } }
    var previewDeviceUID: String { didSet { defaults.set(previewDeviceUID, forKey: "previewDeviceUID"); onChange?() } }
    var excludedTagIDs: Set<Int64> { didSet { defaults.set(excludedTagIDs.map { Int($0) }, forKey: "excludedTagIDs"); onChange?() } }
    /// Tema de la interfaz: "classic" (el de siempre, con sus esquemas de color) o "modern".
    var uiTheme: String { didSet { defaults.set(uiTheme, forKey: "uiTheme"); onChange?() } }
    /// Esquema del tema Moderno: "dark" o "light".
    var modernScheme: String { didSet { defaults.set(modernScheme, forKey: "modernScheme"); onChange?() } }
    var isModern: Bool { uiTheme == "modern" }
    var modernIsDark: Bool { modernScheme != "light" }
    /// Ajustes en uso, para que los estilos comunes (`Ink`) sepan qué tema pintar.
    @ObservationIgnored static weak var current: AppSettings?
    var colorSchemeID: String { didSet { defaults.set(colorSchemeID, forKey: "colorSchemeID"); onChange?() } }
    var showAdvanced: Bool { didSet { defaults.set(showAdvanced, forKey: "showAdvanced"); onChange?() } }
    var autoUpdateCovers: Bool { didSet { defaults.set(autoUpdateCovers, forKey: "autoUpdateCovers"); onChange?() } }
    /// Durante el crossfade, la canción que entra se acerca al tempo de la que sale.
    var matchTempo: Bool { didSet { defaults.set(matchTempo, forKey: "matchTempo"); onChange?() } }
    /// Texto del logo de la ventana principal. Vacío o "Salsamanía" muestra el logo original.
    var logoText: String { didSet { defaults.set(logoText, forKey: "logoText"); onChange?() } }

    /// Se llama tras cada cambio, para aplicarlo al momento.
    @ObservationIgnored var onChange: (() -> Void)?

    init() {
        defaults.register(defaults: [
            "crossfaderTime": 8.0, "recentHours": 24, "historyLimit": 100, "baseSpeed": 0,
            "colorSchemeID": "sunset", "showAdvanced": false, "autoUpdateCovers": false,
        ])
        crossfaderTime = defaults.double(forKey: "crossfaderTime")
        recentHours = defaults.integer(forKey: "recentHours")
        historyLimit = defaults.integer(forKey: "historyLimit")
        baseSpeed = defaults.integer(forKey: "baseSpeed")
        deckDeviceUID = defaults.string(forKey: "deckDeviceUID") ?? ""
        previewDeviceUID = defaults.string(forKey: "previewDeviceUID") ?? ""
        excludedTagIDs = Set((defaults.array(forKey: "excludedTagIDs") as? [Int] ?? []).map { Int64($0) })
        colorSchemeID = defaults.string(forKey: "colorSchemeID") ?? "sunset"
        uiTheme = defaults.string(forKey: "uiTheme") ?? "classic"
        modernScheme = defaults.string(forKey: "modernScheme") ?? "dark"
        showAdvanced = defaults.bool(forKey: "showAdvanced")
        autoUpdateCovers = defaults.bool(forKey: "autoUpdateCovers")
        logoText = defaults.string(forKey: "logoText") ?? AppSettings.defaultLogoText
        matchTempo = defaults.object(forKey: "matchTempo") as? Bool ?? true
        AppSettings.current = self
    }

    static let defaultLogoText = "Salsamanía"

    /// El texto pide el logo original (el dibujado a mano).
    var usesOriginalLogo: Bool {
        let text = logoText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text == AppSettings.defaultLogoText
    }

    var theme: ColorScheme11 {
        if isModern { return modernIsDark ? .modernDark : .modernLight }
        return ColorScheme11.all.first { $0.id == colorSchemeID } ?? ColorScheme11.all[0]
    }
}
