import SwiftUI

struct ColorScheme11: Identifiable, Hashable {
    let id: String
    let label: String
    let primary: Color
    let waveA: Color
    let waveB: Color
    let body: Color

    // Los colores de cada deck y el acento son fijos; solo cambia oscuro o claro.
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
    /// Esquema de color de la interfaz: "dark" o "light".
    var modernScheme: String { didSet { defaults.set(modernScheme, forKey: "modernScheme"); onChange?() } }
    var modernIsDark: Bool { modernScheme != "light" }
    /// Temporada que se muestra: `Season.automatic` (según la fecha), `Season.off` o una fija.
    var seasonMode: String { didSet { defaults.set(seasonMode, forKey: "seasonMode") } }
    /// Fondo animado y momentos especiales de la temporada. Sin esto queda solo el gorro, en las temporadas que lo llevan.
    var seasonAnimations: Bool { didSet { defaults.set(seasonAnimations, forKey: "seasonAnimations") } }
    /// Se actualiza al cambiar el día, para que la temporada cambie aunque la app siga abierta.
    private(set) var today = Date()
    var season: Season? { Season.active(mode: seasonMode, date: today) }
    /// Ajustes en uso, para que los estilos comunes (`Ink`) sepan qué esquema pintar.
    @ObservationIgnored static weak var current: AppSettings?
    var showAdvanced: Bool { didSet { defaults.set(showAdvanced, forKey: "showAdvanced"); onChange?() } }
    var autoUpdateCovers: Bool { didSet { defaults.set(autoUpdateCovers, forKey: "autoUpdateCovers"); onChange?() } }
    /// Durante el crossfade, la canción que entra se acerca al tempo de la que sale.
    var matchTempo: Bool { didSet { defaults.set(matchTempo, forKey: "matchTempo"); onChange?() } }
    /// Volumen parejo: cada canción se sube o se baja según su volumen medido, para que todas suenen a un nivel parecido.
    var evenVolume: Bool { didSet { defaults.set(evenVolume, forKey: "evenVolume"); onChange?() } }
    /// Limitador en la salida principal: contiene los picos en vez de dejar que saturen.
    var outputLimiter: Bool { didSet { defaults.set(outputLimiter, forKey: "outputLimiter"); onChange?() } }
    /// Mostrar en cada deck el ajuste de velocidad del tempo igualado («Mix −2»).
    var showMixAdjustment: Bool { didSet { defaults.set(showMixAdjustment, forKey: "showMixAdjustment") } }
    /// Canciones automáticas que la música continua mantiene al final de la cola.
    var continuousAhead: Int { didSet { defaults.set(continuousAhead, forKey: "continuousAhead"); onChange?() } }
    /// Mini reproductor que se despliega al pasar el ratón por el notch.
    var showNotch: Bool { didSet { defaults.set(showNotch, forKey: "showNotch") } }

    /// Buscar la letra de las canciones que se cargan en los decks.
    var lyricsEnabled: Bool { didSet { defaults.set(lyricsEnabled, forKey: "lyricsEnabled") } }
    /// Corregir los tiempos de la letra transcribiendo el audio (usa un modelo que se descarga la primera vez).
    var lyricsAutoCorrect: Bool { didSet { defaults.set(lyricsAutoCorrect, forKey: "lyricsAutoCorrect") } }
    /// Mostrar en cada deck la línea de la letra que suena.
    var lyricsInDeck: Bool { didSet { defaults.set(lyricsInDeck, forKey: "lyricsInDeck") } }
    /// Guardar un `.lrc` junto a cada archivo de audio.
    var lyricsExportLRC: Bool { didSet { defaults.set(lyricsExportLRC, forKey: "lyricsExportLRC") } }

    /// Se llama tras cada cambio, para aplicarlo al momento.
    @ObservationIgnored var onChange: (() -> Void)?

    init() {
        defaults.register(defaults: [
            "crossfaderTime": 8.0, "recentHours": 24, "historyLimit": 100, "baseSpeed": 0,
            "showAdvanced": false, "autoUpdateCovers": false,
        ])
        crossfaderTime = defaults.double(forKey: "crossfaderTime")
        recentHours = defaults.integer(forKey: "recentHours")
        historyLimit = defaults.integer(forKey: "historyLimit")
        baseSpeed = defaults.integer(forKey: "baseSpeed")
        deckDeviceUID = defaults.string(forKey: "deckDeviceUID") ?? ""
        previewDeviceUID = defaults.string(forKey: "previewDeviceUID") ?? ""
        excludedTagIDs = Set((defaults.array(forKey: "excludedTagIDs") as? [Int] ?? []).map { Int64($0) })
        modernScheme = defaults.string(forKey: "modernScheme") ?? "dark"
        let mode = defaults.string(forKey: "seasonMode") ?? Season.automatic
        // Una temporada guardada que ya no existe vuelve a automática.
        seasonMode = mode == Season.off || Season(rawValue: mode) != nil ? mode : Season.automatic
        seasonAnimations = defaults.object(forKey: "seasonAnimations") as? Bool ?? true
        showAdvanced = defaults.bool(forKey: "showAdvanced")
        autoUpdateCovers = defaults.bool(forKey: "autoUpdateCovers")
        matchTempo = defaults.object(forKey: "matchTempo") as? Bool ?? true
        evenVolume = defaults.object(forKey: "evenVolume") as? Bool ?? true
        outputLimiter = defaults.object(forKey: "outputLimiter") as? Bool ?? true
        showMixAdjustment = defaults.object(forKey: "showMixAdjustment") as? Bool ?? true
        showNotch = defaults.object(forKey: "showNotch") as? Bool ?? true
        lyricsEnabled = defaults.object(forKey: "lyricsEnabled") as? Bool ?? true
        lyricsAutoCorrect = defaults.object(forKey: "lyricsAutoCorrect") as? Bool ?? true
        lyricsInDeck = defaults.object(forKey: "lyricsInDeck") as? Bool ?? true
        lyricsExportLRC = defaults.bool(forKey: "lyricsExportLRC")
        let ahead = defaults.object(forKey: "continuousAhead") as? Int ?? ContinuousMix.defaultAhead
        continuousAhead = min(ContinuousMix.aheadRange.upperBound, max(ContinuousMix.aheadRange.lowerBound, ahead))
        AppSettings.current = self
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            self?.today = Date()
        }
    }

    var theme: ColorScheme11 { modernIsDark ? .modernDark : .modernLight }
}
