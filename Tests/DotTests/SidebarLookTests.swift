import AppKit
import XCTest
@testable import Dot

final class SidebarLookTests: XCTestCase {
    func testLettersFitTheirPanelAndIgnoreAccents() {
        let names = "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init)
        let patterns = names.map { DotPattern.letter(for: $0) }
        for (n, p) in zip(names, patterns) {
            XCTAssertEqual([p.columns, p.rows], [5, 7], n)
            XCTAssertTrue(p.lines.allSatisfy { $0.count == 5 }, n)
        }
        for i in patterns.indices { for j in patterns.indices where j > i { XCTAssertNotEqual(patterns[i], patterns[j], names[i] + names[j]) } }
        XCTAssertEqual(DotPattern.letter(for: "Época"), DotPattern.letter(for: "e"))
        XCTAssertEqual(DotPattern.letter(for: ".dot"), DotPattern.letter(for: "d"))
        XCTAssertEqual(DotPattern.letter(for: "漢"), .planet)
        for icon in [DotPattern.search, .plus, .globe, .brain, .folder, .download] {
            XCTAssertEqual(icon.lines.map(\.count), Array(repeating: 9, count: 9))
        }
    }

    @MainActor func testUpdateButtonOnlyShowsWithNewVersion() {
        _ = NSApplication.shared
        let b = UpdateButton(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        XCTAssertTrue(b.isHidden)
        var clicks = 0
        b.action = { clicks += 1 }
        b.version = "1.2.3"
        XCTAssertFalse(b.isHidden)
        XCTAssertEqual(b.accessibilityLabel(), "Atualizar para o Dot 1.2.3")
        XCTAssertTrue(b.accessibilityPerformPress())
        XCTAssertEqual(clicks, 1)
        b.version = nil
        XCTAssertTrue(b.isHidden)
    }

    @MainActor private func dot(_ name: String, sessions n: Int) -> Dot {
        let d = Dot(directory: name == "Global" ? Dot.home : URL(fileURLWithPath: "/tmp/\(name)"))
        for i in 0..<n { d.sessions.append(Session(directory: d.directory, handle: "\(name)-\(i + 1)", tool: .claude)) }
        d.current = d.sessions.first
        return d
    }

    /// Com `DOT_RENDER=<pasta>`: a lateral ampliada 4×, normal e com ⌘ segurado, e o uso do plano.
    @MainActor func testRenderSidebar() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        _ = NSApplication.shared
        func save(_ v: NSView, _ name: String, scale: Int) throws {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width) * scale, pixelsHigh: Int(v.bounds.height) * scale,
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = v.bounds.size
            v.cacheDisplay(in: v.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        let dots = [dot("dot", sessions: 1), dot("mira", sessions: 2), dot("Roblox", sessions: 1), dot("will", sessions: 3),
                    dot("fisgo", sessions: 4), dot("escritura", sessions: 6), dot("Global", sessions: 1), dot("loja", sessions: 1)]
        dots[4].sessions[2].setActivity(.attention)
        dots[7].sessions[0].setActivity(.attention)
        let stage = FlippedView(frame: NSRect(x: 0, y: 0, width: 260, height: 720))
        stage.wantsLayer = true
        stage.layer?.backgroundColor = Theme.canvas.cgColor
        for (i, held) in [false, true].enumerated() {
            let s = SidebarView(frame: NSRect(x: CGFloat(i) * 70, y: 0, width: SidebarView.width, height: 720))
            stage.addSubview(s)
            s.reload(dots: dots, current: dots[held ? 4 : 0])
            s.commandHeld = held
            s.brainOn = held
        }
        for (i, p) in [4.0, 38, 72, 96].enumerated() {
            let t = UsageTile(frame: NSRect(x: 150, y: 20 + i * 44, width: 32, height: 32))
            t.update(UsageReport(id: "x", name: "Claude Code", short: "Claude", color: Theme.caret,
                                 windows: [UsageWindow(label: "Semana", percent: p, resetsAt: nil)], asOf: Date()))
            stage.addSubview(t)
        }
        let update = UpdateButton(frame: NSRect(x: 200, y: 20, width: 32, height: 32))
        update.version = "1.2.3"
        stage.addSubview(update)
        stage.layoutSubtreeIfNeeded()
        try save(stage, "lateral", scale: 4)
        try save(stage, "lateral-2x", scale: 2)
        try save(stage, "lateral-1x", scale: 1)
        // L e casa: não são iguais de cabeça para baixo.
        for (name, d) in [("hud-l", dots[7]), ("hud-casa", dots[6])] {
            let hud = SwitchHUD(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
            hud.flash(dot: d, session: d.sessions[0])
            hud.alphaValue = 1
            let dark = NSView(frame: hud.frame)
            dark.wantsLayer = true
            dark.layer?.backgroundColor = Theme.sidebar.cgColor
            dark.addSubview(hud)
            try save(dark, name, scale: 2)
        }
    }

    /// Com `DOT_RENDER`: a onda cresce os pontos na tela e volta ao repouso. Precisa de uma janela visível.
    @MainActor func testRippleGrowsAndSettles() throws {
        guard ProcessInfo.processInfo.environment["DOT_RENDER"] != nil else { throw XCTSkip("sem DOT_RENDER") }
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduzir movimento ligado")
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 32, height: 32), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        view.wantsLayer = true
        window.contentView = view
        let icon = DotMatrixLayer()
        icon.pitch = 2.1
        icon.show(.globe)
        icon.frame = view.bounds
        view.layer?.addSublayer(icon)
        window.orderFrontRegardless()
        defer { window.close() }
        view.layoutSubtreeIfNeeded(); icon.layoutIfNeeded(); CATransaction.flush()
        icon.ripple()
        CATransaction.flush()
        func largest() -> CGFloat { (icon.sublayers ?? []).map { ($0.presentation() ?? $0).transform.m11 }.max() ?? 1 }
        var peak: CGFloat = 1
        let end = Date().addingTimeInterval(0.5)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)); peak = max(peak, largest()) }
        XCTAssertGreaterThan(peak, 1.2)
        XCTAssertEqual(largest(), 1, accuracy: 0.001)
    }
}
