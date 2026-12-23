import AppKit
import XCTest
@testable import Dot

final class BoardTests: XCTestCase {
    private let size = CGSize(width: 1054, height: 720)

    private func chart(_ x: Double, _ y: Double, _ zoom: Double) -> [BoardChart.Dot] {
        BoardChart(origin: CGPoint(x: x, y: y), zoom: zoom, size: size).dots()
    }

    /// Quanto a imagem muda entre dois desenhos: a luz de cada ponto repartida entre os quatro vizinhos de uma malha de
    /// 12 pontos, para um ponto que só andou um nada não contar.
    private func difference(_ a: [BoardChart.Dot], _ b: [BoardChart.Dot]) -> Double {
        func light(_ dots: [BoardChart.Dot]) -> [Int: Double] {
            dots.reduce(into: [:]) { bins, d in
                // Na beirada a conta desenha um pouco a mais, fora da vista.
                guard d.x > 0, d.y > 0, d.x < size.width, d.y < size.height else { return }
                let x = d.x / 12, y = d.y / 12, i = floor(x), j = floor(y), u = x - i, v = y - j
                for (a, b, share) in [(0.0, 0.0, (1 - u) * (1 - v)), (1, 0, u * (1 - v)), (0, 1, (1 - u) * v), (1, 1, u * v)] {
                    bins[Int(i + a) * 1000 + Int(j + b), default: 0] += d.alpha * d.diameter * d.diameter * share
                }
            }
        }
        let l = light(a), m = light(b)
        return Set(l.keys).union(m.keys).map { abs((l[$0] ?? 0) - (m[$0] ?? 0)) }.max() ?? 0
    }

    func testTestInstanceNeverTouchesTheUsersBoard() {
        XCTAssertEqual(BoardView.file(arguments: ["Dot"])?.path.hasSuffix("Library/Application Support/Dot/lousa.json"), true)
        XCTAssertNil(BoardView.file(arguments: ["Dot", "--dir", "/tmp/x"]))
        XCTAssertNil(BoardView.file(arguments: ["Dot", "--codex-dir", "/tmp/x"]))
        XCTAssertNil(BoardView.file(arguments: ["Dot", "--store", "teste"]))
        XCTAssertEqual(BoardView.file(arguments: ["Dot", "--dir", "/tmp/x", "--board-file", "/tmp/l.json"])?.path, "/tmp/l.json")
        XCTAssertNil(BoardView.file(arguments: ["Dot", "--dir", "/tmp/x", "--board-file"]))
    }

    /// Em qualquer zoom e lugar, a mesma densidade: nem vazio, nem cheio, nem caro.
    func testDensityHoldsAtAnyZoomAndPlace() {
        for place in [(0.0, 0.0), (-500, -300), (8000, -3000), (-250_000, 90_000)] {
            for step in stride(from: -4.0, through: 5, by: 0.37) {
                let dots = chart(place.0, place.1, exp2(step))
                XCTAssertGreaterThan(dots.count, 700, "\(place) zoom \(exp2(step))")
                XCTAssertLessThan(dots.count, 14_000, "\(place) zoom \(exp2(step))")
                XCTAssertTrue(dots.allSatisfy { $0.alpha > 0 && $0.alpha < 0.45 && $0.x.isFinite && $0.y.isFinite })
            }
        }
        XCTAssertTrue(BoardChart(origin: .zero, zoom: 1, size: .zero).dots().isEmpty)
        XCTAssertTrue(BoardChart(origin: .zero, zoom: 0, size: size).dots().isEmpty)
    }

    /// Um passo mínimo de zoom muda a imagem um mínimo, mesmo quando a grade troca de passo.
    func testZoomNeverJumps() {
        for z in stride(from: -3.0, through: 3, by: 0.013) {
            XCTAssertLessThan(difference(chart(0, 0, exp2(z)), chart(0, 0, exp2(z + 1e-7))), 0.12, "zoom \(exp2(z))")
        }
        // Bem em cima das trocas: grade (14 pontos na tela) e órbitas (potências de 2).
        for edge in [14.0 / 24, 28.0 / 24, 56.0 / 24, 1, 2, 0.5] {
            XCTAssertLessThan(difference(chart(101.3, 50.7, edge * (1 - 1e-7)), chart(101.3, 50.7, edge * (1 + 1e-7))), 0.12, "zoom \(edge)")
        }
    }

    /// Mover a câmera leva cada ponto junto, na mesma distância.
    func testDotsMoveWithThePaper() {
        let before = chart(0, 0, 1.3), after = chart(10, 0, 1.3)
        let moved = Set(after.map { [Int(($0.x * 10).rounded()), Int(($0.y * 10).rounded())] })
        let inner = before.filter { $0.x > 40 && $0.x < 1000 && $0.y > 5 && $0.y < 700 }
        let kept = inner.filter { d in
            let x = Int(((d.x - 13) * 10).rounded()), y = Int((d.y * 10).rounded())
            return (-1...1).contains { dx in (-1...1).contains { moved.contains([x + dx, y + $0]) } }
        }
        XCTAssertGreaterThan(Double(kept.count) / Double(inner.count), 0.99)
    }

    func testStarsSurviveTheGridChange() {
        var stars = 0
        for i in -40...40 { for j in -40...40 where BoardChart.isStar(i, j, 1) {
            stars += 1
            XCTAssertTrue(BoardChart.isStar(i * 2, j * 2, 0))
        } }
        XCTAssertGreaterThan(stars, 40)
        XCTAssertLessThan(stars, 300)
    }

    @MainActor func testBackdropPaintsOnlyWhenTheCameraMoves() throws {
        _ = NSApplication.shared
        let view = BoardBackdrop(frame: NSRect(origin: .zero, size: size))
        XCTAssertFalse(view.look(from: .zero, zoom: 1))
        XCTAssertTrue(view.look(from: CGPoint(x: 3, y: 0), zoom: 1))
        XCTAssertFalse(view.look(from: CGPoint(x: 3, y: 0), zoom: 1))
        // As telas em rodízio são limpas: voltar ao lugar dá o mesmo desenho.
        func bytes() throws -> Data {
            let s = try XCTUnwrap(view.paint(scale: 2))
            s.lock(options: .readOnly, seed: nil); defer { s.unlock(options: .readOnly, seed: nil) }
            return Data(bytes: s.baseAddress, count: s.bytesPerRow * s.height)
        }
        let first = try bytes()
        for x in 1...7 { view.look(from: CGPoint(x: x * 9, y: x), zoom: 1 + CGFloat(x) / 5); _ = view.paint(scale: 2) }
        view.look(from: CGPoint(x: 3, y: 0), zoom: 1)
        XCTAssertEqual(try bytes(), first)
    }

    @MainActor func testToolbarFitsNarrowWindowsAndSwitchesTools() throws {
        _ = NSApplication.shared
        let board = BoardView(frame: NSRect(x: 0, y: 0, width: 1054, height: 720), file: nil)
        for width in [360.0, 474, 700, 1054, 2440] {
            board.setFrameSize(NSSize(width: width, height: 320))
            board.layoutSubtreeIfNeeded()
            XCTAssertTrue(board.bounds.insetBy(dx: 10, dy: 10).contains(board.tools.frame), "\(width)")
            let frames = board.tools.buttons.map(\.frame)
            for (i, f) in frames.enumerated() {
                XCTAssertTrue(board.tools.bounds.contains(f), "\(width)")
                XCTAssertFalse(frames.dropFirst(i + 1).contains { $0.intersects(f) }, "\(width)")
            }
        }
        // Arquivos abertos na janela mínima: três linhas, no que sobrou à vista.
        board.setFrameSize(NSSize(width: 360, height: 320))
        board.covered = (146, 0)
        board.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(board.tools.frame.minX, 146)
        XCTAssertLessThan(board.tools.frame.maxX, 360)
        XCTAssertFalse(board.tools.isHidden)
        board.covered = (0, 266)  // navegador: não cabe nada
        board.layoutSubtreeIfNeeded()
        XCTAssertTrue(board.tools.isHidden)
        board.covered = (0, 0)
        board.layoutSubtreeIfNeeded()
        func press(_ label: String) throws { XCTAssertTrue(try XCTUnwrap(board.tools.buttons.first { $0.label == label }).accessibilityPerformPress()) }
        try press("Marca-texto")
        try press("Borracha")
        XCTAssertEqual(board.canvas.tool, .eraser)
        try press("Azul")  // escolher cor com a borracha volta para o que riscava
        XCTAssertEqual(board.canvas.tool, .marker)
        XCTAssertEqual(board.canvas.ink, .blue)
        try press("Grossa")
        XCTAssertEqual(board.canvas.lineWidth, 8)
        XCTAssertFalse(try XCTUnwrap(board.tools.buttons.first { $0.label == "Desfazer" }).accessibilityPerformPress())
        XCTAssertEqual(board.tools.buttons.filter(\.isOn).map(\.label), ["Marca-texto", "Azul", "Grossa"])
    }

    /// Clicar na barra devolve o teclado à lousa, e "Ver tudo" não põe o desenho atrás das barras.
    @MainActor func testBarReturnsTheKeyboardAndFitStaysClear() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        let board = BoardView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), file: nil)
        window.contentView?.addSubview(board)
        for (size, covered) in [(NSSize(width: 1000, height: 700), (0.0, 0.0)), (NSSize(width: 474, height: 320), (0, 0)), (NSSize(width: 474, height: 420), (146, 0))] {
            board.setFrameSize(size)
            board.covered = (covered.0, covered.1)
            board.layoutSubtreeIfNeeded()
            for b in board.tools.buttons where b.isEnabled {
                window.makeFirstResponder(nil)
                XCTAssertTrue(b.accessibilityPerformPress())
                XCTAssertTrue(window.firstResponder === board.canvas, b.label)
            }
            board.canvas.clear()
            board.canvas.showAll()
            board.canvas.tool = .pen
            board.canvas.press(CGPoint(x: 5, y: 5), time: 0)
            for i in 1...20 { board.canvas.drag(CGPoint(x: 5 + CGFloat(i) * 60, y: 5 + CGFloat(i) * 50), time: Double(i) / 60) }
            board.canvas.release(CGPoint(x: 1205, y: 1005))
            board.canvas.showAll()
            let c = board.canvas.camera, r = board.canvas.contentBounds
            let a = c.view(r.origin), z = c.view(CGPoint(x: r.maxX, y: r.maxY))
            XCTAssertGreaterThan(a.x, covered.0, "\(size)")
            XCTAssertLessThan(z.x, size.width, "\(size)")
            XCTAssertGreaterThan(a.y, 48, "\(size)")
            XCTAssertLessThan(z.y, board.tools.frame.minY, "\(size)")
        }
    }

    /// Cada passo de `[` e `]` muda o que a barra mostra, sempre com um botão aceso.
    @MainActor func testWidthStepsShowOnTheBar() throws {
        _ = NSApplication.shared
        let board = BoardView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), file: nil)
        let names = ["Fina", "Média", "Grossa"]
        var last: CGFloat = 0
        for width in BoardCanvas.widths {
            board.canvas.lineWidth = width
            let buttons = board.tools.buttons.filter { names.contains($0.label) }
            let lit = try XCTUnwrap(buttons.first(where: \.isOn))
            XCTAssertEqual(buttons.filter(\.isOn).count, 1)
            XCTAssertGreaterThan(lit.dotSize, last, "\(width)")
            XCTAssertLessThanOrEqual(lit.dotSize, 20)
            XCTAssertEqual(buttons.map(\.dotSize), buttons.map(\.dotSize).sorted(), "\(width)")
            last = lit.dotSize
        }
    }

    @MainActor func testBarsLetTheMouseThroughWhileDrawing() {
        _ = NSApplication.shared
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let board = BoardView(frame: holder.bounds, file: nil)
        holder.addSubview(board)
        board.layoutSubtreeIfNeeded()
        let onBar = NSPoint(x: board.tools.frame.minX + 20, y: 700 - board.tools.frame.midY)
        XCTAssertTrue(board.hitTest(onBar) is BoardButton)
        XCTAssertTrue(board.hitTest(NSPoint(x: 500, y: 400)) === board.canvas)
        board.fade(true)
        XCTAssertTrue(board.hitTest(onBar) === board.canvas)
        board.fade(false)
        XCTAssertTrue(board.hitTest(onBar) is BoardButton)
    }

    func testBoardIconsAreWellFormed() {
        for icon in [DotPattern.board, .pen, .marker, .eraser, .pointer, .undo, .redo, .rectangle, .ellipse, .diamond, .triangle, .wire, .text] {
            XCTAssertEqual(icon.lines.map(\.count), Array(repeating: 9, count: 9))
        }
    }

    /// Com `DOT_RENDER=<pasta>`: o fundo em vários lugares e zooms, e a barra com etiqueta e durante o traço.
    @MainActor func testRenderBoard() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        _ = NSApplication.shared
        func save(_ v: NSView, _ name: String) throws {
            let rep = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
            v.cacheDisplay(in: v.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        let back = BoardBackdrop(frame: NSRect(origin: .zero, size: size))
        for (name, x, y, zoom) in [("inicio", 0.0, 0.0, 1.0), ("centro", -527, -360, 1), ("perto", 420, 120, 3), ("longe", -1500, -1000, 0.3), ("distante", 9000, 4000, 1.4)] {
            back.look(from: CGPoint(x: x, y: y), zoom: zoom)
            try save(back, "lousa-" + name)
        }
        let board = BoardView(frame: NSRect(origin: .zero, size: size), file: nil)
        board.canvas.tool = .marker
        board.canvas.ink = .yellow
        board.layoutSubtreeIfNeeded()
        board.tools.onTag?(board.tools.buttons[2])
        try save(board, "lousa-etiqueta")
        board.fade(true)
        try save(board, "lousa-riscando")
    }

    /// Com `DOT_RENDER`: tempo de um quadro no tamanho da janela do João, movendo e dando zoom.
    @MainActor func testBackdropFrameTime() throws {
        guard ProcessInfo.processInfo.environment["DOT_RENDER"] != nil else { throw XCTSkip("sem DOT_RENDER") }
        _ = NSApplication.shared
        for (w, h) in [(1054, 720), (2444, 1360)] {
            let view = BoardBackdrop(frame: NSRect(x: 0, y: 0, width: w, height: h))
            for _ in 0..<3 { _ = view.paint(scale: 2) }
            var times: [Double] = []
            for i in 0..<240 {
                view.look(from: CGPoint(x: Double(i) * 7 - 600, y: Double(i) * 3 - 300), zoom: exp2(sin(Double(i) / 40) * 2))
                let start = CACurrentMediaTime()
                _ = view.paint(scale: 2)
                times.append((CACurrentMediaTime() - start) * 1000)
            }
            times.sort()
            print("lousa \(w)×\(h): mediana \(String(format: "%.2f", times[120])) ms, p99 \(String(format: "%.2f", times[237])) ms")
        }
    }
}
