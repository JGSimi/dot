import AppKit
import XCTest
@testable import Dot

/// Formas, fios e textos da lousa.
final class BoardPieceTests: XCTestCase {
    private func board() -> BoardCanvas {
        let b = BoardCanvas(file: nil)
        b.setFrameSize(NSSize(width: 1000, height: 700))
        return b
    }
    private func pull(_ b: BoardCanvas, _ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat), modifiers: NSEvent.ModifierFlags = []) {
        b.press(CGPoint(x: from.0, y: from.1), time: 0, modifiers: modifiers)
        for i in 1...10 {
            let t = CGFloat(i) / 10
            b.drag(CGPoint(x: from.0 + (to.0 - from.0) * t, y: from.1 + (to.1 - from.1) * t), time: Double(i) / 60, modifiers: modifiers)
        }
        b.release(CGPoint(x: to.0, y: to.1), modifiers: modifiers)
    }
    /// Dois retângulos lado a lado, com um fio do primeiro ao segundo.
    private func linked() -> BoardCanvas {
        let b = board()
        b.tool = .rectangle; pull(b, (100, 100), (260, 200))
        b.tool = .rectangle; pull(b, (500, 100), (660, 200))
        b.tool = .wire; pull(b, (180, 150), (580, 150))
        return b
    }
    private func wire(_ b: BoardCanvas) throws -> BoardWire { try XCTUnwrap(b.strokes.compactMap(\.wire).first) }

    func testDrawingAShapeSelectsItAndAClickMakesADefaultOne() throws {
        let b = board()
        for kind in BoardFigure.Kind.allCases {
            b.tool = try XCTUnwrap(BoardTool(rawValue: kind.rawValue))
            pull(b, (300, 300), (200, 240))
            let s = try XCTUnwrap(b.strokes.last)
            XCTAssertEqual(s.figure?.kind, kind)
            XCTAssertEqual(s.frame, CGRect(x: 200, y: 240, width: 100, height: 60))
            XCTAssertEqual(b.tool, .select)
            XCTAssertEqual(b.selection, [s.id])
        }
        b.tool = .rectangle; pull(b, (0, 0), (50, 20), modifiers: .shift)
        XCTAssertEqual(b.strokes.last?.frame.size, CGSize(width: 50, height: 50))
        b.tool = .rectangle; b.press(CGPoint(x: 700, y: 500), time: 0); b.release(CGPoint(x: 700, y: 500))
        XCTAssertEqual(b.strokes.last?.frame, CGRect(x: 620, y: 450, width: 160, height: 100))
        b.tool = .ellipse; b.press(CGPoint(x: 10, y: 10), time: 0); b.drag(CGPoint(x: 90, y: 90), time: 1)
        XCTAssertTrue(b.press(key: "", code: 53))
        XCTAssertEqual(b.strokes.count, 6, "Esc desiste")
        XCTAssertFalse(b.isDrawing)
    }

    func testWireFollowsShapesThroughMoveUndoAndResize() throws {
        let b = linked()
        XCTAssertEqual(b.strokes.count, 3)
        let ids = b.strokes.map(\.id)
        var w = try wire(b)
        XCTAssertEqual([w.from.id, w.to.id], [ids[0], ids[1]])
        XCTAssertEqual(w.from.point, CGPoint(x: 260, y: 150))
        XCTAssertEqual(w.to.point, CGPoint(x: 500, y: 150))
        // Move o segundo para baixo do primeiro: o fio troca de lado.
        b.tool = .select
        pull(b, (520, 120), (120, 520))
        w = try wire(b)
        XCTAssertEqual(w.from.point, CGPoint(x: 180, y: 200))
        XCTAssertEqual(w.to.point, CGPoint(x: 180, y: 500))
        XCTAssertEqual(b.strokes.map(\.id), ids)
        b.undo(nil)
        XCTAssertEqual(try wire(b).to.point, CGPoint(x: 500, y: 150))
        b.redo(nil)
        XCTAssertEqual(try wire(b).to.point, CGPoint(x: 180, y: 500))
        b.undo(nil)
        // Puxa o canto de baixo à direita do segundo.
        b.select([ids[1]])
        let corner = try XCTUnwrap(b.handles(for: b.strokes[1]).first { $0.0 == .corner(2) }?.1)
        pull(b, (corner.x, corner.y), (corner.x + 40, corner.y + 60))
        XCTAssertEqual(b.strokes[1].frame, CGRect(x: 500, y: 100, width: 200, height: 160))
        XCTAssertEqual(try wire(b).to.point, CGPoint(x: 500, y: 180))
        XCTAssertEqual(b.surface.floatCount, 2, "sobram só a seleção e as alças")
    }

    func testMovingBothShapesCarriesTheWireAndCancelRestores() throws {
        let b = linked(), before = try wire(b)
        b.tool = .select
        b.select([b.strokes[0].id, b.strokes[1].id])
        pull(b, (120, 120), (150, 170))
        let w = try wire(b)
        XCTAssertEqual(w.from.point, CGPoint(x: before.from.point.x + 30, y: before.from.point.y + 50))
        XCTAssertEqual(w.to.point, CGPoint(x: before.to.point.x + 30, y: before.to.point.y + 50))
        b.press(CGPoint(x: 160, y: 180), time: 0); b.drag(CGPoint(x: 400, y: 400), time: 1)
        XCTAssertTrue(b.press(key: "", code: 53))
        XCTAssertEqual(try wire(b), w)
        XCTAssertEqual(b.strokes.count, 3)
        // Arrastar só o fio, preso dos dois lados, não muda nada nem conta como passo.
        b.select([b.strokes[2].id])
        let middle = b.strokes[2].bounds
        pull(b, (middle.midX, middle.midY), (middle.midX, middle.midY + 90))
        XCTAssertEqual(try wire(b), w)
        XCTAssertEqual(b.strokes.count, 3)
        b.undo(nil)
        XCTAssertEqual(try wire(b), before)
    }

    func testWiresFromPortsFreeEndsReplugAndTwins() throws {
        let b = linked()
        b.tool = .wire; pull(b, (580, 150), (180, 150))
        XCTAssertEqual(b.strokes.count, 3, "já estavam ligados")
        b.press(CGPoint(x: 180, y: 150), time: 0); b.release(CGPoint(x: 180, y: 150))
        XCTAssertEqual(b.strokes.count, 3, "clique não faz fio")
        b.tool = .select
        b.select([b.strokes[0].id])
        let port = try XCTUnwrap(b.handles(for: b.strokes[0]).first { $0.0 == .port(2) }?.1)
        pull(b, (port.x, port.y), (180, 400))
        XCTAssertEqual(b.strokes.count, 4)
        let free = try XCTUnwrap(b.strokes.last?.wire)
        XCTAssertEqual(free.from.id, b.strokes[0].id)
        XCTAssertNil(free.to.id)
        XCTAssertEqual(free.to.point, CGPoint(x: 180, y: 400))
        // A ponta solta vai para o segundo retângulo? Já há um fio entre eles: volta.
        b.select([b.strokes[3].id])
        pull(b, (180, 400), (580, 150))
        XCTAssertNil(b.strokes.last?.wire?.to.id)
        b.tool = .ellipse; pull(b, (500, 400), (600, 500))
        b.select([b.strokes[3].id])
        pull(b, (180, 400), (550, 450))
        XCTAssertEqual(b.strokes[3].wire?.to.id, b.strokes[4].id)
        XCTAssertEqual(b.strokes.count, 5)
    }

    func testRemovingAShapeTakesItsWiresAndUndoBringsAllBack() throws {
        let b = linked()
        b.tool = .select
        b.select([b.strokes[0].id])
        b.deleteSelection()
        XCTAssertEqual(b.strokes.count, 1)
        b.undo(nil)
        XCTAssertEqual(b.strokes.count, 3)
        b.tool = .eraser; pull(b, (240, 80), (280, 120))
        XCTAssertEqual(b.strokes.count, 1)
        b.undo(nil)
        // Apagar um rabisco dentro da forma não leva a forma.
        b.tool = .eraser; pull(b, (130, 120), (230, 125))
        XCTAssertEqual(b.strokes.count, 3)
    }

    func testCopiesKeepTheirOwnWires() throws {
        let b = linked(), board = NSPasteboard(name: .init("lousa-teste-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        b.selectAll(nil)
        XCTAssertTrue(b.copySelection(to: board))
        b.paste(from: board)
        XCTAssertEqual(b.strokes.count, 6)
        let copy = try XCTUnwrap(b.strokes[5].wire)
        XCTAssertEqual([copy.from.id, copy.to.id], [b.strokes[3].id, b.strokes[4].id])
        // ⌥ arrastando só uma forma: a cópia sai sem fio.
        b.select([b.strokes[0].id])
        pull(b, (110, 110), (110, 510), modifiers: .option)
        XCTAssertEqual(b.strokes.count, 7)
        XCTAssertEqual(b.strokes.compactMap(\.wire).count, 2)
    }

    func testWritingTextAlone() throws {
        let b = board()
        b.tool = .text
        b.press(CGPoint(x: 300, y: 300), time: 0)
        try XCTUnwrap(b.editor).string = "Olá,\nmundo"
        b.finishEditing()
        XCTAssertEqual(b.strokes.first?.text?.string, "Olá,\nmundo")
        XCTAssertEqual(b.tool, .select)
        let id = try XCTUnwrap(b.strokes.first?.id)
        XCTAssertEqual(b.selection, [id])
        let small = b.strokes[0].frame
        b.pick(width: 16)
        XCTAssertGreaterThan(b.strokes[0].frame.width, small.width * 1.5)
        b.pick(ink: .pink)
        XCTAssertEqual(b.strokes[0].shape.ink, .pink)
        XCTAssertTrue(b.press(key: "\r", code: 36))
        try XCTUnwrap(b.editor).string = "  \n"
        b.finishEditing()
        XCTAssertTrue(b.isEmpty, "texto vazio some")
        b.undo(nil)
        XCTAssertEqual(b.strokes.first?.text?.string, "Olá,\nmundo")
        b.tool = .text; b.press(CGPoint(x: 700, y: 600), time: 0); b.finishEditing()
        XCTAssertEqual(b.strokes.count, 1, "sem escrever nada, nada fica")
    }

    func testTextInsideAShapeGrowsItAndMovesTheWire() throws {
        let b = linked()
        for (kind, i) in [(BoardFigure.Kind.rectangle, 0), (.ellipse, 1), (.diamond, 2), (.triangle, 3)] {
            let f = BoardFigure(kind: kind, rect: CGRect(x: 0, y: 0, width: 90, height: 40), label: "Uma frase bem mais comprida do que cabe aqui \(i)").fitting(line: 4)
            let room = f.inner(line: 4)
            let need = BoardLabel(f.label, size: 18, ink: .white, wrap: room.width, centered: true).size
            XCTAssertLessThanOrEqual(need.height, room.height + 0.01, "\(kind)")
            XCTAssertLessThanOrEqual(need.width, room.width + 0.01, "\(kind)")
        }
        b.tool = .select
        b.write(at: CGPoint(x: 180, y: 150))
        try XCTUnwrap(b.editor).string = String(repeating: "palavra ", count: 20)
        b.finishEditing()
        XCTAssertGreaterThan(b.strokes[0].frame.height, 100)
        XCTAssertEqual(try wire(b).from.point.y, b.strokes[0].frame.midY, accuracy: 0.01)
        b.undo(nil)
        XCTAssertEqual(b.strokes[0].frame.height, 100)
        XCTAssertEqual(b.strokes[0].figure?.label, "")
    }

    func testFileKeepsEverythingAndOldVersionStaysForInkOnly() throws {
        let b = linked()
        b.tool = .text; b.press(CGPoint(x: 300, y: 500), time: 0)
        try XCTUnwrap(b.editor).string = "aspas \" barra \\ emoji 🚀\nç"
        b.finishEditing()
        b.write(at: CGPoint(x: 180, y: 150)); b.editor?.string = "Início"; b.finishEditing()
        // Tira o primeiro da ordem: as ligações vão pela posição, não pelo id.
        b.tool = .pen; pull(b, (20, 20), (60, 60)); b.tool = .ellipse; pull(b, (700, 400), (800, 500))
        let data = BoardFile(strokes: b.strokes).encode()
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("{\"v\":2,"))
        let back = try BoardFile.decode(data).strokes
        XCTAssertEqual(back.count, b.strokes.count)
        for (a, z) in zip(b.strokes, back) {
            XCTAssertEqual(a.figure, z.figure); XCTAssertEqual(a.text?.string, z.text?.string); XCTAssertEqual(a.text?.size, z.text?.size)
            XCTAssertEqual(a.frame.midX, z.frame.midX, accuracy: 0.05)
        }
        let w = try XCTUnwrap(back.compactMap(\.wire).first)
        XCTAssertEqual([w.from.id, w.to.id], [1, 2])
        XCTAssertEqual(BoardFile(strokes: back).encode(), data)
        let ink = BoardFile(strokes: b.strokes.filter { if case .ink = $0.shape.content { true } else { false } }).encode()
        XCTAssertTrue(String(decoding: ink, as: UTF8.self).hasPrefix("{\"v\":1,"))
        // Ligação para fora da lista: ponta solta, sem derrubar nada.
        let bad = #"{"v":2,"camera":[0,0,1],"strokes":[{"k":"wire","c":"white","w":4,"b":[0,0,5000,0],"e":[1,99]}]}"#
        let alone = try XCTUnwrap(BoardFile.decode(Data(bad.utf8)).strokes.first?.wire)
        XCTAssertNil(alone.from.id); XCTAssertNil(alone.to.id)
        for broken in [#"{"k":"rectangle","c":"white","w":4,"b":[0,0,0,5]}"#, #"{"k":"text","c":"white","w":4,"b":[0,0]}"#, #"{"k":"nuvem","c":"white","w":4}"#] {
            XCTAssertThrowsError(try BoardFile.decode(Data("{\"v\":2,\"camera\":[0,0,1],\"strokes\":[\(broken)]}".utf8)))
        }
    }

    /// Escrevendo, o teclado é do texto; clicar fora ou na barra não perde o que foi escrito.
    @MainActor func testEditorFocusAndUndoStayInTheText() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        let view = BoardView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), file: nil), b = view.canvas
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        b.tool = .text
        b.press(CGPoint(x: 300, y: 300), time: 0)
        let e = try XCTUnwrap(b.editor)
        XCTAssertTrue(window.firstResponder === e)
        e.insertText("perto", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(try XCTUnwrap(view.tools.buttons.first { $0.label == "Azul" }).accessibilityPerformPress())
        XCTAssertTrue(window.firstResponder === e, "a cor não fecha o texto")
        XCTAssertEqual(e.ink, .blue)
        let width = e.frame.width
        b.zoomIn()
        XCTAssertGreaterThan(e.frame.width, width)
        e.undo(nil)
        XCTAssertEqual(e.string, "")
        e.redo(nil)
        XCTAssertEqual(e.string, "perto")
        e.cancelOperation(nil)
        XCTAssertNil(b.editor)
        XCTAssertTrue(window.firstResponder === b)
        XCTAssertEqual(b.strokes.first?.text?.string, "perto")
        XCTAssertEqual(b.strokes.first?.shape.ink, .blue)
    }

    /// Com `DOT_RENDER=<pasta>`: um fluxo com as formas, fios e textos, a barra e o campo de texto no lugar do texto final.
    @MainActor func testRenderPieces() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        _ = NSApplication.shared
        let view = BoardView(frame: NSRect(x: 0, y: 0, width: 1054, height: 720), file: nil), b = view.canvas
        view.layoutSubtreeIfNeeded()
        func save(_ name: String) throws {
            b.surface.paintNow()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        func add(_ tool: BoardTool, _ ink: BoardInk, _ r: CGRect, _ label: String) {
            b.tool = .pen; b.ink = ink; b.tool = tool
            pull(b, (r.minX, r.minY), (r.maxX, r.maxY))
            b.write(at: CGPoint(x: r.midX, y: r.midY + (tool == .triangle ? 20 : 0))); b.editor?.string = label; b.finishEditing()
        }
        add(.ellipse, .green, CGRect(x: 90, y: 120, width: 150, height: 110), "Início")
        add(.diamond, .yellow, CGRect(x: 400, y: 90, width: 230, height: 170), "Já tem conta?")
        add(.rectangle, .blue, CGRect(x: 770, y: 120, width: 190, height: 110), "Entrar com a senha")
        add(.rectangle, .orange, CGRect(x: 420, y: 420, width: 190, height: 110), "Criar conta 🚀")
        add(.triangle, .pink, CGRect(x: 780, y: 380, width: 170, height: 150), "Erro")
        b.ink = .white
        for (from, to) in [((165, 175), (515, 175)), ((515, 175), (865, 175)), ((515, 175), (515, 475)), ((515, 475), (865, 490)), ((865, 175), (865, 490))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            b.tool = .wire; pull(b, from, to)
        }
        b.tool = .text; b.press(CGPoint(x: 90, y: 420), time: 0); b.editor?.string = "Texto solto,\nem duas linhas"; b.finishEditing()
        try save("pecas")
        if let png = (b.image()?.representations.first as? NSBitmapImageRep)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("pecas-exportada.png"))
        }
        b.select([b.strokes[1].id]); try save("pecas-selecao")
        b.write(at: CGPoint(x: 515, y: 175)); try save("pecas-escrevendo")
    }
}
