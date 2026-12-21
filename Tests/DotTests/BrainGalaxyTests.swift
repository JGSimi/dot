import AppKit
import simd
import XCTest
@testable import Dot

final class BrainGalaxyTests: XCTestCase {
    private let white = SIMD3<Float>(1, 1, 1)
    private let focal = 1150.0

    private func sample(_ notes: [(String, String)] = [("README.md", ""), ("p/a.md", "p"), ("p/b.md", "p"), ("p/c.md", "p"), ("p/d.md", "p"), ("d/e.md", "d"), ("d/f.md", "d")],
                        links: [(String, String)] = [("p/a.md", "d/e.md"), ("p/a.md", "p/b.md"), ("README.md", "p/a.md")],
                        after old: BrainGalaxy = BrainGalaxy(), at t: Double = 0) -> BrainGalaxy {
        BrainGalaxy(stars: [("", white), ("p", white), ("d", white), ("vazia", white)], notes: notes.map { ($0.0, $0.1) }, links: links, after: old, at: t)
    }

    private func camera(_ g: BrainGalaxy, _ size: CGSize, yaw: Double = 0.5) -> GalaxyLens {
        GalaxyLens(GalaxyCamera(yaw: yaw, pitch: 0.7).fitting(g.stars.map { ($0.center, $0.reach) }, in: size, focal: focal),
                   center: CGPoint(x: size.width / 2, y: size.height / 2), focal: focal)
    }

    private func draw(_ g: BrainGalaxy, _ size: CGSize = CGSize(width: 900, height: 600), yaw: Double = 0.5, at t: Double = 10) -> GalaxyFrame {
        let f = GalaxyFrame()
        f.render(g, lens: camera(g, size, yaw: yaw), size: size, at: t)
        return f
    }

    func testSameInputSameFrameAndItMoves() {
        let g = sample()
        let a = draw(g), b = draw(g)
        XCTAssertEqual(a.levels, b.levels)
        XCTAssertTrue(a.levels.allSatisfy { $0 <= 4 })
        XCTAssertGreaterThan(a.levels.filter { $0 > 0 }.count, 500)
        XCTAssertNotEqual(a.levels, draw(g, at: 14).levels)
        XCTAssertNotEqual(a.levels, draw(g, yaw: 1.2).levels)
    }

    /// A mesma nota cai sempre no mesmo lugar, e uma nota nova não tira as outras da órbita.
    func testNotesKeepTheirPlace() {
        let g = sample(), again = sample()
        XCTAssertEqual(g.planets.map(\.slot), again.planets.map(\.slot))
        let more = sample([("README.md", ""), ("p/nova.md", "p"), ("p/a.md", "p"), ("p/b.md", "p"), ("p/c.md", "p"), ("p/d.md", "p"), ("d/e.md", "d"), ("d/f.md", "d")],
                          after: g, at: 5)
        for p in g.planets { XCTAssertEqual(more.planets.first { $0.id == p.id }?.slot, p.slot, p.id) }
        XCTAssertEqual(more.planets.first { $0.id == "p/nova.md" }?.birth, 5)
        XCTAssertEqual(g.planets.first?.birth, -.infinity)
    }

    /// Nenhuma nota encosta em outra do mesmo sistema, nem na estrela, em nenhum momento.
    func testPlanetsNeverTouch() {
        let g = sample((0..<40).map { ("p/\($0).md", "p") }, links: (1..<12).map { ("p/0.md", "p/\($0).md") })
        for t in stride(from: 0.0, to: 4000, by: 37) {
            let at = g.planets.indices.map { g.position($0, at: t) }
            for i in at.indices {
                XCTAssertGreaterThan(length(at[i] - g.stars[1].center), g.stars[1].radius + g.planets[i].radius)
                for j in at.indices where j > i { XCTAssertGreaterThan(length(at[i] - at[j]), (g.planets[i].radius + g.planets[j].radius) * 0.95, "\(i) e \(j)") }
            }
        }
    }

    func testSystemsDoNotOverlapAndFit() {
        let many = BrainGalaxy(stars: [("", white)] + (0..<9).map { ("s\($0)", white) }, notes: [("README.md", "")] + (0..<60).map { ("s\($0 % 7)/\($0).md", "s\($0 % 7)") }, links: [])
        // Universo grande: 48 estrelas de tamanhos diferentes, de vazias a cheias, em mais de um anel.
        let vast = BrainGalaxy(stars: [("", white)] + (0..<48).map { ("e\($0)", white) },
                               notes: (0..<600).map { n -> (String, String) in let s = (n * n) % 48; return ("e\(s)/\(n).md", "e\(s)") }, links: [])
        let core = vast.stars[0].reach
        XCTAssertGreaterThan(Set(vast.stars.dropFirst().map { (length(SIMD2($0.center.x, $0.center.z)) / 50).rounded() }).count, 2)
        XCTAssertLessThan(vast.radius, 4000)
        XCTAssertGreaterThan(core, 0)
        for g in [sample(), many, vast] {
            for i in g.stars.indices { for j in g.stars.indices where j > i {
                XCTAssertGreaterThan(length(g.stars[i].center - g.stars[j].center), g.stars[i].reach + g.stars[j].reach)
            } }
            for size in [CGSize(width: 1200, height: 760), CGSize(width: 420, height: 800)] {
                let l = camera(g, size)
                for s in g.stars {
                    let p = l.project(s.center)!, r = s.reach * focal / p.z
                    XCTAssertGreaterThan(p.x - r, -3); XCTAssertLessThan(p.x + r, size.width + 3)
                    XCTAssertGreaterThan(p.y - r, -3); XCTAssertLessThan(p.y + r, size.height + 3)
                }
            }
        }
    }

    func testFrontHidesBack() {
        let g = BrainGalaxy(stars: [("p", white)], notes: [("p/a.md", "p")], links: [])
        // Câmera na linha da nota com a estrela, com a nota na frente.
        let at = g.position(0, at: 0), size = CGSize(width: 600, height: 600)
        let cam = GalaxyCamera(target: at, yaw: atan2(at.x, at.z), pitch: asin(at.y / length(at)), distance: 200)
        let lens = GalaxyLens(cam, center: CGPoint(x: 300, y: 300), focal: focal), f = GalaxyFrame()
        f.render(g, lens: lens, size: size, at: 0)
        let star = f.bodies.first { $0.kind == .star(0) }!, planet = f.bodies.first { $0.kind == .planet(0) }!
        XCTAssertLessThan(planet.z, star.z)
        XCTAssertEqual(planet.x, star.x, accuracy: 2); XCTAssertEqual(planet.y, star.y, accuracy: 2)
        // A folga escura em volta da nota apaga a estrela de trás.
        let row = Int(planet.y / GalaxyFrame.cell), column = Int((planet.x + planet.radius + GalaxyFrame.cell * 0.6) / GalaxyFrame.cell)
        XCTAssertEqual(f.levels[row * f.columns + column], 0)
    }

    func testOddSizesAndEmptyBrain() {
        for size in [CGSize(width: 1, height: 1), CGSize(width: 28, height: 900), CGSize(width: 1400, height: 6)] { _ = draw(sample(), size) }
        let empty = BrainGalaxy(stars: [], notes: [], links: [])
        XCTAssertTrue(draw(empty).bodies.isEmpty)
        // Dentro de um planeta e atrás da câmera não pode quebrar.
        let g = sample(), f = GalaxyFrame()
        let cam = GalaxyCamera(target: g.position(0, at: 0), yaw: 0, pitch: 1.4, distance: 7)
        f.render(g, lens: GalaxyLens(cam, center: CGPoint(x: 300, y: 200), focal: focal), size: CGSize(width: 600, height: 400), at: 0)
    }

    // MARK: A vista

    private func item(_ id: String, _ kind: Brain.Item.Kind) -> Brain.Item {
        let url = Brain.root.appendingPathComponent(id), region = kind == .folder ? id : (id.contains("/") ? id.components(separatedBy: "/")[0] : "")
        return Brain.Item(id: id, kind: kind, name: url.deletingPathExtension().lastPathComponent, url: url, region: region, preview: "Começo da nota.")
    }

    private func snapshot(_ notes: [String], _ links: [(String, String)] = []) -> Brain.Snapshot {
        Brain.Snapshot(items: Brain.regions.map { item($0, .folder) } + notes.map { item($0, .note) }, edges: links.map { ($0.0, $0.1, true) })
    }

    private let notes = ["README.md", "projetos/dot.md", "projetos/hat.md", "projetos/pessoal.md", "decisoes/estetica.md", "decisoes/hooks.md", "aprendizados/cache.md"]

    private func view(_ size: NSSize = NSSize(width: 900, height: 600)) -> BrainGraphView {
        let v = BrainGraphView(frame: .zero)
        v.load(snapshot(notes, [("projetos/dot.md", "decisoes/estetica.md"), ("projetos/dot.md", "decisoes/hooks.md")]))
        v.setFrameSize(size)
        for _ in 0..<40 { v.advance(by: 0.1) }
        return v
    }

    private func spot(_ v: BrainGraphView, _ id: String) throws -> CGPoint { try XCTUnwrap(v.spot(of: id), id) }

    /// O clique acerta a nota desenhada, mesmo depois de girar.
    func testClickFindsTheNoteAfterTurning() throws {
        let v = view()
        for _ in 0..<3 {
            var found = 0
            for id in notes {
                let p = try spot(v, id)
                if v.noteID(at: p) == id { found += 1 }
            }
            XCTAssertGreaterThanOrEqual(found, notes.count - 2)  // uma pode estar atrás de outra
            v.turn(0.9)
            for _ in 0..<20 { v.advance(by: 0.1) }
        }
    }

    /// Voar até uma nota a deixa no meio da área livre e sem nada na frente; fechar volta a mostrar tudo.
    func testVisitAndLeave() throws {
        let v = view()
        XCTAssertTrue(v.isHome)
        for id in notes {
            v.visit(id)
            for _ in 0..<50 { v.advance(by: 0.1) }
            let p = try spot(v, id)
            XCTAssertEqual(p.x, (v.insets.left + v.bounds.width - v.insets.right) / 2, accuracy: 30, id)
            XCTAssertEqual(p.y, (v.insets.top + v.bounds.height - v.insets.bottom) / 2, accuracy: 30, id)
            XCTAssertEqual(v.noteID(at: p), id)
            XCTAssertFalse(v.isHome)
            v.leave()
            XCTAssertTrue(v.isHome)
        }
    }

    func testReloadKeepsTheMap() throws {
        let v = view(), before = try spot(v, "projetos/hat.md")
        v.load(snapshot(notes, [("projetos/dot.md", "decisoes/estetica.md"), ("projetos/dot.md", "decisoes/hooks.md")]))
        v.renderNow()
        let after = try spot(v, "projetos/hat.md")
        XCTAssertEqual(before.x, after.x, accuracy: 1); XCTAssertEqual(before.y, after.y, accuracy: 1)
        XCTAssertEqual(v.linkedNotes(of: Brain.root.appendingPathComponent("projetos/dot.md")).count, 2)
        v.filter = "hook"
        XCTAssertEqual(v.firstMatchURL()?.lastPathComponent, "hooks.md")
        v.load(snapshot([]))
        v.advance(by: 0.1)
        XCTAssertNil(v.noteID(at: before))
    }

    /// No app a vista ganha tamanho antes das notas: o enquadramento tem de ser o mesmo nas duas ordens.
    func testFirstFitInAnyOrder() {
        let many = snapshot((0..<120).map { "\(Brain.regions[$0 % 4])/n\($0).md" }), size = NSSize(width: 1000, height: 700)
        let insets = NSEdgeInsets(top: 64, left: 240, bottom: 40, right: 24)
        let a = BrainGraphView(frame: .zero)
        a.insets = insets; a.load(many); a.setFrameSize(size)
        let b = BrainGraphView(frame: .zero)
        b.setFrameSize(size); b.load(many); b.insets = insets; b.setFrameSize(size)
        for v in [a, b] { for _ in 0..<80 { v.advance(by: 0.1) } }
        XCTAssertGreaterThan(a.camera.distance, 1200)
        XCTAssertEqual(a.camera.distance, b.camera.distance, accuracy: 2)
        XCTAssertEqual(a.camera.pitch, b.camera.pitch, accuracy: 0.01)
        XCTAssertLessThan(length(a.camera.target - b.camera.target), 2)
    }

    /// Nota apagada com o mouse em cima: nada pode apontar para o que não existe mais, antes mesmo do próximo quadro.
    func testNotesRemovedUnderTheMouse() throws {
        let v = view(), all = try notes.map { try spot(v, $0) }
        v.hoverNote("projetos/pessoal.md")
        v.selectedID = "projetos/pessoal.md"
        for left in [["README.md", "projetos/dot.md"], []] {
            v.load(snapshot(left))
            for p in all { if let id = v.noteID(at: p) { XCTAssertTrue(left.contains(id)) } }
            v.hoverNote("projetos/pessoal.md")
            v.advance(by: 0.1)
        }
    }

    /// Arrastar o fundo gira; clicar numa estrela voa até a pasta dela.
    func testDragTurnsAndClickOnStarFlies() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let v = view()
        window.contentView?.addSubview(v)
        func send(_ type: NSEvent.EventType, _ p: CGPoint) throws {
            let e = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: v.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type { case .leftMouseDown: v.mouseDown(with: e); case .leftMouseDragged: v.mouseDragged(with: e); default: v.mouseUp(with: e) }
        }
        let yaw = v.camera.yaw, pitch = v.camera.pitch
        try send(.leftMouseDown, CGPoint(x: 30, y: 30)); try send(.leftMouseDragged, CGPoint(x: 130, y: 80)); try send(.leftMouseUp, CGPoint(x: 130, y: 80))
        for _ in 0..<20 { v.advance(by: 0.1) }
        XCTAssertEqual(v.camera.yaw, yaw - 0.55, accuracy: 0.02)
        XCTAssertEqual(v.camera.pitch, pitch + 0.275, accuracy: 0.02)
        XCTAssertFalse(v.isHome)
        v.fit(animated: false)
        v.renderNow()
        let far = v.camera.distance, star = try XCTUnwrap(v.spot(ofStar: "projetos"))
        try send(.leftMouseDown, star); try send(.leftMouseUp, star)
        for _ in 0..<50 { v.advance(by: 0.1) }
        XCTAssertLessThan(v.camera.distance, far * 0.8)
        let there = try XCTUnwrap(v.spot(ofStar: "projetos"))
        XCTAssertEqual(there.x, v.bounds.midX, accuracy: 60)
    }

    /// Com `DOT_RENDER`: um universo grande, de mentira (36 estrelas), com a legenda, para ver as cores, os anéis e a rolagem.
    func testRenderVastBrain() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        let topics = Brain.regions + ["pessoas", "swift", "design-de-interface", "clientes", "ia", "marketing", "financas", "saude", "musica",
                                      "livros", "receitas", "viagens", "jogos", "fotografia", "astronomia", "investimentos", "idiomas",
                                      "ferramentas", "automacao", "seguranca", "infra", "dados", "video", "escrita", "filosofia",
                                      "historia", "matematica", "fisica", "quimica", "biologia", "carros", "vazia"]
        var notes = ["README.md"], links: [(String, String)] = []
        for (k, t) in topics.enumerated() where t != "vazia" {
            for n in 0..<(1 + (k * 7) % 13) { notes.append("\(t)/\(t)-\(n).md") }
            if k > 0 { links.append(("\(t)/\(t)-0.md", "\(topics[k - 1])/\(topics[k - 1])-0.md")) }
        }
        let snap = Brain.Snapshot(items: topics.map { item($0, .folder) } + notes.map { item($0, .note) }, edges: links.map { ($0.0, $0.1, true) })
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 880))
        holder.wantsLayer = true
        let v = BrainGraphView(frame: .zero), legend = BrainLegend(frame: .zero)
        v.load(snap)
        legend.update(zones: v.zones, notes: notes.count, links: links.count)
        legend.fit(maxHeight: holder.bounds.height - 88)
        legend.frame.origin = NSPoint(x: 14, y: holder.bounds.height - 14 - legend.frame.height)
        v.insets = NSEdgeInsets(top: 64, left: legend.frame.maxX + 16, bottom: 40, right: 24)
        holder.addSubview(v); holder.addSubview(legend)
        v.setFrameSize(holder.bounds.size)
        XCTAssertLessThanOrEqual(legend.frame.height, holder.bounds.height - 88)
        XCTAssertEqual(Set(v.zones.map { "\($0.color)" }).count, v.zones.count, "cada estrela com a sua cor")
        func save(_ name: String) throws {
            for _ in 0..<300 { v.advance(by: 1 / 60) }
            let rep = try XCTUnwrap(holder.bitmapImageRepForCachingDisplay(in: holder.bounds))
            holder.cacheDisplay(in: holder.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        let start = Date()
        for _ in 0..<200 { v.advance(by: 1 / 60) }
        print("quadro inteiro (36 estrelas): \(String(format: "%.2f", Date().timeIntervalSince(start) / 200 * 1000)) ms")
        try save("vasto-1-tudo")
        v.focus(on: "astronomia"); try save("vasto-2-sistema")
    }

    /// Com `DOT_RENDER`: o relógio de verdade, numa janela à vista que não toma o foco. Mede o custo parado.
    func testLiveClock() throws {
        guard ProcessInfo.processInfo.environment["DOT_RENDER"] != nil else { throw XCTSkip("sem DOT_RENDER") }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let window = NSPanel(contentRect: NSRect(x: 40, y: 40, width: 1400, height: 880), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        let v = BrainGraphView(frame: .zero)
        v.load(Brain.scan())
        window.contentView?.addSubview(v)
        v.setFrameSize(NSSize(width: 1400, height: 880))
        window.orderFrontRegardless()
        /// Roda o ciclo de eventos do app até a condição valer (ou o prazo acabar).
        func pump(_ seconds: Double, until done: () -> Bool = { false }) {
            let end = Date() + seconds
            while Date() < end, !done() {
                if let e = NSApp.nextEvent(matching: .any, until: min(end, Date() + 0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
            }
        }
        pump(3) { v.isAnimating }
        print("à vista: \(window.occlusionState.contains(.visible)), reduzir movimento: \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
        try XCTSkipUnless(window.occlusionState.contains(.visible), "sem tela para mostrar a janela")
        XCTAssertTrue(v.isAnimating)
        let begin = v.camera.distance
        pump(4)
        XCTAssertLessThan(v.camera.distance, begin * 0.8, "a chegada não andou")
        func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
        let frames = v.framesDrawn, start = cpu()
        pump(4)
        print("parado: \(Double(v.framesDrawn - frames) / 4) quadros por segundo, \(String(format: "%.1f", (cpu() - start) / 4 * 100))% de um núcleo")
        window.orderOut(nil)
        pump(3) { !v.isAnimating }
        XCTAssertFalse(v.isAnimating)
    }

    /// Com `DOT_RENDER=<pasta>`: a vista com o brain de verdade (só leitura), em PNG, e o custo por quadro.
    func testRenderBrain() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 880))
        holder.wantsLayer = true
        let v = BrainGraphView(frame: .zero), snap = Brain.scan()
        v.insets = NSEdgeInsets(top: 64, left: 244, bottom: 40, right: 24)
        v.load(snap)
        holder.addSubview(v)
        v.setFrameSize(holder.bounds.size)
        func settle() { for _ in 0..<300 { v.advance(by: 1 / 60) } }
        func save(_ name: String) throws {
            settle()
            let rep = try XCTUnwrap(holder.bitmapImageRepForCachingDisplay(in: holder.bounds))
            holder.cacheDisplay(in: holder.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        settle()
        let start = Date()
        for _ in 0..<200 { v.advance(by: 1 / 60) }
        print("quadro inteiro: \(String(format: "%.2f", Date().timeIntervalSince(start) / 200 * 1000)) ms")
        try save("1-tudo")
        v.hoverNote("projetos/dot.md"); try save("2-mouse")
        v.hoverNote(nil); v.focus(on: "projetos"); try save("3-sistema")
        v.selectedID = "projetos/dot.md"; v.visit("projetos/dot.md"); try save("4-nota")
        v.selectedID = nil; v.leave(); v.filter = "dot-"; try save("5-busca")
        v.filter = ""; v.fit(animated: true); v.setFrameSize(NSSize(width: 560, height: 880)); v.insets.left = 24; try save("6-estreito")
    }
}
