import SwiftUI

/// Animación corta de temporada que ocurre una sola vez.
struct SeasonMoment: Equatable {
    enum Kind: Equatable {
        /// Un murciélago cruza el deck. `delay`: segundos de espera, para que pase primero por el otro deck.
        case bat(rightward: Bool, delay: Double)
        case confetti
    }

    let id = UUID()
    let kind: Kind
}

/// Ambiente de temporada en el fondo de un deck, detrás del texto y la onda: nieve, destellos con fuegos artificiales o niebla.
///
/// Lo anima Core Animation en su propio hilo, igual que el giro del disco: no carga la interfaz.
struct SeasonAmbience: NSViewRepresentable {
    let season: Season
    let dark: Bool
    var moment: SeasonMoment?

    func makeNSView(context: Context) -> SeasonAmbienceView {
        let view = SeasonAmbienceView()
        // Un momento anterior a esta vista ya pasó: no se repite.
        view.lastMoment = moment?.id
        return view
    }

    func updateNSView(_ view: SeasonAmbienceView, context: Context) {
        view.show(season, dark: dark)
        if let moment, moment.id != view.lastMoment {
            view.lastMoment = moment.id
            view.play(moment.kind)
        }
    }
}

final class SeasonAmbienceView: NSView {
    var lastMoment: UUID?
    private var season: Season?
    private var dark = true
    private var emitter: CAEmitterLayer?
    private var fog: [CALayer] = []
    private var fogWidth: CGFloat = 0
    private var visitTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 15
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    deinit { visitTimer?.invalidate() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleVisits(first: true)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ season: Season, dark: Bool) {
        guard season != self.season || dark != self.dark else { return }
        self.season = season
        self.dark = dark
        emitter?.removeFromSuperlayer()
        emitter = nil
        fog.forEach { $0.removeFromSuperlayer() }
        fog = []
        fogWidth = 0
        switch season {
        case .christmas: addSnow()
        case .newYear: addSparkles()
        case .halloween: addFog()
        }
        needsLayout = true
        scheduleVisits(first: true)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let emitter {
            emitter.frame = bounds
            // La nieve cae desde arriba; los destellos aparecen en cualquier parte.
            let falls = season == .christmas
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: falls ? bounds.maxY + 8 : bounds.midY)
            emitter.emitterSize = CGSize(width: bounds.width * (falls ? 1.1 : 1), height: falls ? 1 : bounds.height)
            // Misma densidad con cualquier ancho.
            emitter.birthRate = Float(bounds.width / 250)
        }
        layoutFog()
        CATransaction.commit()
    }

    // MARK: Nieve y destellos

    private func addSnow() { addEmitter(snowCells()) }
    private func addSparkles() { addEmitter([sparkleCell()]) }

    private func addEmitter(_ cells: [CAEmitterCell]) {
        let emitter = CAEmitterLayer()
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .surface
        emitter.emitterCells = cells
        // Empieza ya en marcha, no con el deck vacío.
        emitter.beginTime = CACurrentMediaTime()
        emitter.timeOffset = 30
        // Cada deck con su propio dibujo.
        emitter.seed = UInt32.random(in: 1...UInt32.max)
        layer?.addSublayer(emitter)
        self.emitter = emitter
    }

    /// Copos de tres dibujos distintos que giran despacio, y puntos pequeños que hacen de copos lejanos.
    private func snowCells() -> [CAEmitterCell] {
        let flakes = Self.snowflakes.map { image in
            let cell = snowCell(image, alpha: dark ? 0.32 : 0.50)
            cell.birthRate = 0.55
            cell.velocity = 19
            cell.velocityRange = 7
            cell.scale = 0.33
            cell.scaleRange = 0.13
            cell.spinRange = 0.9
            return cell
        }
        let far = snowCell(Self.softDot, alpha: dark ? 0.22 : 0.34)
        far.birthRate = 1.1
        far.velocity = 12
        far.velocityRange = 4
        far.scale = 0.26
        far.scaleRange = 0.08
        return flakes + [far]
    }

    private func snowCell(_ image: CGImage?, alpha: CGFloat) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = image
        cell.contentsScale = 2
        // Se dibujan mucho más pequeños que la imagen: así las ramas no se pierden.
        cell.minificationFilter = CALayerContentsFilter.trilinear.rawValue
        cell.color = color(dark ? 0xffffff : 0x7f9cc9, alpha)
        cell.alphaRange = 0.12
        cell.lifetime = 30
        // Hacia abajo, con algo de deriva.
        cell.emissionLongitude = -.pi / 2
        cell.emissionRange = .pi / 10
        return cell
    }

    private func sparkleCell() -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = Self.sparkle
        cell.contentsScale = 2
        cell.color = color(dark ? 0xfde68a : 0xd99a06, 0.7)
        cell.birthRate = 2.6
        cell.lifetime = 2.6
        // Crece mientras se apaga.
        cell.alphaSpeed = -0.26
        cell.scale = 0.06
        cell.scaleRange = 0.03
        cell.scaleSpeed = 0.18
        cell.spin = 0.2
        cell.spinRange = 0.4
        return cell
    }

    // MARK: Niebla

    private func addFog() {
        for _ in 0..<2 {
            let bank = CALayer()
            bank.contents = Self.fogImage(color(dark ? 0xa08fd0 : 0x6d5a99, dark ? 0.30 : 0.24))
            bank.contentsGravity = .resize
            layer?.addSublayer(bank)
            fog.append(bank)
        }
    }

    /// Dos bancos de niebla que van y vienen en sentidos opuestos a ras del borde inferior.
    private func layoutFog() {
        guard !fog.isEmpty else { return }
        let width = bounds.width
        for (index, bank) in fog.enumerated() {
            bank.bounds = CGRect(x: 0, y: 0, width: width * 1.6, height: bounds.height * (index == 0 ? 0.6 : 0.45))
            bank.position = CGPoint(x: width / 2, y: bounds.height * 0.08)
            guard width != fogWidth else { continue }
            let drift = CABasicAnimation(keyPath: "position.x")
            drift.fromValue = width * (index == 0 ? 0.25 : 0.75)
            drift.toValue = width * (index == 0 ? 0.75 : 0.25)
            drift.duration = index == 0 ? 17 : 23
            drift.autoreverses = true
            drift.repeatCount = .infinity
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            drift.isRemovedOnCompletion = false
            bank.add(drift, forKey: "drift")
        }
        fogWidth = width
    }

    // MARK: Visitas

    /// De vez en cuando pasan brujas en Halloween y estallan fuegos artificiales en Año Nuevo. Cada deck lleva su propio ritmo.
    private func scheduleVisits(first: Bool = false) {
        visitTimer?.invalidate()
        visitTimer = nil
        guard window != nil else { return }
        let wait: ClosedRange<Double>
        switch season {
        case .halloween: wait = first ? 3...10 : 15...40
        case .newYear: wait = first ? 1...3 : 3.5...8
        default: return
        }
        let timer = Timer(timeInterval: .random(in: wait), repeats: false) { [weak self] _ in
            guard let self else { return }
            // Con la ventana tapada o minimizada no hace falta dibujar nada.
            if self.window?.occlusionState.contains(.visible) == true {
                if self.season == .newYear { self.launchFireworks() } else { self.flyWitches() }
            }
            self.scheduleVisits()
        }
        // También mientras se arrastra o se abre un menú.
        RunLoop.main.add(timer, forMode: .common)
        visitTimer = timer
    }

    // MARK: Fuegos artificiales

    /// Colores de cada fuego: esfera de fuera y esfera del centro.
    private static let fireworksOnDark: [(UInt32, UInt32)] = [
        (0xfbbf24, 0xfff3c4), (0xf472b6, 0xfde68a), (0x22d3ee, 0xe0f7ff), (0xa78bfa, 0xf9a8d4), (0x4ade80, 0xfde68a), (0xfb7185, 0xffffff),
    ]
    private static let fireworksOnLight: [(UInt32, UInt32)] = [
        (0xd97706, 0xdc2626), (0xdb2777, 0xd97706), (0x0891b2, 0x4f46e5), (0x7c3aed, 0xdb2777), (0x16a34a, 0xd97706), (0xe11d48, 0x7c3aed),
    ]

    /// Uno solo, o dos o tres seguidos, repartidos a lo ancho del deck.
    func launchFireworks(count: Int = [1, 1, 2, 2, 3].randomElement()!) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let palette = (dark ? Self.fireworksOnDark : Self.fireworksOnLight).shuffled()
        var delay = 0.0
        // Cada uno en su franja, para que no se encimen.
        for (slot, colors) in zip([0.2, 0.5, 0.8].shuffled().prefix(count), palette) {
            let center = CGPoint(x: bounds.width * (slot + .random(in: -0.1...0.1)), y: bounds.height * .random(in: 0.55...0.75))
            launchFirework(at: center, radius: min(bounds.height * 0.5, 120) * .random(in: 0.75...1.1), outer: colors.0, inner: colors.1, delay: delay)
            delay += .random(in: 0.35...0.9)
        }
    }

    /// Un cohete sube desde el borde inferior y estalla en dos esferas de chispas que caen mientras se apagan.
    private func launchFirework(at center: CGPoint, radius: CGFloat, outer: UInt32, inner: UInt32, delay: Double) {
        let start = CACurrentMediaTime() + delay, climb = 0.95, burst = start + climb
        // Todo cuelga de una sola capa, que se quita entera al terminar.
        let firework = CALayer()
        firework.frame = bounds
        firework.opacity = dark ? 0.85 : 0.75

        CATransaction.begin()
        CATransaction.setCompletionBlock { firework.removeFromSuperlayer() }
        layer?.addSublayer(firework)

        // Sube cada vez más despacio y estalla antes de detenerse.
        let ground = CGPoint(x: center.x + .random(in: -24...24), y: -14)
        addSpark(to: firework, image: Self.streak(outer), begin: start, duration: climb, trail: 0.09, fade: [(0, 1), (0.9, 1), (1, 0)]) { time in
            let t = time / climb, climbed = 1.7 * t - 0.7 * t * t
            return CGPoint(x: ground.x + (center.x - ground.x) * t, y: ground.y + (center.y - ground.y) * climbed)
        }

        // Fogonazo.
        let flash = CALayer()
        flash.contents = Self.flash(inner)
        flash.bounds = CGRect(x: 0, y: 0, width: radius * 1.3, height: radius * 1.3)
        flash.position = center
        flash.opacity = 0
        let swell = CABasicAnimation(keyPath: "transform.scale")
        swell.fromValue = 0.2
        swell.toValue = 1
        let dim = CABasicAnimation(keyPath: "opacity")
        dim.fromValue = 0.8
        dim.toValue = 0
        flash.add(timed([swell, dim], begin: burst, duration: 0.45), forKey: "flash")
        firework.addSublayer(flash)

        for (hex, count, reach) in [(outer, 46, radius), (inner, 16, radius * 0.5)] as [(UInt32, Int, CGFloat)] {
            let image = Self.streak(hex), turn = Double.random(in: 0...(2 * .pi))
            for index in 0..<count {
                // Repartidas por una esfera vista de frente: unas salen de lado y otras hacia quien mira, que apenas se apartan del centro.
                let depth = 1 - 2 * (Double(index) + 0.5) / Double(count), angle = turn + Double(index) * 2.39996 + .random(in: -0.12...0.12)
                let distance = reach * (1 - depth * depth).squareRoot() * .random(in: 0.9...1.08)
                let glowing = Double.random(in: 0.35...0.6)
                addSpark(to: firework, image: image, begin: burst, duration: .random(in: 1.4...2.3), trail: 0.2, fade: [(0, 1), (glowing, 0.85), (1, 0)]) { time in
                    // Sale disparada, el aire la frena y el peso la va haciendo caer.
                    let drag = 2.8, spent = 1 - exp(-drag * time), fall = 0.55 * radius * (time - spent / drag)
                    return CGPoint(x: center.x + cos(angle) * distance * spent, y: center.y + sin(angle) * distance * spent - fall)
                }
            }
        }
        CATransaction.commit()
    }

    /// Chispa que sigue `position` (segundos desde que nace). La estela une dónde está con dónde estaba `trail` segundos antes:
    /// se alarga con la velocidad y, si la chispa casi se detiene, queda en un punto.
    private func addSpark(to parent: CALayer, image: CGImage?, begin: Double, duration: Double, trail: Double,
                          fade: [(time: Double, opacity: Double)], position: (Double) -> CGPoint) {
        let thickness: CGFloat = 3, steps = 24
        var times: [NSNumber] = [], places: [CGPoint] = [], lengths: [CGFloat] = [], angles: [CGFloat] = []
        for step in 0...steps {
            // Más muestras al principio, cuando cambia más rápido.
            let moment = pow(Double(step) / Double(steps), 1.5), time = moment * duration
            // Al nacer aún no hay estela: se toma el rumbo que va a llevar.
            let head = position(time), tail = position(max(0, time - trail)), ahead = position(0.01)
            let dx = step == 0 ? ahead.x - head.x : head.x - tail.x, dy = step == 0 ? ahead.y - head.y : head.y - tail.y
            var angle = atan2(dy, dx)
            // Por el lado corto, sin dar la vuelta entera.
            if let last = angles.last { angle = last + remainder(angle - last, 2 * .pi) }
            times.append(NSNumber(value: moment))
            places.append(head)
            lengths.append(step == 0 ? thickness : max(thickness, hypot(dx, dy)))
            angles.append(angle)
        }
        let spark = CALayer()
        spark.contents = image
        spark.bounds = CGRect(x: 0, y: 0, width: thickness, height: thickness)
        // La cabeza va delante y la estela detrás.
        spark.anchorPoint = CGPoint(x: 1, y: 0.5)
        // Fuera de su momento no se ve.
        spark.opacity = 0
        let animations = [("position", places), ("bounds.size.width", lengths), ("transform.rotation.z", angles)].map { (key: String, values: [Any]) in
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.keyTimes = times
            return animation
        }
        let glow = CAKeyframeAnimation(keyPath: "opacity")
        glow.values = fade.map(\.opacity)
        glow.keyTimes = fade.map { NSNumber(value: $0.time) }
        spark.add(timed(animations + [glow], begin: begin, duration: duration), forKey: "spark")
        parent.addSublayer(spark)
    }

    private func timed(_ animations: [CAAnimation], begin: Double, duration: Double) -> CAAnimationGroup {
        let group = CAAnimationGroup()
        group.animations = animations
        group.beginTime = begin
        group.duration = duration
        return group
    }

    // MARK: Brujas

    /// Casi siempre una sola; a veces un grupo de dos o tres, de distintos tamaños y en la misma dirección.
    func flyWitches(count: Int = [1, 1, 1, 2, 2, 3].randomElement()!) {
        guard bounds.width > 0 else { return }
        let rightward = Bool.random()
        var delay = 0.0
        // Cada una a su altura, para que no se encimen.
        for level in [0.42, 0.60, 0.78].shuffled().prefix(count) {
            flyWitch(width: .random(in: 40...100), level: level, rightward: rightward, delay: delay)
            delay += .random(in: 0.5...1.4)
        }
    }

    private func flyWitch(width: CGFloat, level: CGFloat, rightward: Bool, delay: Double) {
        // Cuanto más pequeña, más lejos: más tenue y más lenta.
        let nearness = (width - 40) / 60
        let height = width * 0.65
        let witch = CALayer()
        witch.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let figure = CALayer()
        figure.frame = witch.bounds
        figure.contents = Self.witch(dark: dark)
        figure.opacity = Float(0.40 + 0.30 * nearness)
        // Mira hacia donde vuela.
        if !rightward { figure.transform = CATransform3DMakeScale(-1, 1, 1) }
        witch.addSublayer(figure)

        let outside = width / 2 + 10
        let from = rightward ? -outside : bounds.width + outside, to = rightward ? bounds.width + outside : -outside
        let level = bounds.height * level, rise = bounds.height * .random(in: 0.04...0.09) * (Bool.random() ? 1 : -1)
        let route = CGMutablePath()
        witch.position = CGPoint(x: from, y: level)
        route.move(to: witch.position)
        route.addCurve(to: CGPoint(x: to, y: level + rise * 0.5),
                       control1: CGPoint(x: from + (to - from) * 0.33, y: level + rise * 2),
                       control2: CGPoint(x: from + (to - from) * 0.66, y: level - rise * 1.5))
        let duration = Double(abs(to - from) / (75 + 65 * nearness))
        let flight = CAKeyframeAnimation(keyPath: "position")
        flight.path = route
        flight.calculationMode = .paced
        flight.duration = duration
        flight.beginTime = CACurrentMediaTime() + delay

        // Cabeceo de la escoba.
        let rock = CABasicAnimation(keyPath: "transform.rotation.z")
        rock.fromValue = -0.07
        rock.toValue = 0.09
        rock.duration = 0.9
        rock.autoreverses = true
        rock.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        rock.repeatDuration = delay + duration

        CATransaction.begin()
        CATransaction.setCompletionBlock { witch.removeFromSuperlayer() }
        layer?.addSublayer(witch)
        witch.add(rock, forKey: "rock")
        witch.add(flight, forKey: "flight")
        CATransaction.commit()
    }

    // MARK: Momentos

    func play(_ kind: SeasonMoment.Kind) {
        guard bounds.width > 0 else { return }
        switch kind {
        case let .bat(rightward, delay): flyBat(rightward: rightward, delay: delay)
        case .confetti: throwConfetti()
        }
    }

    /// Segundos que tarda el murciélago en cruzar un deck.
    static let batCrossing = 1.5

    private func flyBat(rightward: Bool, delay: Double) {
        let bat = CALayer()
        bat.contents = Self.batImage(color(dark ? 0x9d86c9 : 0x43345f, 1))
        bat.bounds = CGRect(x: 0, y: 0, width: 48, height: 24)
        // Fuera de la vista antes y después del vuelo.
        let from: CGFloat = rightward ? -30 : bounds.width + 30, to: CGFloat = rightward ? bounds.width + 30 : -30
        bat.position = CGPoint(x: from, y: bounds.height * 0.7)

        let route = CGMutablePath()
        route.move(to: bat.position)
        route.addCurve(to: CGPoint(x: to, y: bounds.height * 0.7),
                       control1: CGPoint(x: from + (to - from) * 0.35, y: bounds.height * 1.05),
                       control2: CGPoint(x: from + (to - from) * 0.65, y: bounds.height * 0.35))
        let flight = CAKeyframeAnimation(keyPath: "position")
        flight.path = route
        flight.calculationMode = .paced
        flight.duration = Self.batCrossing
        flight.beginTime = CACurrentMediaTime() + delay

        let flap = CABasicAnimation(keyPath: "transform.scale.y")
        flap.fromValue = 1
        flap.toValue = 0.35
        flap.duration = 0.11
        flap.autoreverses = true
        flap.repeatDuration = delay + Self.batCrossing

        CATransaction.begin()
        CATransaction.setCompletionBlock { bat.removeFromSuperlayer() }
        layer?.addSublayer(bat)
        bat.add(flap, forKey: "flap")
        bat.add(flight, forKey: "flight")
        CATransaction.commit()
    }

    private func throwConfetti() {
        let burst = CAEmitterLayer()
        burst.frame = bounds
        burst.emitterShape = .rectangle
        burst.emitterMode = .surface
        burst.emitterPosition = CGPoint(x: bounds.midX, y: bounds.maxY + 8)
        burst.emitterSize = CGSize(width: bounds.width * 1.1, height: 1)
        burst.beginTime = CACurrentMediaTime()
        burst.emitterCells = ([0xfbbf24, 0xf472b6, 0x22d3ee, 0x8b5cf6, 0x4ade80] as [UInt32]).map { hex in
            let cell = CAEmitterCell()
            cell.contents = Self.paper
            cell.contentsScale = 2
            cell.color = color(hex, 0.9)
            cell.birthRate = Float(bounds.width / 60)
            cell.lifetime = 6
            cell.emissionLongitude = -.pi / 2
            cell.emissionRange = .pi / 5
            cell.velocity = 70
            cell.velocityRange = 35
            cell.yAcceleration = -18
            cell.spin = 2
            cell.spinRange = 5
            cell.scale = 0.8
            cell.scaleRange = 0.35
            return cell
        }
        layer?.addSublayer(burst)
        // Cae durante unos segundos; después se deja terminar lo que está en el aire.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { burst.birthRate = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 11) { burst.removeFromSuperlayer() }
    }

    // MARK: Dibujos

    private func color(_ hex: UInt32, _ alpha: CGFloat) -> CGColor { Self.color(hex, alpha) }

    private static func color(_ hex: UInt32, _ alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    private static func image(_ width: Int, _ height: Int, draw: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context)
        return context.makeImage()
    }

    private static func glow(_ context: CGContext, _ color: CGColor, at center: CGPoint, radius: CGFloat, solid: CGFloat = 0) {
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color, color.copy(alpha: 0)!] as CFArray, locations: [solid, 1])!
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    /// Estela de una chispa: blanca en la cabeza, a la derecha, y de su color hacia la cola.
    private static func streak(_ hex: UInt32) -> CGImage? {
        image(64, 12) { context in
            context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 2, width: 64, height: 8), cornerWidth: 4, cornerHeight: 4, transform: nil))
            context.clip()
            let colors = [color(hex, 0), color(hex, 0.9), color(hex, 1), color(0xffffff, 1)] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.6, 0.88, 1])!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 64, y: 0), options: [])
        }
    }

    private static func flash(_ hex: UInt32) -> CGImage? {
        image(64, 64) { glow($0, color(hex, 0.9), at: CGPoint(x: 32, y: 32), radius: 32) }
    }

    private static let softDot = image(32, 32) { glow($0, color(0xffffff, 1), at: CGPoint(x: 16, y: 16), radius: 16, solid: 0.35) }

    /// Cristales de seis brazos: con ramas, con ramas dobles y de estrella con placa central.
    private static let snowflakes = (0..<3).map { snowflake($0) }

    private static func snowflake(_ kind: Int) -> CGImage? {
        image(80, 80) { context in
            context.setStrokeColor(color(0xffffff, 1))
            context.setLineCap(.round)
            context.translateBy(x: 40, y: 40)
            // Distancia al centro y largo de cada par de ramas.
            let branches: [(CGFloat, CGFloat)] = [[(20, 13)], [(13, 9), (24, 10)], [(25, 9)]][kind]
            for _ in 0..<6 {
                context.setLineWidth(5)
                context.move(to: .zero)
                context.addLine(to: CGPoint(x: 0, y: 36))
                context.strokePath()
                context.setLineWidth(4)
                for (start, length) in branches {
                    for side in [-1.0, 1.0] as [CGFloat] {
                        context.move(to: CGPoint(x: 0, y: start))
                        context.addLine(to: CGPoint(x: side * length * 0.8, y: start + length * 0.65))
                    }
                }
                if kind == 2 {
                    context.move(to: CGPoint(x: 0, y: 14))
                    context.addLine(to: CGPoint(x: 14 * sin(CGFloat.pi / 3), y: 14 * cos(CGFloat.pi / 3)))
                }
                context.strokePath()
                context.rotate(by: .pi / 3)
            }
        }
    }

    private static let sparkle = image(64, 64) { context in
        context.setFillColor(color(0xffffff, 1))
        // Estrella de cuatro puntas.
        context.move(to: CGPoint(x: 32, y: 64))
        for (end, control) in [((64, 32), (35, 35)), ((32, 0), (35, 29)), ((0, 32), (29, 29)), ((32, 64), (29, 35))] {
            context.addQuadCurve(to: CGPoint(x: end.0, y: end.1), control: CGPoint(x: control.0, y: control.1))
        }
        context.fillPath()
    }

    private static let paper = image(16, 9) { context in
        context.setFillColor(color(0xffffff, 1))
        context.fill(CGRect(x: 1, y: 1, width: 14, height: 7))
    }

    private static func fogImage(_ color: CGColor) -> CGImage? {
        image(800, 160) { context in
            for (x, y, radius) in [(110, 60, 60), (230, 75, 75), (350, 60, 60), (460, 78, 78), (580, 62, 62), (690, 72, 72)] as [(CGFloat, CGFloat, CGFloat)] {
                context.saveGState()
                // Más anchas que altas.
                context.translateBy(x: x, y: y)
                context.scaleBy(x: 1.5, y: 1)
                glow(context, color, at: .zero, radius: radius)
                context.restoreGState()
            }
        }
    }

    private static let witchOnDark = witchImage(color(0xa790d6, 1))
    private static let witchOnLight = witchImage(color(0x2b1d45, 1))
    private static func witch(dark: Bool) -> CGImage? { dark ? witchOnDark : witchOnLight }

    /// Silueta de una bruja en su escoba, mirando a la derecha.
    private static func witchImage(_ color: CGColor) -> CGImage? {
        image(400, 260) { context in
            // Coordenadas con el origen arriba a la izquierda.
            context.translateBy(x: 0, y: 260)
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(color)
            context.setStrokeColor(color)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            func fill(_ build: (CGMutablePath) -> Void) {
                let path = CGMutablePath()
                build(path)
                path.closeSubpath()
                context.addPath(path)
                context.fillPath()
            }
            func stroke(_ points: [CGPoint], _ width: CGFloat) {
                context.setLineWidth(width)
                context.addLines(between: points)
                context.strokePath()
            }

            // Escoba: palo y ramas.
            stroke([at(96, 190), at(388, 150)], 7)
            fill { path in
                path.move(to: at(118, 179))
                path.addQuadCurve(to: at(10, 170), control: at(62, 164))
                for (x, y) in [(34, 182), (0, 190), (30, 197), (4, 213), (40, 211), (26, 226)] as [(CGFloat, CGFloat)] { path.addLine(to: at(x, y)) }
                path.addQuadCurve(to: at(120, 195), control: at(84, 216))
            }
            // Capa al viento, con el borde rasgado, y torso inclinado hacia delante.
            fill { path in
                path.move(to: at(240, 88))
                path.addCurve(to: at(104, 112), control1: at(205, 92), control2: at(150, 84))
                for (x, y) in [(130, 126), (92, 142), (134, 148), (112, 168), (160, 166)] as [(CGFloat, CGFloat)] { path.addLine(to: at(x, y)) }
                path.addQuadCurve(to: at(204, 180), control: at(180, 180))
                path.addLine(to: at(262, 172))
                path.addCurve(to: at(262, 92), control1: at(256, 146), control2: at(272, 112))
            }
            // Falda, pierna y zapato de punta.
            fill { path in
                path.move(to: at(204, 168))
                path.addLine(to: at(262, 160))
                path.addQuadCurve(to: at(286, 202), control: at(290, 172))
                path.addLine(to: at(272, 197))
                path.addLine(to: at(262, 209))
                path.addLine(to: at(250, 199))
                path.addQuadCurve(to: at(204, 180), control: at(236, 184))
            }
            stroke([at(268, 196), at(258, 228)], 8)
            fill { path in
                path.move(to: at(252, 223))
                path.addQuadCurve(to: at(298, 220), control: at(280, 232))
                path.addQuadCurve(to: at(268, 241), control: at(292, 240))
                path.addLine(to: at(251, 239))
            }
            // Brazo hasta el palo.
            stroke([at(254, 108), at(284, 142), at(322, 157)], 12)
            // Pelo al viento.
            fill { path in
                path.move(to: at(246, 58))
                path.addQuadCurve(to: at(184, 78), control: at(212, 58))
                for (x, y) in [(204, 80), (188, 94), (212, 90), (204, 106)] as [(CGFloat, CGFloat)] { path.addLine(to: at(x, y)) }
                path.addLine(to: at(252, 94))
            }
            // Cara de perfil: nariz ganchuda y barbilla.
            fill { path in
                path.move(to: at(240, 54))
                path.addLine(to: at(272, 54))
                path.addQuadCurve(to: at(296, 80), control: at(290, 62))
                path.addQuadCurve(to: at(275, 78), control: at(284, 74))
                path.addLine(to: at(272, 85))
                path.addQuadCurve(to: at(286, 98), control: at(280, 88))
                path.addQuadCurve(to: at(256, 100), control: at(270, 104))
                path.addLine(to: at(238, 90))
            }
            // Sombrero: ala y copa con la punta doblada hacia atrás.
            context.saveGState()
            context.translateBy(x: 254, y: 54)
            context.rotate(by: 0.10)
            context.fillEllipse(in: CGRect(x: -52, y: -7, width: 104, height: 14))
            context.restoreGState()
            fill { path in
                path.move(to: at(224, 53))
                path.addCurve(to: at(178, 14), control1: at(226, 32), control2: at(210, 18))
                path.addCurve(to: at(282, 57), control1: at(228, -6), control2: at(268, 18))
            }
        }
    }

    private static func batImage(_ color: CGColor) -> CGImage? {
        image(192, 96) { context in
            context.setFillColor(color)
            for side in [-1.0, 1.0] as [CGFloat] {
                func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 96 + x * side, y: y) }
                // Media silueta: oreja, ala con dos picos y cuerpo.
                context.move(to: at(0, 66))
                context.addLine(to: at(5, 66))
                context.addLine(to: at(11, 80))
                context.addLine(to: at(14, 58))
                context.addQuadCurve(to: at(50, 86), control: at(30, 58))
                context.addQuadCurve(to: at(92, 44), control: at(80, 80))
                context.addQuadCurve(to: at(62, 34), control: at(74, 50))
                context.addQuadCurve(to: at(34, 26), control: at(46, 46))
                context.addQuadCurve(to: at(0, 10), control: at(12, 34))
                context.closePath()
            }
            context.fillPath()
        }
    }
}
