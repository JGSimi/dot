import AppKit
import XCTest
@testable import Dot

/// A lousa inteira: gestos, desfazer, arquivo e desenho na tela.
final class BoardCanvasTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("lousa.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lousa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func board(_ url: URL? = nil) -> BoardCanvas {
        let b = BoardCanvas(file: url)
        b.setFrameSize(NSSize(width: 1000, height: 700))
        return b
    }
    /// Um gesto na vista, passando pelos pontos.
    private func draw(_ b: BoardCanvas, _ p: [CGPoint], modifiers: NSEvent.ModifierFlags = []) {
        b.press(p[0], time: 0, modifiers: modifiers)
        let all = BoardPath.resample(p, count: max(2, Int(BoardPath.length(p) / 4)))
        for (i, q) in all.enumerated().dropFirst() { b.drag(q, time: Double(i) * 0.008, modifiers: modifiers) }
        b.release(p[p.count - 1], modifiers: modifiers)
    }
    private func line(_ y: CGFloat) -> [CGPoint] { [CGPoint(x: 100, y: y), CGPoint(x: 400, y: y)] }

    func testDrawUndoRedo() {
        let b = board()
        var changes = 0
        b.onChange = { changes += 1 }
        XCTAssertTrue(b.isEmpty)
        b.press(CGPoint(x: 10, y: 10), time: 0)
        XCTAssertTrue(b.isDrawing)
        b.release(CGPoint(x: 10, y: 10))
        XCTAssertFalse(b.isDrawing)
        XCTAssertEqual(b.strokes.first?.shape.points.count, 1, "clique faz um ponto")
        XCTAssertGreaterThan(changes, 0)
        draw(b, line(100)); draw(b, line(200))
        XCTAssertEqual(b.strokes.count, 3)
        b.undo(nil); b.undo(nil)
        XCTAssertEqual(b.strokes.count, 1)
        XCTAssertTrue(b.canRedo)
        b.redo(nil)
        XCTAssertEqual(b.strokes.count, 2)
        draw(b, line(300))
        XCTAssertFalse(b.canRedo, "traço novo encerra o refazer")
        b.clear()
        XCTAssertTrue(b.isEmpty)
        b.undo(nil)
        XCTAssertEqual(b.strokes.map(\.id), b.strokes.map(\.id).sorted())
        XCTAssertEqual(b.strokes.count, 3)
        XCTAssertTrue(NSEvent.isMouseCoalescingEnabled, "o app volta ao normal depois do traço")
    }

    func testOneEraserGestureIsOneUndoAndKeepsTheOrder() {
        let b = board()
        for y in [100, 150, 200, 500] as [CGFloat] { draw(b, line(y)) }
        let before = b.strokes.map(\.id)
        b.tool = .eraser
        draw(b, [CGPoint(x: 200, y: 80), CGPoint(x: 200, y: 260)])
        XCTAssertEqual(b.strokes.count, 1)
        b.undo(nil)
        XCTAssertEqual(b.strokes.map(\.id), before)
        // Esc no meio devolve o que já tinha saído, sem criar passo.
        b.press(CGPoint(x: 200, y: 100), time: 0)
        XCTAssertEqual(b.strokes.count, 3)
        XCTAssertTrue(b.press(key: "", code: 53))
        XCTAssertEqual(b.strokes.map(\.id), before)
        // Apagar no vazio não é um passo.
        draw(b, [CGPoint(x: 700, y: 600), CGPoint(x: 720, y: 600)])
        b.undo(nil)
        XCTAssertEqual(b.strokes.count, 3, "o último passo continua sendo o traço")
    }

    func testSelectMoveCopyAndDelete() throws {
        let b = board()
        draw(b, line(100)); draw(b, line(200)); draw(b, line(500))
        b.tool = .select
        draw(b, [CGPoint(x: 80, y: 80), CGPoint(x: 420, y: 80), CGPoint(x: 420, y: 220), CGPoint(x: 80, y: 220), CGPoint(x: 80, y: 90)])
        XCTAssertEqual(b.selection, Set(b.strokes.prefix(2).map(\.id)))
        let y = b.strokes[0].bounds.midY
        draw(b, [CGPoint(x: 200, y: 150), CGPoint(x: 250, y: 190)])
        XCTAssertEqual(b.strokes[0].bounds.midY, y + 40, accuracy: 0.01)
        XCTAssertEqual(b.strokes.count, 3)
        b.undo(nil)
        XCTAssertEqual(b.strokes[0].bounds.midY, y, accuracy: 0.01)
        XCTAssertEqual(b.selection.count, 2, "mover e desfazer não solta a seleção")
        draw(b, [CGPoint(x: 200, y: 150), CGPoint(x: 200, y: 350)], modifiers: .option)
        XCTAssertEqual(b.strokes.count, 5)
        XCTAssertEqual(b.selection, Set(b.strokes.suffix(2).map(\.id)), "a cópia fica selecionada")
        XCTAssertTrue(b.press(key: "", code: 51))
        XCTAssertEqual(b.strokes.count, 3)
        XCTAssertFalse(b.press(key: "", code: 51), "sem seleção, Delete segue adiante")

        // Clicar no traço escolhe só ele; clicar no vazio solta.
        b.press(CGPoint(x: 200, y: 500), time: 0); b.release(CGPoint(x: 200, y: 500))
        XCTAssertEqual(b.selection, [b.strokes[2].id])
        let pb = NSPasteboard(name: .init("lousa-teste-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        XCTAssertTrue(b.copySelection(to: pb))
        XCTAssertNotNil(pb.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
        b.paste(from: pb); b.paste(from: pb)
        XCTAssertEqual(b.strokes.count, 5)
        XCTAssertNotEqual(b.strokes[3].bounds.midY, b.strokes[4].bounds.midY)
        b.selectAll(nil)
        XCTAssertEqual(b.selection.count, 5)
        XCTAssertTrue(b.press(key: "", code: 53))
        XCTAssertTrue(b.selection.isEmpty)
        XCTAssertFalse(b.press(key: "", code: 53), "sem nada para soltar, Esc segue adiante")
    }

    func testHoldStraightensAndDragResizes() {
        let b = board()
        let corners = [(200, 200), (400, 204), (398, 330), (202, 328), (201, 206)].map { CGPoint(x: $0.0, y: $0.1) }
        b.press(corners[0], time: 0)
        let path = BoardPath.resample(corners, count: 200)
        for (i, p) in path.enumerated() { b.drag(p, time: Double(i) * 0.008) }
        // O relógio de verdade: 0,5 s parado.
        RunLoop.main.run(until: Date() + 0.65)
        b.drag(CGPoint(x: 202, y: 207), time: 3)
        b.release(CGPoint(x: 202, y: 207))
        XCTAssertEqual(b.strokes.last?.figure?.kind, .rectangle, "não virou retângulo")
        XCTAssertEqual(b.strokes.last?.shape.straight, true)

        b.press(CGPoint(x: 500, y: 500), time: 0)
        for i in 1...50 { b.drag(CGPoint(x: 500 + CGFloat(i) * 3, y: 501), time: Double(i) * 0.008) }
        b.straightenNow()
        b.drag(CGPoint(x: 700, y: 600), time: 3)
        b.release(CGPoint(x: 700, y: 600))
        let end = b.strokes.last!.shape.points.last!
        XCTAssertEqual(end.x, 700, accuracy: 1); XCTAssertEqual(end.y, 599, accuracy: 2)
        b.undo(nil)
        XCTAssertEqual(b.strokes.count, 1, "traço e forma são um passo só")
    }

    func testKeysAndMenu() {
        let b = board()
        for (k, t) in [("m", BoardTool.marker), ("3", .eraser), ("v", .select), ("1", .pen)] { XCTAssertTrue(b.press(key: k, code: 0)); XCTAssertEqual(b.tool, t) }
        XCTAssertTrue(b.press(key: "]", code: 0)); XCTAssertEqual(b.lineWidth, 6)
        XCTAssertTrue(b.press(key: "[", code: 0)); XCTAssertEqual(b.lineWidth, 4)
        XCTAssertFalse(b.press(key: "k", code: 0))
        let undo = NSMenuItem(title: "", action: #selector(BoardCanvas.undo(_:)), keyEquivalent: "")
        XCTAssertFalse(b.validateMenuItem(undo))
        draw(b, line(100))
        XCTAssertTrue(b.validateMenuItem(undo))
        // Espaço segurado move em vez de desenhar.
        XCTAssertTrue(b.press(key: " ", code: 49))
        draw(b, [CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 130)])
        XCTAssertEqual(b.strokes.count, 1)
        XCTAssertEqual(b.origin, CGPoint(x: -50, y: -30))
    }

    func testCameraActions() {
        let b = board()
        var moves = 0
        b.onCamera = { moves += 1 }
        draw(b, [CGPoint(x: -3000, y: 0), CGPoint(x: 4000, y: 2000)])
        b.zoomIn(); XCTAssertEqual(b.zoom, 1.25, accuracy: 1e-9)
        b.resetZoom(); XCTAssertEqual(b.zoom, 1, accuracy: 1e-9)
        let here = b.camera
        b.toggleFit()
        XCTAssertTrue(b.camera.visible(b.bounds.size).contains(b.contentBounds))
        b.toggleFit()
        XCTAssertTrue(b.camera.isNear(here), "o segundo toque volta")
        for _ in 0..<40 { b.zoomOut() }
        XCTAssertEqual(b.zoom, 0.1, accuracy: 1e-9)
        XCTAssertGreaterThan(moves, 4)
    }

    // MARK: Arquivo

    func testSaveAndReopen() throws {
        let b = board(file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        b.ink = .pink
        draw(b, [CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 300), CGPoint(x: 400, y: 120)])
        b.tool = .marker; b.ink = .yellow
        draw(b, line(400))
        b.tool = .select; b.selectAll(nil)
        draw(b, [CGPoint(x: 200, y: 400), CGPoint(x: 233, y: 417)])
        b.zoomIn()
        b.save()
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["lousa.json"], "sobrou arquivo temporário")
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(contentsOf: file)))

        let c = board(file)
        XCTAssertEqual(c.camera, b.camera)
        XCTAssertEqual(c.strokes.count, 2)
        XCTAssertFalse(c.canUndo)
        for (x, y) in zip(b.strokes, c.strokes) {
            XCTAssertEqual(x.shape.ink, y.shape.ink); XCTAssertEqual(x.shape.isMarker, y.shape.isMarker); XCTAssertEqual(x.shape.width, y.shape.width)
            XCTAssertEqual(x.shape.points.count, y.shape.points.count)
            for (p, q) in zip(x.shape.points, y.shape.points) {
                XCTAssertEqual(p.x + x.offset.dx, q.x + y.offset.dx, accuracy: 0.021)
                XCTAssertEqual(p.y + x.offset.dy, q.y + y.offset.dy, accuracy: 0.021)
                XCTAssertEqual(p.w, q.w, accuracy: 0.006)
            }
        }
    }

    func testSavesByItselfAfterAWhile() throws {
        let b = board(file)
        draw(b, line(100))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let limit = Date() + 5
        while Date() < limit, !FileManager.default.fileExists(atPath: file.path) { RunLoop.main.run(until: Date() + 0.05) }
        XCTAssertEqual(try BoardFile.decode(Data(contentsOf: file)).strokes.count, 1)
    }

    func testBrokenOrNewerFileIsNeverOverwritten() throws {
        for (i, text) in ["{\"v\":1,\"camera\":[0,0", "{\"v\":99,\"mundo\":\"novo\"}", "", "{\"v\":1,\"camera\":[0,0,1],\"strokes\":[{\"k\":\"pen\",\"c\":\"roxo\",\"w\":4,\"p\":[0,0,100]}]}"].enumerated() {
            let url = folder.appendingPathComponent("caso-\(i).json")
            try Data(text.utf8).write(to: url)
            let b = board(url)
            XCTAssertTrue(b.isEmpty)
            b.save()
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text, "abrir e fechar não mexe no arquivo")
            draw(b, line(100)); b.save()
            draw(b, line(200)); b.save()
            XCTAssertEqual(try BoardFile.decode(Data(contentsOf: url)).strokes.count, 2)
            let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("caso-\(i)-copia-") }
            XCTAssertEqual(copies.count, 1)
            XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(copies[0]), encoding: .utf8), text)
        }
        // Sem permissão de leitura não dá nem para copiar: não grava.
        let shut = folder.appendingPathComponent("fechado.json")
        try Data("{}".utf8).write(to: shut)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: shut.path)
        let b = board(shut)
        draw(b, line(100)); b.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: shut.path)
        XCTAssertEqual(try String(contentsOf: shut, encoding: .utf8), "{}")
    }

    func testAnotherWindowsFileIsKeptAside() throws {
        let a = board(file), b = board(file)
        draw(a, line(100)); a.save()
        draw(b, line(200)); draw(b, line(300)); b.save()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("-copia-") }
        XCTAssertEqual(names.count, 1)
        XCTAssertEqual(try BoardFile.decode(Data(contentsOf: folder.appendingPathComponent(names[0]))).strokes.count, 1)
    }

    // MARK: Na tela

    /// A lousa sobre o fundo do Dot, como aparece na janela.
    private func snapshot(_ b: BoardCanvas) throws -> NSBitmapImageRep {
        let holder = NSView(frame: b.bounds)
        holder.wantsLayer = true
        holder.layer?.backgroundColor = Theme.canvas.cgColor
        holder.addSubview(b)
        b.surface.paintNow()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(b.bounds.width) * 2, pixelsHigh: Int(b.bounds.height) * 2, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = b.bounds.size
        holder.cacheDisplay(in: holder.bounds, to: rep)
        b.removeFromSuperview()
        return rep
    }
    private func light(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
        rep.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1
    }

    func testInkLandsWhereTheHandWas() throws {
        let b = board()
        b.lineWidth = 12
        draw(b, [CGPoint(x: 100, y: 120), CGPoint(x: 400, y: 120)])
        for camera in 0..<3 {
            if camera == 1 { b.zoomIn() }
            if camera == 2 { b.showAll(); for _ in 0..<6 { b.zoomOut() } }
            let rep = try snapshot(b), on = b.camera.view(CGPoint(x: 250, y: 120))
            XCTAssertGreaterThan(light(rep, on.x, on.y), 0.7, "câmera \(camera)")
            XCTAssertLessThan(light(rep, on.x, on.y + 40), 0.12)
            // Enquadrado, o traço fica no meio e o espelho cai nele mesmo.
            if camera < 2 { XCTAssertLessThan(light(rep, on.x, b.bounds.height - on.y), 0.12, "de cabeça para baixo") }
        }
    }

    func testMarkerDoesNotDarkenOverItselfAndStaysBehind() throws {
        let b = board()
        b.lineWidth = 6
        draw(b, [CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 500)])
        b.tool = .marker; b.ink = .yellow
        b.press(CGPoint(x: 100, y: 200), time: 0)
        let loop = [(100, 200), (500, 200), (500, 400), (200, 400), (200, 150)].map { CGPoint(x: $0.0, y: $0.1) }
        for (i, p) in BoardPath.resample(loop, count: 400).enumerated() { b.drag(p, time: Double(i) * 0.004) }
        // Durante o traço (camadas soltas) e depois (telhas), a mesma tinta.
        for live in [true, false] {
            if !live { b.release(CGPoint(x: 200, y: 150)) }
            let rep = try snapshot(b)
            let once = light(rep, 420, 200), twice = light(rep, 200, 200)
            XCTAssertGreaterThan(once, 0.25)
            XCTAssertEqual(once, twice, accuracy: 0.02, live ? "vivo" : "pronto")
            XCTAssertGreaterThan(light(rep, 300, 200), 0.85, "a caneta fica na frente")
        }
        // Traço longo e grande na imagem exportada, dando mais de uma volta: a mesma tinta no caminho todo.
        let c = board()
        c.tool = .marker; c.ink = .pink; c.lineWidth = 8
        func at(_ t: CGFloat) -> CGPoint { CGPoint(x: 500 + 300 * cos(t * 11), y: 350 + 220 * sin(t * 11)) }
        c.press(at(0), time: 0)
        for i in 1...600 { c.drag(at(CGFloat(i) / 600), time: Double(i) * 0.004) }
        c.release(at(1))
        let image = try XCTUnwrap(c.image()), whole = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let box = c.contentBounds.insetBy(dx: -32, dy: -32)
        let tones = (0..<200).map { i -> CGFloat in let p = at(CGFloat(i) / 200); return light(whole, p.x - box.minX, p.y - box.minY) }
        XCTAssertEqual(tones.min()!, tones.max()!, accuracy: 0.02)
        XCTAssertGreaterThan(tones.min()!, 0.25)
    }

    /// O vivo e as telhas têm de trocar sem deixar camada para trás.
    func testLiveLayersLeaveWhenTilesArrive() {
        let b = board()
        b.surface.isActive = true
        draw(b, line(100)); draw(b, line(200))
        XCTAssertEqual(b.surface.floatCount, 2, "até a telha chegar, o traço continua à vista")
        let limit = Date() + 5
        while Date() < limit, b.surface.floatCount > 0 { RunLoop.main.run(until: Date() + 0.01) }
        XCTAssertEqual(b.surface.floatCount, 0)
        b.selectAll(nil)
        draw(b, [CGPoint(x: 200, y: 150), CGPoint(x: 300, y: 250)])
        while Date() < limit, b.surface.sheets.count > 1 { RunLoop.main.run(until: Date() + 0.01) }
        XCTAssertEqual(b.surface.sheets.count, 1)
        // Parada, a lousa não pinta nada.
        RunLoop.main.run(until: Date() + 0.4)
        let paints = b.surface.paints
        RunLoop.main.run(until: Date() + 0.4)
        XCTAssertEqual(b.surface.paints, paints)
        b.surface.isActive = false
    }

    // MARK: Desempenho

    private func crowded(_ count: Int, in size: CGSize) -> BoardCanvas {
        let inks = BoardInk.allCases
        let strokes = (0..<count).map { i -> BoardStroke in
            let x = CGFloat((i * 7919) % 1000) / 1000 * size.width, y = CGFloat((i * 104729) % 997) / 997 * size.height
            let a = CGFloat(i % 63) / 10
            let pen = BoardInkTests.pen(0.35) { t in CGPoint(x: x + 90 * t * cos(a) + 14 * sin(t * 17), y: y + 90 * t * sin(a) + 14 * cos(t * 13)) }
            return BoardStroke(id: i + 1, shape: BoardGeometry(isMarker: i % 25 == 0, ink: inks[i % inks.count], width: i % 25 == 0 ? 20 : 4, points: pen.finished(width: 4)))
        }
        try? BoardFile(strokes: strokes).encode().write(to: file)
        let b = BoardCanvas(file: file)
        b.setFrameSize(NSSize(width: size.width, height: size.height))
        return b
    }

    func testCostPerPointWithFiveThousandStrokes() throws {
        let size = CGSize(width: 1728, height: 1080)
        let start = Date()
        let b = crowded(5000, in: size)
        let bytes = try Data(contentsOf: file).count
        let t0 = Date(); _ = try BoardFile.decode(Data(contentsOf: file)); let decode = Date().timeIntervalSince(t0)
        let t1 = Date(); _ = BoardFile(strokes: b.strokes).encode(); let first = Date().timeIntervalSince(t1)
        let t2 = Date(); _ = BoardFile(strokes: b.strokes).encode(); let again = Date().timeIntervalSince(t2)
        b.surface.paintNow()
        let full = b.surface.lastPaint
        func ms(_ s: Double) -> String { String(format: "%.3f ms", s * 1000) }
        print("preparo \(Int(Date().timeIntervalSince(start) * 1000)) ms; arquivo \(bytes / 1024) KB, abrir \(ms(decode)), gravar \(ms(first)) e de novo \(ms(again)); telhas \(b.surface.tileCount)")
        print("última leva: \(full.tiles) telhas em \(ms(full.seconds))")

        // Um traço longo: 4.000 pontos. O custo do fim é o mesmo do começo.
        func stroke(_ b: BoardCanvas) -> [Double] {
            var cost: [Double] = []
            b.press(CGPoint(x: 100, y: 500), time: 0)
            for i in 1...4000 {
                let t = CGFloat(i) / 4000, p = CGPoint(x: 100 + 1500 * t + 60 * sin(t * 160), y: 500 + 300 * sin(t * 60))
                let s = CACurrentMediaTime()
                b.drag(p, time: Double(i) * 0.004)
                CATransaction.flush()
                cost.append(CACurrentMediaTime() - s)
            }
            b.release(CGPoint(x: 1600, y: 500))
            return cost
        }
        func report(_ name: String, _ c: [Double]) -> Double {
            let s = c.sorted(), mid = s[s.count / 2]
            print("\(name): mediana \(ms(mid)), p99 \(ms(s[s.count * 99 / 100])), pior \(ms(s.last!)); início \(ms(c.prefix(500).reduce(0, +) / 500)), fim \(ms(c.suffix(500).reduce(0, +) / 500))")
            return mid
        }
        let empty = board()
        empty.setFrameSize(size)
        _ = report("ponto, lousa vazia", stroke(empty))
        let full5k = report("ponto, 5.000 traços", stroke(b))
        XCTAssertLessThan(full5k, 0.002, "um quadro a 120 Hz tem 8,3 ms")
        b.surface.paintNow()
        print("telhas do traço longo: \(b.surface.lastPaint.tiles) em \(ms(b.surface.lastPaint.seconds))")

        draw(b, line(300)); b.surface.paintNow()
        print("telhas de um traço curto: \(b.surface.lastPaint.tiles) em \(ms(b.surface.lastPaint.seconds))")
        var pan: [Double] = []
        for i in 0..<200 {
            let s = CACurrentMediaTime()
            b.surface.look(b.camera.panned(CGVector(dx: CGFloat(i % 20) * 0.5, dy: 0)), size: size)
            pan.append(CACurrentMediaTime() - s)
        }
        _ = report("mover a câmera", pan + pan + pan)
        for z in [0.1, 0.5, 2, 8] as [CGFloat] {
            b.surface.look(BoardCamera(origin: .zero, zoom: z), size: size)
            let s = CACurrentMediaTime()
            b.surface.paintNow()
            print("tela inteira em zoom \(z): \(ms(CACurrentMediaTime() - s)) (até a volta de fora)")
        }
        b.tool = .eraser
        let s = CACurrentMediaTime()
        b.press(CGPoint(x: 800, y: 500), time: 0)
        print("borracha, um toque: \(ms(CACurrentMediaTime() - s))")
        b.release(CGPoint(x: 800, y: 500))
    }

    // MARK: Para olhar

    /// Com `DOT_RENDER=<pasta>`: uma lousa de exemplo em PNG.
    func testRenderBoard() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        let b = board()
        func save(_ name: String) throws {
            try snapshot(b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent("lousa-\(name).png"))
        }
        func curve(_ seconds: Double, _ f: (CGFloat) -> CGPoint) {
            let n = Int(seconds * 240)
            b.press(f(0), time: 0)
            for i in 1...n { b.drag(f(CGFloat(i) / CGFloat(n)), time: Double(i) / 240) }
            b.release(f(1))
        }
        // Caligrafia: laços, com a velocidade mudando a espessura.
        for (i, ink) in BoardInk.allCases.enumerated() {
            b.ink = ink
            b.lineWidth = [2, 3, 4, 6, 8, 12][i]
            let y = 70 + CGFloat(i) * 62
            curve(1.2) { t in CGPoint(x: 50 + 330 * t + 22 * sin(t * 44), y: y + 20 * cos(t * 44) * (0.6 + 0.4 * sin(t * 9))) }
        }
        b.ink = .white; b.lineWidth = 6
        curve(0.25) { t in CGPoint(x: 430 + 200 * t, y: 80 + 60 * t * t) }
        curve(2.0) { t in CGPoint(x: 430 + 200 * t, y: 130 + 60 * t * t) }
        for i in 0..<5 { b.press(CGPoint(x: 440 + CGFloat(i) * 24, y: 230), time: 0); b.release(CGPoint(x: 440 + CGFloat(i) * 24, y: 230)) }
        // Quinas e curva apertada.
        draw(b, [CGPoint(x: 430, y: 330), CGPoint(x: 470, y: 260), CGPoint(x: 510, y: 330), CGPoint(x: 550, y: 260), CGPoint(x: 590, y: 330)])
        // Formas seguradas no fim.
        func held(_ p: [CGPoint]) {
            b.press(p[0], time: 0)
            for (i, q) in BoardPath.resample(p, count: 150).enumerated() {
                b.drag(CGPoint(x: q.x + 1.5 * sin(CGFloat(i) / 5), y: q.y + 1.5 * cos(CGFloat(i) / 7)), time: Double(i) * 0.008)
            }
            b.straightenNow(); b.release(p.last!)
        }
        b.lineWidth = 4; b.ink = .blue
        held([(700, 60), (900, 64), (897, 170), (703, 168), (702, 66)].map { CGPoint(x: $0.0, y: $0.1) })
        b.ink = .green
        held((0...60).map { CGPoint(x: 800 + 90 * cos(CGFloat($0) / 60 * 6.3), y: 280 + 60 * sin(CGFloat($0) / 60 * 6.3)) })
        b.ink = .orange
        held([CGPoint(x: 700, y: 390), CGPoint(x: 910, y: 396)])
        // Marca-texto por cima e cruzando.
        b.tool = .marker; b.ink = .yellow
        curve(0.8) { t in CGPoint(x: 440 + 190 * t, y: 295 + 4 * sin(t * 9)) }
        b.ink = .pink
        curve(1.2) { t in CGPoint(x: 560 + 90 * cos(t * 7.5), y: 530 + 60 * sin(t * 7.5)) }
        try save("1-tudo")
        b.tool = .select
        draw(b, [(680, 40), (930, 40), (930, 350), (680, 350), (680, 44)].map { CGPoint(x: $0.0, y: $0.1) })
        try save("2-selecao")
        draw(b, [CGPoint(x: 800, y: 100), CGPoint(x: 780, y: 380)], modifiers: .option)
        try save("3-duplicado")
        _ = b.press(key: "", code: 53)
        b.surface.look(BoardCamera(origin: CGPoint(x: 425, y: 250), zoom: 8), size: b.bounds.size)
        try save("4-perto")
        b.surface.look(BoardCamera(origin: CGPoint(x: -2000, y: -1500), zoom: 0.2), size: b.bounds.size)
        try save("5-longe")
        let png = try XCTUnwrap(b.image()?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("lousa-6-exportada.png"))
    }
}
