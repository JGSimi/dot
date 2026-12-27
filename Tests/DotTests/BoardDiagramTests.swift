import AppKit
import XCTest
@testable import Dot

final class BoardDiagramTests: XCTestCase {
    private func board() -> BoardCanvas {
        let b = BoardCanvas(file: nil)
        b.setFrameSize(NSSize(width: 1000, height: 700))
        return b
    }

    func testModelsAreEditableAndRoundTripWithoutOverwriting() throws {
        let b = board()
        for diagram in BoardDiagram.allCases {
            let previous = b.contentBounds
            let start = b.strokes.count
            b.insertDiagram(diagram)
            let added = b.strokes.dropFirst(start)
            XCTAssertEqual(added.count, diagram.nodes.count * 2 - 1)
            XCTAssertFalse(added.contains { previous.intersects($0.bounds) })
            XCTAssertEqual(added.compactMap { $0.figure?.label }, diagram.nodes.map(\.label))
            let saved = try BoardFile.decode(BoardFile(strokes: b.strokes).encode())
            for w in saved.strokes.compactMap(\.wire) {
                let source = try XCTUnwrap(saved.strokes.first { $0.id == w.from.id })
                let target = try XCTUnwrap(saved.strokes.first { $0.id == w.to.id })
                XCTAssertTrue(source.ports.contains { $0.point == w.from.point })
                XCTAssertTrue(target.ports.contains { $0.point == w.to.point })
            }
            b.undo(nil)
            XCTAssertEqual(b.strokes.count, start)
            b.redo(nil)
        }
    }

    func testClickPortAddsOneLinkedShapeAndEscapeCancels() throws {
        let b = board()
        b.tool = .rectangle
        let p = CGPoint(x: 300, y: 200)
        b.press(p, time: 0)
        b.release(p)
        let port = try XCTUnwrap(b.handles(for: b.strokes[0]).first { $0.0 == .port(1) }?.1)
        b.press(port, time: 1)
        _ = b.press(key: "", code: 53)
        XCTAssertEqual(b.strokes.count, 1)
        b.press(port, time: 2)
        b.release(port)
        XCTAssertEqual(b.strokes.count, 3)
        let w = try XCTUnwrap(b.strokes.last?.wire)
        XCTAssertEqual(w.to.id, b.selection.first)
        XCTAssertEqual(w.from.id, b.strokes[0].id)
        XCTAssertTrue(b.press(key: "", code: 124, shift: true))
        XCTAssertEqual(b.strokes.last?.wire?.to.point.x, w.to.point.x + 10)
        b.undo(nil)
        b.undo(nil)
        XCTAssertEqual(b.strokes.count, 1)
    }

    func testArrangeAndDuplicateKeepInternalConnections() throws {
        let b = board()
        b.insertDiagram(.flow)
        let ids = Set(b.strokes.prefix(3).map(\.id))
        b.select([b.strokes[1].id])
        _ = b.press(key: "", code: 125, shift: true)
        _ = b.press(key: "", code: 124, shift: true)
        b.select(ids)
        b.arrange(.center)
        b.arrange(.across)
        let r = b.strokes.prefix(3).map(\.frame)
        XCTAssertEqual(r[0].midY, r[1].midY)
        XCTAssertEqual(r[1].minX - r[0].maxX, r[2].minX - r[1].maxX)
        XCTAssertEqual(b.strokes[3].wire?.to.point.x, r[1].minX)
        b.duplicateSelection()
        XCTAssertEqual(b.selection.count, 5)
        for w in b.strokes.suffix(5).compactMap(\.wire) {
            XCTAssertTrue(b.selection.contains(try XCTUnwrap(w.from.id)))
            XCTAssertTrue(b.selection.contains(try XCTUnwrap(w.to.id)))
        }
        b.undo(nil)
        XCTAssertEqual(b.strokes.count, 5)
    }

    func testGuidesSnapInScreenPointsAndCanBeBypassed() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 70)
        let guides = BoardGuides(frame: rect, targets: [rect.offsetBy(dx: 300, dy: 20)], zoom: 2)
        let delta = CGVector(dx: 125, dy: 18)
        XCTAssertEqual(guides.snap(delta, enabled: true), CGVector(dx: 125, dy: 20))
        XCTAssertEqual(guides.snap(delta, enabled: false), delta)
        XCTAssertNil(guides.layer.path)
        XCTAssertEqual(guides.snap(CGVector(dx: 125, dy: 17), enabled: true).dy, 17)
    }

    func testConvertKeepsLabelAndReattachesBothWires() {
        let b = board()
        b.insertDiagram(.flow)
        let before = b.strokes[1]
        b.select([before.id])
        b.convertFigure(to: .triangle)
        XCTAssertEqual(b.selectedKind, .triangle)
        XCTAssertEqual(before.figure?.label, b.strokes[1].figure?.label)
        let ports = b.strokes[1].ports.map(\.point)
        XCTAssertTrue(ports.contains(b.strokes[3].wire!.to.point))
        XCTAssertTrue(ports.contains(b.strokes[4].wire!.from.point))
        b.undo(nil)
        XCTAssertEqual(b.strokes[1].figure, before.figure)
    }

    func testPlainTextPaste() {
        let b = board(), pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("Um\nDois", forType: .string)
        b.paste(from: pb)
        XCTAssertEqual(b.strokes.first?.text?.string, "Um\nDois")
        XCTAssertEqual(b.strokes.first?.frame.midX, 500)
        b.undo(nil)
        XCTAssertTrue(b.isEmpty)
    }

    @MainActor func testRenderDiagram() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        _ = NSApplication.shared
        let view = BoardView(frame: NSRect(x: 0, y: 0, width: 1054, height: 720), file: nil)
        view.layoutSubtreeIfNeeded()
        view.canvas.insertDiagram(.mind)
        for width in [1054, 474] {
            view.setFrameSize(NSSize(width: width, height: width == 474 ? 320 : 720))
            view.layoutSubtreeIfNeeded()
            view.canvas.showAll()
            view.canvas.surface.paintNow()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent("mapa-\(width).png"))
        }
    }
}
