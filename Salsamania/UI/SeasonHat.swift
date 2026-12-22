import SwiftUI

/// Gorro de temporada puesto sobre el CD. No gira con el disco ni recibe clics.
///
/// Se dibuja en unidades del diámetro del disco. El lienzo es más grande que el disco porque el gorro sobresale.
struct SeasonHat: View, Animatable {
    let season: Season
    /// Diámetro del disco.
    let size: CGFloat
    /// Grados que se balancea la punta.
    var sway: Double = 0

    var animatableData: Double {
        get { sway }
        set { sway = newValue }
    }

    private static let canvasScale: CGFloat = 2.1

    /// Altura de la base sobre el centro del disco y escala vertical.
    /// Los gorros cuya copa es más estrecha que el disco van más arriba, para que no asome por los lados,
    /// y algo más bajos de copa, para no llegar a la barra de título.
    private var seat: (height: CGFloat, stretch: CGFloat) {
        switch season {
        case .christmas: return (0.30, 1)
        case .newYear: return (0.385, 0.86)
        case .halloween: return (0.385, 0.88)
        }
    }

    var body: some View {
        Canvas { context, canvas in
            context.translateBy(x: canvas.width / 2, y: canvas.height / 2)
            context.scaleBy(x: size, y: size)
            // Apoyado en la parte alta del disco, como en una cabeza, y apenas ladeado.
            context.translateBy(x: 0, y: -seat.height)
            context.rotate(by: .degrees(-5))
            context.scaleBy(x: 1, y: seat.stretch)
            context.addFilter(.shadow(color: .black.opacity(0.5), radius: 0.035, y: 0.03))
            context.drawLayer { layer in
                switch season {
                case .christmas: Self.drawSanta(layer, sway: sway)
                case .newYear: Self.drawParty(layer, sway: sway * 0.4)
                case .halloween: Self.drawWitch(layer, sway: sway * 0.6)
                }
            }
        }
        .frame(width: size * Self.canvasScale, height: size * Self.canvasScale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Utilidades de dibujo

    private static func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func curve(_ start: CGPoint, _ end: CGPoint, _ control1: CGPoint, _ control2: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: control1, control2: control2)
        return path
    }

    /// Luz desde arriba a la izquierda.
    private static func volume(_ colors: [UInt32], center: CGPoint, radius: CGFloat) -> GraphicsContext.Shading {
        .radialGradient(Gradient(colors: colors.map { Color(hex: $0) }), center: center, startRadius: 0, endRadius: radius)
    }

    /// Pliegue, sombra o brillo de bordes suaves.
    private static func soft(_ context: GraphicsContext, _ path: Path, _ color: Color, width: CGFloat, blur: CGFloat) {
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: blur))
            layer.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
    }

    /// Azar repetible: el dibujo tiene que salir igual en cada repintado.
    private struct Dice {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed }
        mutating func roll(_ range: ClosedRange<Double>) -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + Double(state >> 40) / Double(1 << 24) * (range.upperBound - range.lowerBound)
        }
    }

    /// Grano de la tela.
    private static func grain(_ context: GraphicsContext, in area: CGRect, count: Int, light: Color, dark: Color, seed: UInt64) {
        var dice = Dice(seed)
        for index in 0..<count {
            let spot = point(dice.roll(area.minX...area.maxX), dice.roll(area.minY...area.maxY))
            context.fill(circle(spot, dice.roll(0.002...0.004)), with: .color(index % 2 == 0 ? light : dark))
        }
    }

    // MARK: Navidad

    /// Gorro clásico: un cono de terciopelo que se dobla y cae hacia un lado, con borde y pompón de peluche.
    private static func drawSanta(_ context: GraphicsContext, sway: Double) {
        let angle = sway * .pi / 180
        // La punta y el pompón giran alrededor del doblez.
        func tip(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let dx = x - 0.28, dy = y + 0.44
            return point(0.28 + dx * cos(angle) - dy * sin(angle), -0.44 + dx * sin(angle) + dy * cos(angle))
        }
        let shade = Color(hex: 0x4d040c), light = Color(hex: 0xffa294)
        let crease = point(0.225, -0.335)

        var cloth = Path()
        cloth.move(to: point(-0.41, 0.03))
        cloth.addCurve(to: point(0.06, -0.545), control1: point(-0.37, -0.20), control2: point(-0.20, -0.49))
        cloth.addCurve(to: tip(0.615, -0.16), control1: point(0.30, -0.60), control2: tip(0.56, -0.44))
        cloth.addLine(to: tip(0.515, -0.13))
        cloth.addCurve(to: crease, control1: tip(0.47, -0.27), control2: point(0.36, -0.36))
        cloth.addCurve(to: point(0.41, 0.03), control1: point(0.30, -0.23), control2: point(0.39, -0.12))
        cloth.closeSubpath()

        context.drawLayer { layer in
            layer.clip(to: cloth)
            layer.fill(cloth, with: volume([0xf2453c, 0xdb1f2a, 0xb3121f, 0x7d0a16], center: point(-0.14, -0.30), radius: 0.80))
            // Lado en sombra de la copa, bajo el doblez.
            soft(layer, curve(point(0.24, -0.33), point(0.43, 0.04), point(0.30, -0.22), point(0.41, -0.10)), shade.opacity(0.8), width: 0.13, blur: 0.05)
            // Parte de abajo de la punta que cae.
            soft(layer, curve(crease, tip(0.51, -0.12), point(0.36, -0.36), tip(0.47, -0.27)), shade.opacity(0.75), width: 0.06, blur: 0.025)
            // Pliegues que nacen en el doblez y se abren hacia la izquierda.
            for (end, c1, c2, width, strength) in [
                (point(-0.04, -0.485), point(0.16, -0.40), point(0.06, -0.455), 0.040, 0.60),
                (point(-0.20, -0.300), point(0.10, -0.345), point(-0.06, -0.345), 0.050, 0.60),
                (point(-0.22, -0.090), point(0.14, -0.250), point(-0.04, -0.170), 0.050, 0.50),
                (point(0.10, 0.000), point(0.21, -0.220), point(0.15, -0.100), 0.045, 0.50),
            ] as [(CGPoint, CGPoint, CGPoint, CGFloat, Double)] {
                let fold = curve(crease, end, c1, c2)
                soft(layer, fold, shade.opacity(strength), width: width, blur: 0.020)
                soft(layer, fold.offsetBy(dx: -0.015, dy: -0.040), light.opacity(strength * 0.6), width: width * 0.5, blur: 0.016)
            }
            // Luz en el contorno de arriba y a la izquierda.
            soft(layer, curve(point(-0.345, -0.10), point(0.04, -0.505), point(-0.29, -0.27), point(-0.16, -0.45)), light.opacity(0.75), width: 0.030, blur: 0.020)
            soft(layer, curve(point(0.10, -0.52), tip(0.565, -0.24), point(0.32, -0.545), tip(0.52, -0.42)), light.opacity(0.75), width: 0.028, blur: 0.016)
            // Sombra que deja el peluche sobre la tela.
            soft(layer, curve(point(-0.46, -0.07), point(0.46, -0.07), point(-0.2, 0.01), point(0.2, 0.01)), shade.opacity(0.7), width: 0.06, blur: 0.025)
        }

        drawFurBand(context)
        drawPompom(context, at: tip(0.565, -0.085), radius: 0.105)
    }

    /// Pelos o tiras agrupados por tono, de la sombra a la luz: así cada grupo se pinta de una vez.
    private struct Fur {
        private let tones: [UInt32]
        private let width: CGFloat
        private var paths: [Path]

        init(tones: [UInt32] = [0x9fabc6, 0xbcc6da, 0xd6dce9, 0xe9edf4, 0xf7f9fc, 0xffffff], width: CGFloat = 0.0085) {
            self.tones = tones
            self.width = width
            paths = Array(repeating: Path(), count: tones.count)
        }

        /// `tone`: 0 en sombra, 1 a plena luz.
        mutating func add(from root: CGPoint, angle: Double, length: CGFloat, bend: Double, tone: Double) {
            let index = Int((min(1, max(0, tone)) * Double(tones.count - 1)).rounded())
            paths[index].move(to: root)
            paths[index].addQuadCurve(to: point(root.x + cos(angle + bend) * length, root.y + sin(angle + bend) * length),
                                      control: point(root.x + cos(angle) * length * 0.6, root.y + sin(angle) * length * 0.6))
        }

        func draw(_ context: GraphicsContext) {
            for (path, tone) in zip(paths, tones) {
                context.stroke(path, with: .color(Color(hex: tone)), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
        }
    }

    /// Borde de peluche, curvado hacia abajo en el centro porque rodea el disco.
    private static func drawFurBand(_ context: GraphicsContext) {
        let half: CGFloat = 0.075
        func spine(_ t: Double) -> CGPoint { point(-0.425 + 0.85 * t, 0.07 * (1 - pow(2 * t - 1, 2)) - 0.005) }
        var base = Path()
        base.move(to: spine(0))
        for step in 1...24 { base.addLine(to: spine(Double(step) / 24)) }
        context.stroke(base, with: .linearGradient(Gradient(colors: [Color(hex: 0xf4f6fa), Color(hex: 0xb3bed4)]), startPoint: point(0, -0.07), endPoint: point(0, 0.14)),
                       style: StrokeStyle(lineWidth: half * 2, lineCap: .round))

        var dice = Dice(3), fur = Fur()
        for _ in 0..<1100 {
            // Un poco más allá de los extremos, para redondearlos.
            let t = dice.roll(-0.06...1.06), across = dice.roll(-1...1)
            let center = spine(min(1, max(0, t)))
            let beyond = t < 0 ? t : max(0, t - 1)
            let reach = (1 - pow(abs(beyond) / 0.075, 2)).squareRoot()
            let root = point(center.x + beyond * 0.85, center.y + across * half * reach)
            // El pelo sale hacia fuera: arriba sube, abajo cae y en los extremos se abre.
            let outward = atan2(across + 0.25, (t - 0.5) * 0.9 + beyond * 14)
            // Mechones: el tono varía a lo largo en ondas.
            let tuft = 0.13 * sin(t * 47 + across * 2.5) + 0.08 * sin(t * 101)
            let side = pow(abs(2 * t - 1), 3) * 0.18
            fur.add(from: root, angle: outward + dice.roll(-0.45...0.45), length: dice.roll(0.020...0.040), bend: dice.roll(-0.7...0.7),
                    tone: 0.68 - 0.42 * across + tuft - side + dice.roll(-0.14...0.14))
        }
        fur.draw(context)
    }

    private static func drawPompom(_ context: GraphicsContext, at center: CGPoint, radius: CGFloat) {
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.4), radius: 0.022, y: 0.015))
            layer.fill(circle(center, radius * 0.94), with: .radialGradient(Gradient(colors: [Color(hex: 0xf7f9fc), Color(hex: 0xa9b5cf)]),
                                                                          center: point(center.x - radius * 0.35, center.y - radius * 0.4), startRadius: 0, endRadius: radius * 1.5))
        }
        var dice = Dice(11), fur = Fur()
        for _ in 0..<520 {
            let angle = dice.roll(0...(2 * .pi)), distance = dice.roll(0...1).squareRoot()
            let x = cos(angle) * distance, y = sin(angle) * distance
            fur.add(from: point(center.x + x * radius * 0.9, center.y + y * radius * 0.9), angle: angle + dice.roll(-0.4...0.4),
                    length: dice.roll(0.018...0.034), bend: dice.roll(-0.6...0.6),
                    tone: 0.72 - 0.30 * x - 0.42 * y + 0.10 * sin(angle * 9) + dice.roll(-0.14...0.14))
        }
        fur.draw(context)
    }

    // MARK: Año Nuevo

    /// Cono de cartón metalizado azul con franjas y estrellas doradas, y espumillón en la base y en la punta.
    private static func drawParty(_ base: GraphicsContext, sway: Double) {
        var context = base
        // Es rígido: se mece entero sobre la base.
        context.rotate(by: .degrees(sway))
        let shade = Color(hex: 0x050b2b), light = Color(hex: 0xb9ccff)
        let apex = point(0, -0.49)

        var cone = Path()
        cone.move(to: point(-0.415, 0.02))
        cone.addLine(to: apex)
        cone.addLine(to: point(0.415, 0.02))
        cone.addQuadCurve(to: point(-0.415, 0.02), control: point(0, 0.14))
        cone.closeSubpath()

        /// Punto de la superficie: `across` de −1 a 1 y `down` de 0 (punta) a 1 (base).
        func surface(_ across: Double, _ down: Double) -> CGPoint {
            point(0.415 * across * down, apex.y + 0.51 * down + 0.06 * down * (1 - across * across))
        }
        /// Franja luminosa u oscura que nace en la punta y se ensancha hacia la base.
        func wedge(_ from: Double, _ to: Double) -> Path {
            var path = Path()
            path.move(to: apex)
            path.addLine(to: surface(from, 1.1))
            path.addLine(to: surface(to, 1.1))
            path.closeSubpath()
            return path
        }
        let gold = Gradient(stops: [
            .init(color: Color(hex: 0xb97a10), location: 0), .init(color: Color(hex: 0xfff0a8), location: 0.27), .init(color: Color(hex: 0xf4bd2e), location: 0.48),
            .init(color: Color(hex: 0xb8760c), location: 0.80), .init(color: Color(hex: 0x6e4304), location: 1),
        ])

        context.drawLayer { layer in
            layer.clip(to: cone)
            layer.fill(cone, with: .linearGradient(Gradient(colors: [Color(hex: 0x2b50cc), Color(hex: 0x3563ee), Color(hex: 0x2344b4), Color(hex: 0x14297a)]),
                                                   startPoint: point(-0.41, 0), endPoint: point(0.41, 0)))
            // Franjas doradas inclinadas que rodean el cono.
            for down in [0.30, 0.60, 0.90] {
                var stripe = Path()
                for step in 0...20 {
                    let across = -1.05 + 2.1 * Double(step) / 20
                    let spot = surface(across, down - 0.09 * across)
                    if step == 0 { stripe.move(to: spot) } else { stripe.addLine(to: spot) }
                }
                let half = 0.415 * down
                soft(layer, stripe.offsetBy(dx: 0, dy: 0.012), shade.opacity(0.6), width: 0.055, blur: 0.010)
                layer.stroke(stripe, with: .linearGradient(gold, startPoint: point(-half, 0), endPoint: point(half, 0)), lineWidth: 0.046)
                layer.stroke(stripe.offsetBy(dx: 0, dy: -0.019), with: .color(Color(hex: 0xfff7d1, opacity: 0.7)), lineWidth: 0.005)
            }
            // Estrellas y puntos entre las franjas.
            for (across, down, radius) in [(-0.22, 0.475, 0.036), (0.42, 0.42, 0.024), (-0.50, 0.77, 0.040), (0.10, 0.755, 0.046), (0.62, 0.69, 0.030)] {
                layer.fill(star(surface(across, down), radius), with: .linearGradient(Gradient(colors: [Color(hex: 0xfffbe0), Color(hex: 0xf7c843)]),
                                                                                      startPoint: point(0, surface(across, down).y - radius), endPoint: point(0, surface(across, down).y + radius)))
            }
            for (across, down) in [(0.14, 0.50), (-0.62, 0.56), (-0.20, 0.72), (0.40, 0.80), (0.38, 0.58), (-0.76, 0.86)] {
                layer.fill(circle(surface(across, down), 0.010), with: .color(Color(hex: 0xe5edff, opacity: 0.9)))
            }
            // Brillo del cartón metalizado y sombra en los costados.
            for (from, to, color, blur) in [(-0.62, -0.30, light.opacity(0.55), 0.020), (-0.20, -0.12, Color.white.opacity(0.30), 0.010),
                                            (0.50, 1.20, shade.opacity(0.75), 0.035), (-1.20, -0.88, shade.opacity(0.45), 0.020)] as [(Double, Double, Color, CGFloat)] {
                layer.drawLayer { inner in
                    inner.addFilter(.blur(radius: blur))
                    inner.fill(wedge(from, to), with: .color(color))
                }
            }
            // Sombra que deja el espumillón.
            soft(layer, curve(point(-0.44, -0.02), point(0.44, -0.02), point(-0.15, 0.04), point(0.15, 0.04)), shade.opacity(0.75), width: 0.05, blur: 0.022)
        }
        // Filo claro: separa el cono del fondo oscuro.
        var rim = Path()
        rim.move(to: point(-0.407, 0.01))
        rim.addLine(to: apex)
        context.stroke(rim, with: .color(light.opacity(0.6)), lineWidth: 0.007)

        drawTinselBand(context)
        drawTinselTop(context, at: point(0, -0.485))
    }

    private static func star(_ center: CGPoint, _ radius: CGFloat) -> Path {
        var path = Path()
        for index in 0..<10 {
            let angle = Double(index) * .pi / 5 - .pi / 2, reach = index % 2 == 0 ? radius : radius * 0.45
            let spot = point(center.x + cos(angle) * reach, center.y + sin(angle) * reach)
            if index == 0 { path.move(to: spot) } else { path.addLine(to: spot) }
        }
        path.closeSubpath()
        return path
    }

    private static let goldTinsel: [UInt32] = [0x7a4a05, 0xb87a10, 0xe0a21e, 0xf8c93e, 0xffe588, 0xfffbe3]

    /// Espumillón dorado en la base, curvado porque rodea el disco.
    private static func drawTinselBand(_ context: GraphicsContext) {
        func spine(_ t: Double) -> CGPoint { point(-0.43 + 0.86 * t, 0.07 * (1 - pow(2 * t - 1, 2)) + 0.012) }
        var base = Path()
        base.move(to: spine(0))
        for step in 1...20 { base.addLine(to: spine(Double(step) / 20)) }
        context.stroke(base, with: .color(Color(hex: 0xa86c0c)), style: StrokeStyle(lineWidth: 0.075, lineCap: .round))
        var dice = Dice(17), tinsel = Fur(tones: goldTinsel, width: 0.0075)
        for _ in 0..<760 {
            let t = dice.roll(0...1), across = dice.roll(-1...1), center = spine(t)
            let outward = atan2(across + 0.1, (t - 0.5) * 1.6)
            // Cada tira refleja la luz a su manera: el tono es muy desigual.
            tinsel.add(from: point(center.x, center.y + across * 0.034), angle: outward + dice.roll(-0.8...0.8), length: dice.roll(0.025...0.055),
                       bend: dice.roll(-0.4...0.4), tone: 0.55 - 0.25 * across - 0.2 * (t - 0.35) + dice.roll(-0.4...0.4))
        }
        tinsel.draw(context)
    }

    /// Penacho de tiras doradas y plateadas.
    private static func drawTinselTop(_ context: GraphicsContext, at center: CGPoint) {
        var dice = Dice(29)
        for (tones, count) in [(goldTinsel, 150), ([0x8b9cc4, 0xc3cfe8, 0xffffff], 60)] as [([UInt32], Int)] {
            var tinsel = Fur(tones: tones, width: 0.0085)
            for _ in 0..<count {
                let angle = dice.roll(0...(2 * .pi))
                tinsel.add(from: center, angle: angle, length: dice.roll(0.050...0.115), bend: dice.roll(-0.35...0.35),
                           tone: 0.6 - 0.2 * cos(angle) - 0.25 * sin(angle) + dice.roll(-0.35...0.35))
            }
            tinsel.draw(context)
        }
    }

    // MARK: Halloween

    /// Fieltro morado arrugado, de punta doblada, con ala ancha, cinta, hebilla dorada y un remiendo.
    private static func drawWitch(_ context: GraphicsContext, sway: Double) {
        let angle = sway * .pi / 180
        // La punta gira alrededor de la arruga.
        func tip(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let dx = x - 0.02, dy = y + 0.40
            return point(0.02 + dx * cos(angle) - dy * sin(angle), -0.40 + dx * sin(angle) + dy * cos(angle))
        }
        let shade = Color(hex: 0x120a24), light = Color(hex: 0xc9b0ff)

        // Ala: ondulada, más baja en el centro porque rodea el disco.
        var brim = Path()
        brim.move(to: point(-0.64, 0.045))
        brim.addCurve(to: point(0, -0.07), control1: point(-0.52, -0.05), control2: point(-0.25, -0.07))
        brim.addCurve(to: point(0.64, 0.015), control1: point(0.25, -0.07), control2: point(0.50, -0.07))
        brim.addCurve(to: point(0.05, 0.165), control1: point(0.56, 0.10), control2: point(0.32, 0.165))
        brim.addCurve(to: point(-0.64, 0.045), control1: point(-0.28, 0.165), control2: point(-0.54, 0.13))
        brim.closeSubpath()
        // Canto inferior: da grosor al ala.
        context.fill(brim.offsetBy(dx: 0, dy: 0.022), with: .color(Color(hex: 0x1c1033)))
        context.drawLayer { layer in
            layer.clip(to: brim)
            layer.fill(brim, with: volume([0x8d6cc9, 0x66479f, 0x412a70, 0x261645], center: point(-0.30, 0.03), radius: 0.95))
            // Sombra de la copa sobre el ala.
            layer.drawLayer { inner in
                inner.addFilter(.blur(radius: 0.03))
                inner.fill(Path(ellipseIn: CGRect(x: -0.36, y: -0.06, width: 0.80, height: 0.17)), with: .color(shade.opacity(0.75)))
            }
            for x in [-0.46, 0.44] as [CGFloat] {
                soft(layer, curve(point(x, -0.04), point(x * 1.08, 0.12), point(x * 1.08, 0.0), point(x * 1.12, 0.06)), shade.opacity(0.45), width: 0.03, blur: 0.016)
            }
            grain(layer, in: CGRect(x: -0.64, y: -0.07, width: 1.28, height: 0.24), count: 130, light: light.opacity(0.22), dark: shade.opacity(0.35), seed: 5)
        }
        // Luz en el filo delantero y costura.
        var edge = Path()
        edge.move(to: point(-0.625, 0.055))
        edge.addCurve(to: point(0.05, 0.158), control1: point(-0.52, 0.125), control2: point(-0.28, 0.158))
        edge.addCurve(to: point(0.625, 0.03), control1: point(0.32, 0.158), control2: point(0.54, 0.10))
        context.stroke(edge, with: .linearGradient(Gradient(colors: [light.opacity(0.95), light.opacity(0.35)]), startPoint: point(-0.6, 0), endPoint: point(0.6, 0)),
                       style: StrokeStyle(lineWidth: 0.012, lineCap: .round))
        context.stroke(edge.offsetBy(dx: 0, dy: -0.026), with: .color(light.opacity(0.45)), style: StrokeStyle(lineWidth: 0.007, lineCap: .round, dash: [0.024, 0.020]))

        // Copa.
        var crown = Path()
        crown.move(to: point(-0.34, 0.03))
        crown.addCurve(to: point(-0.15, -0.33), control1: point(-0.27, -0.08), control2: point(-0.21, -0.22))
        crown.addCurve(to: tip(0.05, -0.555), control1: point(-0.16, -0.44), control2: tip(-0.08, -0.54))
        crown.addCurve(to: tip(0.35, -0.44), control1: tip(0.17, -0.575), control2: tip(0.29, -0.54))
        crown.addCurve(to: point(0.16, -0.36), control1: tip(0.27, -0.475), control2: tip(0.17, -0.46))
        crown.addCurve(to: point(0.35, 0.03), control1: point(0.21, -0.22), control2: point(0.27, -0.08))
        crown.addQuadCurve(to: point(-0.34, 0.03), control: point(0, 0.135))
        crown.closeSubpath()
        context.drawLayer { layer in
            layer.clip(to: crown)
            layer.fill(crown, with: volume([0x9a78d8, 0x6d4bab, 0x432b75, 0x211240], center: point(-0.13, -0.18), radius: 0.52))
            // Arrugas del doblez, con su luz justo encima.
            for (start, end, c1, c2, width) in [
                (point(-0.18, -0.30), point(0.17, -0.35), point(-0.06, -0.22), point(0.08, -0.25), 0.040),
                (point(-0.14, -0.39), point(0.12, -0.42), point(-0.04, -0.33), point(0.06, -0.35), 0.032),
                (tip(-0.06, -0.49), tip(0.18, -0.47), tip(0.02, -0.43), tip(0.10, -0.43), 0.024),
                (point(-0.23, -0.17), point(0.02, -0.19), point(-0.14, -0.13), point(-0.06, -0.14), 0.026),
            ] as [(CGPoint, CGPoint, CGPoint, CGPoint, CGFloat)] {
                let fold = curve(start, end, c1, c2)
                soft(layer, fold, shade.opacity(0.7), width: width, blur: 0.012)
                soft(layer, fold.offsetBy(dx: -0.01, dy: 0.038), light.opacity(0.5), width: width * 0.45, blur: 0.010)
            }
            soft(layer, curve(point(-0.28, -0.05), point(-0.12, -0.34), point(-0.23, -0.12), point(-0.17, -0.24)), light.opacity(0.6), width: 0.025, blur: 0.016)
            soft(layer, curve(tip(-0.07, -0.51), tip(0.28, -0.50), tip(0.03, -0.555), tip(0.18, -0.56)), light.opacity(0.7), width: 0.018, blur: 0.010)
            grain(layer, in: CGRect(x: -0.35, y: -0.57, width: 0.72, height: 0.65), count: 170, light: light.opacity(0.22), dark: shade.opacity(0.35), seed: 9)
            drawPatch(layer)
            drawRibbon(layer)
        }
        drawBuckle(context)
    }

    /// Remiendo cosido en la copa.
    private static func drawPatch(_ context: GraphicsContext) {
        var layer = context
        layer.translateBy(x: 0.125, y: -0.155)
        layer.rotate(by: .degrees(14))
        let cloth = Path(roundedRect: CGRect(x: -0.05, y: -0.05, width: 0.10, height: 0.10), cornerRadius: 0.012)
        layer.fill(cloth, with: .linearGradient(Gradient(colors: [Color(hex: 0x6f9a3e), Color(hex: 0x3c5c22)]), startPoint: point(-0.05, -0.05), endPoint: point(0.05, 0.05)))
        for step in [-0.03, 0, 0.03] as [CGFloat] {
            for (from, to) in [(point(step, -0.062), point(step, -0.038)), (point(step, 0.038), point(step, 0.062)),
                               (point(-0.062, step), point(-0.038, step)), (point(0.038, step), point(0.062, step))] {
                var stitch = Path()
                stitch.move(to: from)
                stitch.addLine(to: to)
                layer.stroke(stitch, with: .color(Color(hex: 0xf1e3b8)), style: StrokeStyle(lineWidth: 0.009, lineCap: .round))
            }
        }
    }

    /// Cinta de raso naranja que rodea la base de la copa.
    private static func drawRibbon(_ context: GraphicsContext) {
        func arc(_ y: CGFloat) -> Path {
            var path = Path()
            path.move(to: point(-0.40, y))
            path.addQuadCurve(to: point(0.40, y), control: point(0, y + 0.115))
            return path
        }
        soft(context, arc(-0.085), Color(hex: 0x120a24, opacity: 0.7), width: 0.03, blur: 0.012)
        context.stroke(arc(-0.025), with: .linearGradient(Gradient(stops: [
            .init(color: Color(hex: 0xc2410c), location: 0), .init(color: Color(hex: 0xffa53d), location: 0.28), .init(color: Color(hex: 0xf97316), location: 0.5),
            .init(color: Color(hex: 0xd9540e), location: 0.72), .init(color: Color(hex: 0x7c2d0c), location: 1),
        ]), startPoint: point(-0.33, 0), endPoint: point(0.34, 0)), lineWidth: 0.11)
        context.stroke(arc(-0.073), with: .color(Color(hex: 0xffd199, opacity: 0.85)), lineWidth: 0.008)
        context.stroke(arc(0.025), with: .color(Color(hex: 0x7c2d0c, opacity: 0.8)), lineWidth: 0.010)
    }

    /// Hebilla dorada con bisel, pasador y brillo.
    private static func drawBuckle(_ context: GraphicsContext) {
        let frame = CGRect(x: -0.085, y: -0.045, width: 0.17, height: 0.15)
        let ring = Path(roundedRect: frame.insetBy(dx: 0.016, dy: 0.016), cornerRadius: 0.018)
        let gold = Gradient(colors: [Color(hex: 0xfff3b0), Color(hex: 0xf5c02c), Color(hex: 0xa8690a), Color(hex: 0xf0b429)])
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.6), radius: 0.012, y: 0.010))
            layer.stroke(ring, with: .linearGradient(gold, startPoint: frame.origin, endPoint: point(frame.maxX, frame.maxY)), lineWidth: 0.034)
            var pin = Path()
            pin.move(to: point(-0.065, 0.03))
            pin.addLine(to: point(0.02, 0.03))
            layer.stroke(pin, with: .linearGradient(gold, startPoint: point(-0.06, 0.01), endPoint: point(0.02, 0.05)), style: StrokeStyle(lineWidth: 0.022, lineCap: .round))
        }
        context.stroke(Path(roundedRect: frame.insetBy(dx: 0.004, dy: 0.004), cornerRadius: 0.026), with: .color(Color(hex: 0x7a4a05, opacity: 0.7)), lineWidth: 0.006)
        context.fill(circle(point(-0.062, -0.026), 0.011), with: .color(.white.opacity(0.95)))
    }
}

/// Gorro que balancea la punta cada vez que cambia `swings`.
/// `Equatable`: el dibujo es detallado y no se repite cuando el deck cambia por otra cosa.
struct SwingingHat: View, Equatable {
    let season: Season
    let size: CGFloat
    let swings: Int

    var body: some View {
        KeyframeAnimator(initialValue: 0.0, trigger: swings) { sway in
            SeasonHat(season: season, size: size, sway: sway)
        } keyframes: { _ in
            CubicKeyframe(-16, duration: 0.22)
            CubicKeyframe(11, duration: 0.30)
            CubicKeyframe(-7, duration: 0.30)
            CubicKeyframe(4, duration: 0.28)
            CubicKeyframe(0, duration: 0.28)
        }
    }
}
