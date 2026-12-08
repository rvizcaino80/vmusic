import Foundation

/// Tramo de la canción que se ve en el editor de onda: escala (zoom) y desplazamiento.
/// Es lógica pura, sin vistas, para poder probarla aparte.
struct WaveViewport: Equatable {
    /// Zoom máximo, en píxeles por segundo.
    static let maxScale = 2000.0

    private(set) var duration = 0.0
    private(set) var width = 0.0
    /// Píxeles por segundo.
    private(set) var scale = 0.0
    /// Segundo que queda en el borde izquierdo.
    private(set) var offset = 0.0
    /// La vista muestra la canción entera; sigue ajustada si cambia el ancho o la duración.
    private(set) var fitted = true

    /// Escala con la que la canción entera cabe en el ancho.
    var minScale: Double { duration > 0 && width > 0 ? width / duration : 0 }
    var topScale: Double { max(Self.maxScale, minScale) }
    /// Segundos que caben en el ancho.
    var visible: Double { scale > 0 ? width / scale : 0 }

    func x(_ seconds: Double) -> Double { (seconds - offset) * scale }
    func seconds(x: Double) -> Double { scale > 0 ? offset + x / scale : offset }

    mutating func resize(width: Double? = nil, duration: Double? = nil) {
        if let width { self.width = max(0, width) }
        if let duration { self.duration = max(0, duration) }
        if fitted { fit() } else { setScale(scale, anchorX: self.width / 2) }
    }

    /// Muestra la canción entera.
    mutating func fit() {
        scale = minScale
        offset = 0
        fitted = true
    }

    /// Cambia la escala dejando quieto el punto de la canción que está bajo `anchorX`.
    mutating func setScale(_ value: Double, anchorX: Double) {
        guard minScale > 0 else { return }
        let anchor = seconds(x: anchorX)
        let next = min(topScale, max(minScale, value))
        scale = next
        fitted = next <= minScale * 1.0001
        offset = clamped(anchor - anchorX / next)
    }

    mutating func zoom(by factor: Double, anchorX: Double) {
        guard factor > 0, scale > 0 else { return }
        setScale(scale * factor, anchorX: anchorX)
    }

    mutating func pan(byPixels dx: Double) {
        guard scale > 0 else { return }
        offset = clamped(offset + dx / scale)
    }

    mutating func center(on seconds: Double) {
        offset = clamped(seconds - visible / 2)
    }

    /// Si ese segundo no está a la vista, mueve la vista para que quede cerca del borde izquierdo.
    mutating func reveal(_ seconds: Double) {
        guard scale > 0 else { return }
        let position = x(seconds)
        if position < 0 || position > width { offset = clamped(seconds - visible * 0.1) }
    }

    /// Acompaña al cursor mientras suena: cuando llega al borde derecho, pasa de página.
    /// Si el cursor no estaba a la vista (el usuario se fue a mirar otra zona), no se mueve.
    mutating func follow(from old: Double, to new: Double) {
        guard scale > 0, !fitted else { return }
        let before = x(old)
        guard before >= 0, before <= width, x(new) > width * 0.92 else { return }
        offset = clamped(new - visible * 0.08)
    }

    /// Zoom como valor 0…1 en escala logarítmica (para el deslizador).
    var zoomLevel: Double {
        guard scale > 0, topScale > minScale, minScale > 0 else { return 0 }
        return min(1, max(0, log(scale / minScale) / log(topScale / minScale)))
    }

    mutating func setZoomLevel(_ level: Double, anchorX: Double) {
        guard minScale > 0 else { return }
        setScale(minScale * pow(topScale / minScale, min(1, max(0, level))), anchorX: anchorX)
    }

    private func clamped(_ value: Double) -> Double {
        min(max(0, value), max(0, duration - visible))
    }

    /// Separación entre marcas de la regla, en segundos, para que queden a unos 80 px o más.
    static func tickStep(scale: Double) -> Double {
        let steps: [Double] = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        guard scale > 0 else { return 600 }
        return steps.first { $0 * scale >= 80 } ?? 600
    }

    /// Texto de una marca de la regla: con centésimas cuando el paso es menor de un segundo.
    static func tickLabel(_ seconds: Double, step: Double) -> String {
        if step >= 1 {
            let s = Int(seconds.rounded())
            return String(format: "%d:%02d", s / 60, s % 60)
        }
        let hundredths = Int((seconds * 100).rounded())
        return String(format: "%d:%02d.%02d", hundredths / 6000, (hundredths / 100) % 60, hundredths % 100)
    }
}

/// Onda en detalle: mínimo y máximo de la señal por tramo, para dibujar con zoom alto.
struct WaveDetail {
    /// Tramos por segundo.
    let rate: Double
    let mins: [Float]
    let maxs: [Float]

    var isEmpty: Bool { mins.isEmpty }
    var duration: Double { rate > 0 ? Double(mins.count) / rate : 0 }

    init(rate: Double, mins: [Float], maxs: [Float]) {
        self.rate = rate
        self.mins = mins
        self.maxs = maxs
    }

    /// Onda simétrica a partir de los picos de amplitud (lo que hay hasta que termina el análisis en detalle).
    init(peaks: [Float], rate: Double) {
        self.rate = rate
        self.maxs = peaks
        self.mins = peaks.map { -$0 }
    }

    /// Picos de amplitud (0…1) a menor resolución, para la vista general.
    func peaks(perSecond target: Double) -> [Float] {
        guard !mins.isEmpty, target > 0, rate > 0 else { return [] }
        let count = Int((duration * target).rounded(.up))
        return (0..<count).map { index in
            let range = self.range(from: Double(index) / target, to: Double(index + 1) / target)
            return Swift.max(range.max, -range.min)
        }
    }

    /// Mínimo y máximo de la señal entre dos instantes.
    func range(from t0: Double, to t1: Double) -> (min: Float, max: Float) {
        let count = mins.count
        guard count > 0 else { return (0, 0) }
        let lo = min(count - 1, max(0, Int((t0 * rate).rounded(.down))))
        let hi = max(lo + 1, min(count, Int((t1 * rate).rounded(.up))))
        var low = mins[lo]
        var high = maxs[lo]
        var i = lo + 1
        while i < hi {
            if mins[i] < low { low = mins[i] }
            if maxs[i] > high { high = maxs[i] }
            i += 1
        }
        return (low, high)
    }
}
