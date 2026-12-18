import AppKit
import XCTest
@testable import Dot

final class DotSceneTests: XCTestCase {
    private func frame(_ scene: DotScene, _ t: Double, columns: Int = 90, rows: Int = 60) -> [Int] {
        (0..<rows).flatMap { r in (0..<columns).map { scene.level($0, r, columns: columns, rows: rows, at: t) } }
    }

    func testEachScreenHasItsOwnBackground() {
        let frames = DotScene.allCases.map { frame($0, 10) }
        XCTAssertEqual(Set(frames).count, frames.count)
        for (scene, levels) in zip(DotScene.allCases, frames) {
            let lit = levels.filter { $0 > 0 }.count
            XCTAssertGreaterThan(lit, 40, "\(scene) vazio")
            XCTAssertLessThan(Double(lit) / Double(levels.count), 0.6, "\(scene) cheio demais para ficar atrás de texto")
            XCTAssertTrue(levels.allSatisfy { (0...4).contains($0) })
            XCTAssertEqual(scene.level(45, 30, columns: 90, rows: 60, at: 10, calm: 0), 0, "\(scene): atrás do texto não acende")
        }
    }

    func testScenesMove() {
        for scene in DotScene.allCases { XCTAssertNotEqual(frame(scene, 10), frame(scene, 14), "\(scene)") }
    }

    /// Painel estreito e tela de altura mínima não podem quebrar a conta.
    func testTinySizes() {
        for scene in DotScene.allCases {
            for (c, r) in [(1, 1), (28, 3), (3, 90)] { _ = frame(scene, 3, columns: c, rows: r) }
        }
    }

    func testEveryIconInUseHasADotDrawing() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Dot").standardizedFileURL
        let pattern = try NSRegularExpression(pattern: #"symbol: "([a-z0-9.]+)""#)
        var seen = Set<String>()
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) { seen.insert(String(text[Range(m.range(at: 1), in: text)!])) }
        }
        XCTAssertGreaterThan(seen.count, 10)
        XCTAssertEqual(seen.filter { DotPattern.symbols[$0] == nil }, [])
        for (name, p) in DotPattern.symbols { XCTAssertEqual(Set(p.lines.map(\.count)).count, 1, "\(name): linhas de larguras diferentes") }
    }

    /// Com `DOT_RENDER=<pasta>`: cada fundo e a folha de ícones em PNG.
    func testRenderScenes() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        func save(_ v: NSView, _ name: String) throws {
            let rep = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
            v.cacheDisplay(in: v.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        let sizes: [(DotSkyView.Style, Int, Int, NSColor)] = [
            (.brain, 1400, 880, Theme.canvas), (.localhost, 480, 880, Theme.explorer), (.files, 260, 880, Theme.explorer),
            (.search, 1400, 880, NSColor(white: 0.04, alpha: 1)), (.sleep, 720, 480, Theme.background), (.preview, 480, 880, Theme.explorer)]
        for (style, w, h, color) in sizes {
            let holder = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            holder.wantsLayer = true
            holder.layer?.backgroundColor = color.cgColor
            let sky = DotSkyView(style: style)
            sky.frame = holder.bounds
            holder.addSubview(sky)
            let start = Date()
            for _ in 0..<20 { sky.time += 0.05; sky.display() }
            print("\(style) \(w)×\(h): \(String(format: "%.2f", Date().timeIntervalSince(start) / 20 * 1000)) ms por quadro")
            sky.time = 11.6
            try save(holder, "fundo-\(style)")
        }
        let sheet = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 150))
        sheet.wantsLayer = true
        sheet.layer?.backgroundColor = Theme.sidebar.cgColor
        for (i, name) in DotPattern.symbols.keys.sorted().enumerated() {
            for (k, side) in [CGFloat(12), 24].enumerated() {
                let v = NSImageView(image: .dots(name, side: side)!)
                v.contentTintColor = Theme.icon
                v.frame = NSRect(x: 10 + (i % 14) * 39, y: 110 - (i / 14) * 72 - k * 30, width: 28, height: 28)
                sheet.addSubview(v)
            }
        }
        try save(sheet, "icones")
    }
}
