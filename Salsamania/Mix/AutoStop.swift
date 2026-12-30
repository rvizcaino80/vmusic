import Foundation

/// Apagado de la música continua por tiempo. Al cumplirse, la canción que suena llega a su final, no entra otra
/// y la música para. Sin tiempo elegido no hay límite: así empieza siempre la app y así queda al cumplirse.
///
/// Para engancharse al final (p. ej. la grabación de una sesión): `restart()` pone el conteo a cero, para que
/// empiece con la primera canción, y `onFinished` avisa una sola vez, cuando la música ya paró.
@Observable
final class AutoStop {
    enum Choice: Equatable {
        /// Cuenta desde que suena música.
        case minutes(Int)
        /// Hora fija, en minutos desde la medianoche.
        case clock(Int)
    }

    enum Phase: Equatable {
        case off
        /// Hay tiempo elegido, pero no música: el conteo empieza con la primera canción.
        case waiting
        case running(until: Date)
        /// Se cumplió el tiempo y está terminando la última canción.
        case finishing
    }

    static let presets = [30, 60, 120, 180]
    static let extensionMinutes = 15
    static let minutesRange = 1...(24 * 60)
    /// Donde la versión con casilla guardaba el tiempo. Ya no se recuerda.
    private static let oldKeys = ["autoStop.minutes", "autoStop.clock"]

    /// Tiempo elegido; nil es ilimitado.
    private(set) var choice: Choice?
    private(set) var phase: Phase = .off { didSet { updateTimer() } }
    /// Minutos que faltan, redondeados hacia arriba. Solo cambia cuando cambia lo que se muestra.
    private(set) var minutesLeft = 0

    @ObservationIgnored var isSounding: () -> Bool = { false }
    /// Se cumplió el tiempo: hay que apagar la música continua y no dejar entrar otra canción.
    /// Devuelve si queda una canción terminando.
    @ObservationIgnored var onExpire: () -> Bool = { false }
    /// Se alargó el tiempo con la última canción en marcha: la música sigue.
    @ObservationIgnored var onResume: () -> Void = {}
    /// Se volvió a ilimitado con la última canción en marcha: ya no hay que parar tras ella.
    @ObservationIgnored var onCancelFinish: () -> Void = {}
    /// La música paró por el tiempo. No se llama si antes se vuelve a ilimitado.
    @ObservationIgnored var onFinished: (() -> Void)?

    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var timer: Timer?

    init(defaults: UserDefaults = .standard, calendar: Calendar = .current, now: @escaping () -> Date = Date.init) {
        self.calendar = calendar
        self.now = now
        Self.oldKeys.forEach(defaults.removeObject)
    }

    deinit { timer?.invalidate() }

    var isOn: Bool { phase != .off }
    var canExtend: Bool {
        switch phase {
        case .running, .finishing: return true
        case .off, .waiting: return false
        }
    }

    // MARK: - Acciones del usuario

    /// Elegir un tiempo lo activa y cuenta desde ahora; nil es ilimitado y lo desactiva.
    func choose(_ new: Choice?) {
        guard let new else { return cancel() }
        let wasFinishing = phase == .finishing
        choice = new
        start()
        // La última canción ya no lo es: la música sigue.
        if wasFinishing { onResume() }
    }

    func extend() {
        let more = TimeInterval(Self.extensionMinutes * 60)
        switch phase {
        case .running(let until):
            phase = .running(until: until.addingTimeInterval(more))
        case .finishing:
            phase = .running(until: now().addingTimeInterval(more))
            onResume()
        case .off, .waiting:
            break
        }
    }

    // MARK: - Avisos de la app

    /// Vuelve a contar desde cero, a partir de la próxima canción (sesión nueva o grabación).
    /// Una hora fija no cambia.
    func restart() {
        guard case .running = phase, case .minutes = choice else { return }
        start()
    }

    func musicChanged() {
        if phase == .waiting, isSounding() { start() }
    }

    func continuousChanged(enabled: Bool) {
        // Al cumplirse el tiempo es este apagado el que la quita: solo cuenta si la vuelve a poner el usuario.
        if enabled == (phase == .finishing) { cancel() }
    }

    /// Terminó la última canción.
    func lastSongEnded() {
        guard phase == .finishing else { return }
        choice = nil
        phase = .off
        onFinished?()
    }

    func tick() {
        guard case .running(let until) = phase else { return }
        guard now() >= until else {
            updateMinutesLeft(until)
            return
        }
        phase = .finishing
        // Sin música no hay nada que terminar.
        if !onExpire() { lastSongEnded() }
    }

    // MARK: - Interior

    private func start() {
        switch choice {
        case nil: phase = .off
        case .minutes(let minutes):
            phase = isSounding() ? .running(until: now().addingTimeInterval(TimeInterval(minutes * 60))) : .waiting
        case .clock(let clock):
            let time = DateComponents(hour: clock / 60, minute: clock % 60, second: 0)
            guard let until = calendar.nextDate(after: now(), matching: time, matchingPolicy: .nextTime) else { return cancel() }
            phase = .running(until: until)
        }
    }

    private func cancel() {
        let wasFinishing = phase == .finishing
        choice = nil
        phase = .off
        if wasFinishing { onCancelFinish() }
    }

    private func updateMinutesLeft(_ until: Date) {
        let left = max(1, Int((until.timeIntervalSince(now()) / 60).rounded(.up)))
        if left != minutesLeft { minutesLeft = left }
    }

    private func updateTimer() {
        guard case .running(let until) = phase else {
            timer?.invalidate()
            timer = nil
            return
        }
        updateMinutesLeft(until)
        guard timer == nil else { return }
        let new = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(new, forMode: .common)
        timer = new
    }

    // MARK: - Textos

    static let unlimited = "Ilimitado"

    /// Lo que muestra el control (sin límite, el símbolo ∞ en lugar de la palabra): el tiempo elegido o, en marcha, el que queda.
    var label: String {
        switch phase {
        case .running: return Self.describe(minutes: minutesLeft)
        case .finishing: return "Última"
        case .off, .waiting:
            switch choice {
            case nil: return Self.unlimited
            case .minutes(let minutes): return Self.describe(minutes: minutes)
            case .clock(let clock): return Self.describe(clock: clock)
            }
        }
    }

    /// «45 min», «2 h», «1 h 30».
    static func describe(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest)"
    }

    /// «2:00 a. m.».
    static func describe(clock: Int) -> String {
        let hour = clock / 60
        return String(format: "%d:%02d %@", hour % 12 == 0 ? 12 : hour % 12, clock % 60, hour < 12 ? "a. m." : "p. m.")
    }

    /// Lee una duración escrita a mano: «90» (minutos), «1:30», «2 h», «1 h 30», «45 min».
    static func parseMinutes(_ text: String) -> Int? {
        let clean = text.lowercased().filter { !$0.isWhitespace }
        guard let match = clean.wholeMatch(of: /(?:(\d{1,2})(?::|h(?:oras?)?))?(?:(\d{1,4})(?:m|min|minutos?)?)?/) else { return nil }
        guard match.1 != nil || match.2 != nil else { return nil }
        let total = (match.1.flatMap { Int($0) } ?? 0) * 60 + (match.2.flatMap { Int($0) } ?? 0)
        return minutesRange.contains(total) ? total : nil
    }

    /// Lee una hora escrita a mano: «2:00», «2 am», «11:30 p. m.», «23:30». Sin a. m. ni p. m., una hora
    /// de 1 a 12 es la próxima que llegue: a las 8 de la noche, «2» son las 2 de la madrugada.
    static func parseClock(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Int? {
        let clean = text.lowercased().filter { !$0.isWhitespace && $0 != "." }
        guard let match = clean.wholeMatch(of: /(\d{1,2})(?::(\d{2}))?(am|pm)?/), let hour = Int(match.1) else { return nil }
        let minute = match.2.flatMap { Int($0) } ?? 0
        guard minute < 60 else { return nil }
        if let half = match.3 {
            guard (1...12).contains(hour) else { return nil }
            return (hour % 12 + (half == "pm" ? 12 : 0)) * 60 + minute
        }
        guard hour < 24 else { return nil }
        // «0:30» y «02:00» ya dicen que son de 24 horas.
        guard (1...12).contains(hour), !match.1.hasPrefix("0") else { return hour * 60 + minute }
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let current = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let morning = hour % 12 * 60 + minute
        func wait(_ clock: Int) -> Int { (clock - current - 1 + 1440) % 1440 }
        return wait(morning) <= wait(morning + 720) ? morning : morning + 720
    }
}
