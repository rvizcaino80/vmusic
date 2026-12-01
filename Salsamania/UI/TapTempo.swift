import AppKit
import SwiftUI

// «Marcar tempo»: el usuario marca el pulso de la canción y la app calcula el BPM.
// Se marca con golpecitos en la carcasa del MacBook (el acelerómetro interno), con la barra
// espaciadora o con clics en el círculo. El resultado se guarda como tempo manual de la canción.

// MARK: - Cálculo del tempo

@Observable
@MainActor
final class TapTempoSession {
    private(set) var taps: [Date] = []
    /// Cuenta de golpes, para animar el círculo y las ondas.
    private(set) var pulse = 0
    /// De dónde vino el último golpe.
    private(set) var lastSource: Source = .click

    enum Source { case motion, key, click }

    /// Golpes que se tienen en cuenta (los últimos).
    static let window = 12
    /// Una pausa más larga que esto empieza una medición nueva.
    static let resetGap: TimeInterval = 2.2

    func tap(_ source: Source) {
        let now = Date()
        // Un mismo golpe puede llegar por dos vías (la tecla también mueve la carcasa).
        if let last = taps.last, now.timeIntervalSince(last) < 0.12 { return }
        if let last = taps.last, now.timeIntervalSince(last) > Self.resetGap { taps = [] }
        taps.append(now)
        if taps.count > Self.window + 1 { taps.removeFirst(taps.count - Self.window - 1) }
        lastSource = source
        pulse += 1
    }

    func reset() {
        taps = []
    }

    private var intervals: [Double] {
        zip(taps.dropFirst(), taps).map { $0.timeIntervalSince($1) }
    }

    /// Tempo marcado; nil hasta tener al menos 3 golpes.
    var bpm: Double? {
        let values = intervals
        guard values.count >= 2 else { return nil }
        let median = values.sorted()[values.count / 2]
        // Se descartan los golpes que se fueron mucho (más del 20 % de la mediana).
        let good = values.filter { abs($0 - median) / median < 0.2 }
        let mean = (good.isEmpty ? values : good).reduce(0, +) / Double((good.isEmpty ? values : good).count)
        return 60 / mean
    }

    /// Lo regular que va el marcado (0…1): sube con más golpes y con intervalos parecidos.
    var stability: Double {
        let values = intervals
        guard values.count >= 2 else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let deviation = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
        let regularity = max(0, 1 - (deviation / mean) * 8)
        let amount = min(1, Double(values.count) / 8)
        return regularity * amount
    }

    var isStable: Bool { stability >= 0.85 }
}

// MARK: - Pantalla

struct TapTempoOverlay: View {
    /// Barra espaciadora pulsada con la pantalla abierta (la envía el monitor de teclado).
    static let spaceTap = Notification.Name("salsamania.tapTempo.space")

    let song: Song
    let model: AppModel
    @State private var session = TapTempoSession()
    @State private var detector = MotionTapDetector()
    @State private var motionAvailable = false
    @State private var listening = false
    @State private var ripples: [Ripple] = []

    private struct Ripple: Identifiable {
        let id = UUID()
        let color: Color
    }

    private var accent: Color { model.theme.primary }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }
            VStack(spacing: 18) {
                VStack(spacing: 4) {
                    Text("Marcar tempo").font(.gl(size: 20, weight: .bold))
                    Text(song.name).font(.gl(.body)).foregroundStyle(.secondary).lineLimit(1)
                }
                drum
                    .frame(width: 280, height: 280)
                hint
                HStack(spacing: 8) {
                    Button(listening ? "Detener" : "Escuchar") { toggleListening() }
                        .helpTip("Suena en la salida secundaria (auriculares), desde un tercio de la canción, para marcar encima")
                    Button("Empezar de nuevo") { session.reset() }.disabled(session.taps.isEmpty)
                    Spacer()
                    Button("Cancelar") { close() }
                    Button("Guardar") { save() }
                        .buttonStyle(PanelButtonStyle(primary: true))
                        .disabled(session.bpm == nil || session.taps.count < 5)
                }
            }
            .padding(24)
            .frame(width: 460)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Ink.gray(1)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
            .font(.gl(.body))
        }
        .onAppear {
            detector.onTap = { tap(.motion) }
            motionAvailable = detector.start()
        }
        .onDisappear {
            detector.stop()
            if listening { model.audio.preview.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.spaceTap)) { _ in tap(.key) }
    }

    // MARK: Tambor

    private var drum: some View {
        let stable = session.isStable
        let ringColor = stable ? Color(hex: 0x22c55e) : accent
        return ZStack {
            // Ondas que salen con cada golpe.
            ForEach(ripples) { ripple in
                RippleRing(color: ripple.color)
            }
            // Anillo de regularidad: se llena a medida que el marcado es parejo.
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 10)
                .padding(20)
            Circle().trim(from: 0, to: session.stability)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(20)
                .animation(.easeOut(duration: 0.25), value: session.stability)
            // El parche: late con cada golpe.
            Circle()
                .fill(RadialGradient(colors: [accent.opacity(0.95), accent.opacity(0.6)], center: .center, startRadius: 4, endRadius: 110))
                .padding(42)
                .keyframeAnimator(initialValue: 1.0, trigger: session.pulse) { content, scale in
                    content.scaleEffect(scale)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(0.9, duration: 0.05)
                        SpringKeyframe(1.0, duration: 0.35, spring: .bouncy)
                    }
                }
            VStack(spacing: 2) {
                if let bpm = session.bpm {
                    Text("\(Int(bpm.rounded()))")
                        .font(.gl(size: 64, weight: .bold)).monospacedDigit()
                        .contentTransition(.numericText(value: bpm))
                        .animation(.snappy, value: Int(bpm.rounded()))
                    Text(stable ? "BPM ✓" : "BPM").font(.gl(size: 15, weight: .semibold)).opacity(0.85)
                } else {
                    Image(systemName: "hand.tap.fill").font(.system(size: 40, weight: .semibold))
                    Text(session.taps.isEmpty ? "¡Dale!" : "\(session.taps.count)…").font(.gl(size: 17, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .allowsHitTesting(false)
        }
        .contentShape(Circle())
        .onTapGesture { tap(.click) }
        .accessibilityElement()
        .accessibilityLabel(session.bpm.map { "Tempo marcado: \(Int($0.rounded())) BPM" } ?? "Toca para marcar el tempo")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap(.click) }
    }

    private var hint: some View {
        let sources = motionAvailable ? "Golpea suave la carcasa del Mac, pulsa espacio o haz clic en el círculo" : "Pulsa espacio o haz clic en el círculo"
        return VStack(spacing: 4) {
            Text(sources + " al ritmo de la música.")
                .multilineTextAlignment(.center)
            Text(session.taps.count < 5 ? "Con 5 golpes o más ya se puede guardar." : session.isStable ? "¡Estable! Puedes guardarlo." : "Sigue marcando hasta que el anillo se ponga verde.")
                .foregroundStyle(.secondary)
        }
        .font(.gl(.callout))
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Acciones

    private func tap(_ source: TapTempoSession.Source) {
        let before = session.pulse
        session.tap(source)
        guard session.pulse != before else { return }
        let color: Color = source == .motion ? Color(hex: 0xf59e0b) : accent
        ripples.append(Ripple(color: color))
        if ripples.count > 6 { ripples.removeFirst(ripples.count - 6) }
    }

    private func toggleListening() {
        if listening {
            model.audio.preview.stop()
        } else {
            model.audio.preview.start(song: song, source: "tap-\(song.id)", ratio: 0.33)
        }
        listening.toggle()
    }

    private func save() {
        guard let bpm = session.bpm else { return }
        model.saveManualBPM(song.id, bpm: (bpm * 10).rounded() / 10)
        close()
    }

    private func close() {
        model.tapTempoSongID = nil
    }
}

/// Onda que sale del círculo con cada golpe y se desvanece.
private struct RippleRing: View {
    let color: Color
    @State private var grown = false

    var body: some View {
        Circle()
            .stroke(color, lineWidth: grown ? 1 : 6)
            .padding(42)
            .scaleEffect(grown ? 1.55 : 1)
            .opacity(grown ? 0 : 0.8)
            .onAppear { withAnimation(.easeOut(duration: 0.7)) { grown = true } }
            .allowsHitTesting(false)
    }
}
