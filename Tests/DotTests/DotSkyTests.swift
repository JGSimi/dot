import AppKit
import XCTest
@testable import Dot

final class DotSkyTests: XCTestCase {
    func testTextAreaStaysEmpty() {
        var sky = DotSky(columns: 140, rows: 90)
        sky.quiet = CGRect(x: 50, y: 30, width: 40, height: 30)
        for t in stride(from: 0.0, to: 40, by: 2.5) {
            for row in 30...60 { for column in 50...90 { XCTAssertEqual(sky.level(column, row, at: t), 0) } }
        }
    }

    func testSkyMovesAndStaysSparse() {
        let sky = DotSky(columns: 140, rows: 90)
        let frames = [0.5, 6.0].map { t in (0..<90).flatMap { r in (0..<140).map { sky.level($0, r, at: t) } } }
        XCTAssertNotEqual(frames[0], frames[1])
        for f in frames {
            let lit = f.filter { $0 > 0 }.count
            XCTAssertGreaterThan(lit, 300)
            XCTAssertLessThan(lit, 140 * 90 / 4, "fundo cheio demais disputa com o texto")
            XCTAssertTrue(f.allSatisfy { (0...4).contains($0) })
        }
    }

    /// A cor do Dot fica só no Saturno, no canto de baixo à direita; a lua e as estrelas são cinza.
    func testOnlySaturnHasColor() {
        let sky = DotSky(columns: 140, rows: 90)
        let colored = (0..<90).flatMap { r in (0..<140).filter { sky.isPlanet($0, r) }.map { ($0, r) } }
        XCTAssertGreaterThan(colored.count, 200)
        XCTAssertTrue(colored.allSatisfy { $0.0 > 70 && $0.1 > 45 })
    }

    func testMeteorOnlyWhileMouseMoves() {
        var trail = MeteorTrail()
        trail.follow(CGPoint(x: 10, y: 10))
        trail.follow(CGPoint(x: 10.5, y: 10.3))
        XCTAssertTrue(trail.isEmpty, "chegar ou tremer no lugar não acende nada")
        for x in stride(from: 11.0, through: 40, by: 1) { trail.follow(CGPoint(x: x, y: 10)); trail.step(1.0 / 60) }
        XCTAssertEqual(trail.level(.init(column: 39, row: 10)), 4, "a cabeça vai no mouse")
        XCTAssertGreaterThan(trail.heat[.init(column: 39, row: 10)]!, trail.heat[.init(column: 20, row: 10)]!, "a cauda esfria")
        trail.step(MeteorTrail.life)
        XCTAssertTrue(trail.isEmpty, "mouse parado: some")
    }

    func testMeteorDoesNotCrossJumps() {
        var trail = MeteorTrail()
        trail.follow(CGPoint(x: 5, y: 5))
        trail.follow(CGPoint(x: 120, y: 60))
        XCTAssertTrue(trail.isEmpty)
        trail.lift()
        trail.follow(CGPoint(x: 100, y: 60))
        XCTAssertTrue(trail.isEmpty, "depois de passar por um cartão, o risco recomeça")
    }

    func testUsageBarEnds() {
        XCTAssertEqual(UsageBar.lit(percent: 0, columns: 50), 0)
        XCTAssertEqual(UsageBar.lit(percent: 0.4, columns: 50), 1)
        XCTAssertEqual(UsageBar.lit(percent: 99.6, columns: 50), 49)
        XCTAssertEqual(UsageBar.lit(percent: 100, columns: 50), 50)
    }

    /// Com `DOT_RENDER=<pasta>`: quadros da tela vazia e o painel de barras em PNG, para ver sem abrir o app.
    func testRenderFrames() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        func save(_ v: NSView, _ name: String) throws {
            let rep = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
            v.cacheDisplay(in: v.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        for (w, h) in [(1400, 880), (760, 560), (520, 380)] {
            let v = EmptyStateView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            v.setRecent(URL(fileURLWithPath: NSTemporaryDirectory()))
            v.layoutSubtreeIfNeeded()
            let sky = try XCTUnwrap(v.subviews.compactMap { $0 as? DotSkyView }.first)
            if w == 1400 {
                let start = Date()
                for _ in 0..<20 { sky.time += 0.01; sky.display(); try save(v, "perf") }
                print("ms por quadro (com PNG):", Date().timeIntervalSince(start) / 20 * 1000)
            }
            sky.time = 11.6
            try save(v, "vazio-\(w)")
            if w == 1400 {
                for i in 0..<144 { sky.time = 8 + Double(i) / 12; try save(v, String(format: "f%03d", i)) }
            }
        }
        // O meteoro do mouse, num caminho com curva: 2 s em 30 quadros por segundo, com meio segundo parado no fim.
        for style in [DotSkyView.Style.empty, .canvas] {
            let sky = DotSkyView(style: style)
            sky.frame = NSRect(x: 0, y: 0, width: 1100, height: 720)
            let holder = NSView(frame: sky.frame)
            holder.wantsLayer = true
            holder.layer?.backgroundColor = (style == .empty ? Theme.background : Theme.canvas).cgColor
            holder.addSubview(sky)
            for i in 0..<90 {
                let t = min(2.2, Double(i) / 30)
                for k in 0..<3 {
                    let u = min(2.2, t + Double(k) / 90)
                    sky.followMouse(NSPoint(x: 120 + 400 * u, y: 330 + 190 * sin(u * 2.6)))
                }
                sky.advanceTrail(by: 1.0 / 30)
                sky.time = 8 + Double(i) / 30
                try save(holder, String(format: "m-\(style)-%03d", i))
            }
        }
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 130))
        box.wantsLayer = true
        box.layer?.backgroundColor = Theme.sidebar.cgColor
        for (i, p) in [4.0, 38, 72, 100].enumerated() {
            let b = UsageBar(percent: p, color: UsageColors.level(p, base: Theme.caret))
            b.frame = NSRect(x: 16, y: 14 + i * 28, width: 268, height: 13)
            box.addSubview(b)
        }
        try save(box, "barras")
    }
}
