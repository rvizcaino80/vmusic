import Foundation

/// Temporadas del año. Solo cambian la parte gráfica: el gorro del CD (salvo en Año Nuevo), el fondo de los decks y alguna animación.
enum Season: String, CaseIterable, Identifiable {
    case christmas, newYear, halloween

    var id: String { rawValue }

    var label: String {
        switch self {
        case .christmas: return "Navidad"
        case .newYear: return "Año Nuevo"
        case .halloween: return "Halloween"
        }
    }

    /// Si los CD llevan gorro.
    var hasHat: Bool { self != .newYear }

    /// Fechas de cada temporada, como mes × 100 + día.
    private func contains(_ day: Int) -> Bool {
        switch self {
        case .christmas: return (1201...1226).contains(day)
        case .newYear: return day >= 1227 || day <= 102
        case .halloween: return (1015...1031).contains(day)
        }
    }

    /// Temporada que corresponde a una fecha, si hay alguna.
    static func on(_ date: Date, timeZone: TimeZone = .current) -> Season? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.component(.month, from: date) * 100 + calendar.component(.day, from: date)
        return allCases.first { $0.contains(day) }
    }

    /// Primeros minutos del 1 de enero. El margen evita celebrarlo tarde si el Mac estaba en reposo a medianoche.
    static func isNewYearMidnight(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        return parts.month == 1 && parts.day == 1 && parts.hour == 0 && (parts.minute ?? 0) < 5
    }

    static let automatic = "auto"
    static let off = "off"

    /// Temporada que se muestra según el ajuste: automática, desactivada o una fija.
    static func active(mode: String, date: Date, timeZone: TimeZone = .current) -> Season? {
        mode == automatic ? on(date, timeZone: timeZone) : Season(rawValue: mode)
    }
}
