// Gera Resources/AppIcon.icns: quadrado de canto contínuo escuro, um ponto terracota e um cursor de terminal.
// Uso: swift scripts/make-icon.swift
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
    NSColor(srgbRed: 0.11, green: 0.115, blue: 0.13, alpha: 1).setFill()
    shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    // Reflexo fino de luz no topo.
    NSColor(white: 1, alpha: 0.06).setStroke()
    shape.lineWidth = s * 0.004
    shape.stroke()
    // O ponto.
    let d = box.width * 0.34
    let dot = NSRect(x: box.midX - d / 2 - box.width * 0.07, y: box.midY - d / 2, width: d, height: d)
    NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1).setFill()
    NSBezierPath(ovalIn: dot).fill()
    // Cursor do terminal ao lado.
    let cw = box.width * 0.055, ch = d * 0.78
    let cursor = NSRect(x: dot.maxX + box.width * 0.07, y: box.midY - ch / 2, width: cw, height: ch)
    NSColor(white: 1, alpha: 0.85).setFill()
    NSBezierPath(roundedRect: cursor, xRadius: cw * 0.25, yRadius: cw * 0.25).fill()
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
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "OK: Resources/AppIcon.icns" : "iconutil falhou")
