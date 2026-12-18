// Gera Resources/AppIcon.icns e os ícones do site: quadrado escuro com o Saturno de pontos do app, em laranja.
// Uso (o desenho vem do código do app): cat Sources/Dot/DotSky.swift scripts/make-icon.swift | swift -
import AppKit

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // Grade de ícone do macOS: 824/1024 de área útil, centrada.
    let inset = s * 100 / 1024
    let box = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = box.width * 0.2237
    let shape = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = s * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.008)
    shadow.set()
    let background = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)
    background.setFill()
    shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    // Reflexo fino de luz no topo.
    NSColor(white: 1, alpha: 0.06).setStroke()
    shape.lineWidth = s * 0.004
    shape.stroke()
    let orange = NSColor(srgbRed: 0.93, green: 0.50, blue: 0.33, alpha: 1)
    let r = box.width * 0.228  // raio do planeta: o anel chega a 1,8 raio de cada lado
    if px <= 64 {
        // Pequeno demais para pontos: a mesma silhueta, cheia.
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.translateBy(x: box.midX, y: box.midY)
        ctx.rotate(by: -0.42)
        let big = r * 1.08, line = max(1.2, s * 0.045)
        let ring = CGRect(x: -big * 1.75, y: -big * 0.5, width: big * 3.5, height: big)
        func disc(_ radius: CGFloat, _ color: NSColor) {
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
        }
        func stroke(_ width: CGFloat, _ color: NSColor) {
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: ring)
        }
        if px >= 32 { stroke(line, orange) }  // em 16 px a volta de trás só borra
        disc(big + line * 0.6, background)
        disc(big, orange)
        // A metade da frente do anel passa por cima, com a folga escura.
        ctx.clip(to: CGRect(x: -s, y: -s, width: s * 2, height: s))
        stroke(line * 2.2, background)
        stroke(line, orange)
    } else {
        // O Saturno do fundo do app (`DotSky.saturn`), com o ponto crescendo conforme a luz.
        let radius = px <= 128 ? 7.0 : 10.5  // em pontos
        let cell = r / radius, reach = Int(radius * 2.1)
        orange.setFill()
        for row in -reach...reach {
            for column in -reach...reach {
                guard let light = DotSky.saturn(Double(column) / radius, Double(row) / radius, at: 3), light > 0 else { continue }
                let d = cell * min(0.92, 0.34 + 0.62 * light)
                NSBezierPath(ovalIn: NSRect(x: box.midX + CGFloat(column) * cell - d / 2, y: box.midY - CGFloat(row) * cell - d / 2, width: d, height: d)).fill()
            }
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let set = URL(fileURLWithPath: "build/AppIcon.iconset")
try? fm.removeItem(at: set)
try! fm.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try! render(1024).write(to: URL(fileURLWithPath: "build/icon-1024.png"))
try! render(256).write(to: URL(fileURLWithPath: "docs/icon.png"))
try! render(64).write(to: URL(fileURLWithPath: "docs/favicon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "OK: Resources/AppIcon.icns" : "iconutil falhou")
