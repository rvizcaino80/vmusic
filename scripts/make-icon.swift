// Genera el icono de la app (1024 px). Uso: swift scripts/make-icon.swift salida.png
import AppKit

let S: CGFloat = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: stops)!
}

// Base: cuadrado redondeado con el margen estándar de macOS.
let box = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: box, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
ctx.addPath(shape); ctx.setFillColor(rgb(0xfb923c)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape); ctx.clip()
// Fondo luminoso: degradado diagonal ámbar → naranja → rosa, para que el vinilo negro contraste.
ctx.drawLinearGradient(gradient([rgb(0xfde047), rgb(0xfb923c), rgb(0xf43f5e)], [0, 0.5, 1]),
                       start: CGPoint(x: 100, y: 924), end: CGPoint(x: 924, y: 100), options: [])
// Luz suave arriba a la izquierda.
ctx.drawRadialGradient(gradient([CGColor(gray: 1, alpha: 0.35), CGColor(gray: 1, alpha: 0)], [0, 1]),
                       startCenter: CGPoint(x: 300, y: 800), startRadius: 0, endCenter: CGPoint(x: 300, y: 800), endRadius: 560, options: [])

// Onda de audio detrás del disco: barras con degradado ámbar → rosa.
let bars = 27
let step = box.width / CGFloat(bars)
for i in 0..<bars {
    let t = CGFloat(i) / CGFloat(bars - 1)
    let envelope = 0.35 + 0.65 * abs(sin(t * .pi * 3.2 + 0.6)) * (0.55 + 0.45 * sin(t * .pi))
    let h = 90 + 420 * envelope
    let rect = CGRect(x: box.minX + CGFloat(i) * step + step * 0.22, y: 512 - h / 2, width: step * 0.56, height: h)
    // Barras blancas translúcidas sobre el fondo de color.
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.82))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: rect.width / 2, cornerHeight: rect.width / 2, transform: nil))
    ctx.fillPath()
}

// Disco de vinilo.
let c = CGPoint(x: 512, y: 512)
let R: CGFloat = 292
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: CGColor(gray: 0, alpha: 0.7))
ctx.setFillColor(rgb(0x0b0b0d))
ctx.fillEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2))
ctx.restoreGState()
// Surcos.
var groove: CGFloat = 132
while groove < R - 10 {
    ctx.setStrokeColor(CGColor(gray: 1, alpha: Int(groove) % 3 == 0 ? 0.10 : 0.05))
    ctx.setLineWidth(1.6)
    ctx.strokeEllipse(in: CGRect(x: c.x - groove, y: c.y - groove, width: groove * 2, height: groove * 2))
    groove += 9
}
// Brillos del vinilo (dos cuñas opuestas).
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2)); ctx.clip()
for angle in [CGFloat.pi * 0.28, CGFloat.pi * 1.28] {
    ctx.saveGState()
    ctx.move(to: c)
    ctx.addArc(center: c, radius: R, startAngle: angle - 0.22, endAngle: angle + 0.22, clockwise: false)
    ctx.closePath(); ctx.clip()
    ctx.drawRadialGradient(gradient([CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 0.20)], [0.3, 1]),
                           startCenter: c, startRadius: 0, endCenter: c, endRadius: R, options: [])
    ctx.restoreGState()
}
ctx.restoreGState()
// Borde del disco.
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.16)); ctx.setLineWidth(3)
ctx.strokeEllipse(in: CGRect(x: c.x - R + 1.5, y: c.y - R + 1.5, width: R * 2 - 3, height: R * 2 - 3))

// Etiqueta central con degradado ámbar → rosa.
let L: CGFloat = 118
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: c.x - L, y: c.y - L, width: L * 2, height: L * 2)); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0xfbbf24), rgb(0xf97316), rgb(0xf43f5e)], [0, 0.5, 1]),
                       start: CGPoint(x: c.x - L, y: c.y + L), end: CGPoint(x: c.x + L, y: c.y - L), options: [])
ctx.restoreGState()
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35)); ctx.setLineWidth(3)
ctx.strokeEllipse(in: CGRect(x: c.x - L, y: c.y - L, width: L * 2, height: L * 2))
// Agujero.
ctx.setFillColor(rgb(0x140a10))
ctx.fillEllipse(in: CGRect(x: c.x - 20, y: c.y - 20, width: 40, height: 40))
ctx.restoreGState()

// Filo superior de la base.
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
ctx.addPath(CGPath(roundedRect: box.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.30)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
