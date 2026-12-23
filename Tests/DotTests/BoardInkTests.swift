import AppKit
import XCTest
@testable import Dot

/// A conta da tinta: traço, contorno, formas e câmera.
final class BoardInkTests: XCTestCase {
    /// Traço como a mão faz: um ponto a cada 4 ms ao longo de `path` (0…1).
    static func pen(_ seconds: Double, zoom: CGFloat = 1, uniform: Bool = false, _ path: (CGFloat) -> CGPoint) -> BoardPen {
        let n = max(2, Int(seconds / 0.004))
        var pen = BoardPen(at: path(0), time: 0, zoom: zoom, uniform: uniform)
        for i in 1...n { pen.add(path(CGFloat(i) / CGFloat(n)), time: Double(i) * 0.004) }
        return pen
    }

    func testTipStaysUnderTheCursorAndSettledPointsDoNotMove() {
        var pen = BoardPen(at: .zero, time: 0, zoom: 1)
        var before: [BoardPoint] = []
        for i in 1...300 {
            let p = CGPoint(x: CGFloat(i) * 2.3, y: 60 * sin(CGFloat(i) / 20))
            pen.add(p, time: Double(i) * 0.008)
            let end = pen.points.last!
            XCTAssertEqual(hypot(end.x - p.x, end.y - p.y), 0, accuracy: 1e-9, "a ponta ficou para trás")
            XCTAssertEqual(Array(pen.settled.prefix(before.count)), before)
            XCTAssertLessThan(pen.tail.count, 20)
            before = pen.settled
        }
        XCTAssertGreaterThan(before.count, 250)
    }

    func testSmoothingRemovesPixelStepsWithoutShrinkingCurves() {
        // Mouse devagar: posições inteiras. A tremida da grade some.
        let slope = Self.pen(2) { t in CGPoint(x: (t * 200).rounded(), y: (t * 60).rounded()) }
        for p in slope.points.dropFirst(12).dropLast(12) {
            XCTAssertLessThan(abs(p.y - p.x * 0.3) / hypot(1, 0.3), 0.35)
        }
        // Volta rápida, com poucos pontos: o círculo não encolhe.
        var fast = BoardPen(at: CGPoint(x: 60, y: 0), time: 0, zoom: 1)
        for i in 1...16 { let a = CGFloat(i) / 16 * 2 * .pi; fast.add(CGPoint(x: 60 * cos(a), y: 60 * sin(a)), time: Double(i) * 0.008) }
        for p in fast.points { XCTAssertEqual(hypot(p.x, p.y), 60, accuracy: 0.5) }
    }

    func testWidthFollowsSpeedAndPressure() {
        let slow = Self.pen(2) { CGPoint(x: $0 * 200, y: 0) }, fast = Self.pen(0.1) { CGPoint(x: $0 * 400, y: 0) }
        XCTAssertGreaterThan(slow.points[150].w, fast.points.last!.w * 1.4)
        XCTAssertGreaterThan(fast.points.last!.w, 0.4)
        var soft = BoardPen(at: .zero, time: 0, pressure: 0.1, zoom: 1), hard = BoardPen(at: .zero, time: 0, pressure: 1, zoom: 1)
        for i in 1...40 {
            soft.add(CGPoint(x: i * 3, y: 0), time: Double(i) * 0.008, pressure: 0.1)
            hard.add(CGPoint(x: i * 3, y: 0), time: Double(i) * 0.008, pressure: 1)
        }
        XCTAssertGreaterThan(hard.points[20].w, soft.points[20].w * 2.5)
        // A espessura muda aos poucos, sem degrau.
        for pen in [slow, fast, soft, hard] {
            let p = pen.points
            for i in 1..<p.count { XCTAssertLessThan(abs(p[i].w - p[i - 1].w), 0.18) }
        }
        XCTAssertTrue(Self.pen(0.5, uniform: true) { CGPoint(x: $0 * 300, y: 0) }.points.allSatisfy { abs($0.w - 1) < 1e-9 })
    }

    func testClickIsARoundDot() {
        let pen = BoardPen(at: CGPoint(x: 5, y: 5), time: 0, zoom: 1)
        let g = BoardGeometry(isMarker: false, ink: .white, width: 10, points: pen.finished(width: 10))
        XCTAssertEqual(g.points.count, 1)
        let box = g.path(scale: 1).boundingBoxOfPath
        XCTAssertEqual(box.width, box.height, accuracy: 0.01)
        XCTAssertGreaterThan(box.width, 10)
        XCTAssertEqual(box.midX, 5, accuracy: 0.01)
    }

    /// O contorno cobre todo o eixo, sem buraco, mesmo com quina, laço e curva mais fechada que a caneta.
    func testOutlineHasNoHoles() {
        let paths: [(String, (CGFloat) -> CGPoint)] = [
            ("espiral fechada", { t in CGPoint(x: (3 + 20 * t) * cos(t * 30), y: (3 + 20 * t) * sin(t * 30)) }),
            ("vai e volta", { t in CGPoint(x: 80 * abs(sin(t * 9)), y: t * 20) }),
            ("oito", { t in CGPoint(x: 40 * sin(t * 6.3), y: 30 * sin(t * 12.6)) }),
        ]
        for (name, f) in paths {
            for zoom in [0.25, 1, 6] as [CGFloat] {
                let points = Self.pen(0.8, zoom: zoom, f).finished(width: 14)
                let g = BoardGeometry(isMarker: false, ink: .white, width: 14, points: points)
                let path = g.path(scale: zoom)
                for q in BoardPath.flatten(points, straight: false, tolerance: 0.05) {
                    for a in stride(from: 0, to: 2 * CGFloat.pi, by: .pi / 4) {
                        let r = q.w * 7 * 0.8
                        XCTAssertTrue(path.contains(CGPoint(x: q.x + r * cos(a), y: q.y + r * sin(a)), using: .winding), "\(name): buraco")
                    }
                }
                XCTAssertTrue(g.bounds.insetBy(dx: -0.3, dy: -0.3).contains(path.boundingBoxOfPath), name)
            }
        }
    }

    func testStoredStrokeKeepsTheShapeWithFewPoints() {
        let pen = Self.pen(1.5) { t in CGPoint(x: 400 * t + 20 * sin(t * 40), y: 90 * sin(t * 14)) }
        let kept = pen.finished(width: 4), curve = BoardPath.flatten(kept, straight: false, tolerance: 0.02)
        XCTAssertLessThan(kept.count * 3, pen.points.count * 2)
        for p in pen.points {
            let d = zip(curve, curve.dropFirst()).map { BoardPath.distance(p.point, $0.point, $1.point) }.min()!
            XCTAssertLessThan(d, 0.3, "guardar mudou o traço à vista")
        }
    }

    // MARK: Formas

    /// Tremida de mão, sempre a mesma.
    private func shaky(_ t: CGFloat, _ k: CGFloat) -> CGPoint {
        CGPoint(x: k * (sin(t * 37) + 0.6 * sin(t * 91 + 1)), y: k * (cos(t * 41) + 0.6 * sin(t * 77 + 2)))
    }
    private func recognize(_ corners: [CGPoint], shake: CGFloat = 1.2) -> BoardShape? {
        let p = BoardPath.resample(corners, count: 160)
        return BoardShape.recognize(p.enumerated().map { i, q in
            let s = shaky(CGFloat(i) / 160, shake); return CGPoint(x: q.x + s.x, y: q.y + s.y)
        })
    }
    private func curve(_ f: (CGFloat) -> CGPoint) -> [CGPoint] { (0...120).map { f(CGFloat($0) / 120) } }

    func testRecognizesLineRectangleAndEllipse() throws {
        guard case .line(let a, let b)? = recognize([.zero, CGPoint(x: 200, y: 4)]) else { return XCTFail("linha") }
        XCTAssertEqual(a.y, b.y, "quase na horizontal, fica na horizontal")
        guard case .line? = recognize([.zero, CGPoint(x: 90, y: 120)]) else { return XCTFail("diagonal") }

        for (w, h) in [(160, 100), (90, 95), (300, 80)] as [(CGFloat, CGFloat)] {
            // Fecha com folga, como na mão.
            guard case .rectangle(let r)? = recognize([.zero, CGPoint(x: w, y: 3), CGPoint(x: w + 2, y: h), CGPoint(x: -2, y: h - 2), CGPoint(x: 1, y: 6)])
            else { return XCTFail("retângulo \(w)×\(h)") }
            XCTAssertEqual(r.angle, 0)
            XCTAssertEqual(r.size.width, w, accuracy: 8)
            XCTAssertEqual(r.size.height, h, accuracy: 8)
        }
        let turned = [(0, 0), (150, 80), (110, 155), (-40, 75), (0, 2)].map { CGPoint(x: $0.0, y: $0.1) }
        guard case .rectangle(let r)? = recognize(turned) else { return XCTFail("retângulo girado") }
        XCTAssertNotEqual(r.angle, 0)

        guard case .ellipse(let c)? = recognize(curve { t in CGPoint(x: 60 * cos(t * 6.4 + 1), y: 57 * sin(t * 6.4 + 1)) }) else { return XCTFail("círculo") }
        XCTAssertEqual(c.size.width, c.size.height, "quase círculo vira círculo")
        guard case .ellipse(let e)? = recognize(curve { t in CGPoint(x: 120 * cos(t * 6.1), y: 50 * sin(t * 6.1)) }) else { return XCTFail("elipse") }
        XCTAssertEqual(e.size.width, 240, accuracy: 12)
        XCTAssertEqual(e.size.height, 100, accuracy: 10)
    }

    func testWritingAndScribblesStayAsTheyAre() {
        func p(_ v: [(CGFloat, CGFloat)], _ k: CGFloat = 1) -> [CGPoint] { v.map { CGPoint(x: $0.0 * k, y: $0.1 * k) } }
        var samples: [(String, [CGPoint])] = [
            ("L", p([(0, 0), (0, 80), (50, 80)])), ("V", p([(0, 0), (30, 80), (60, 0)])), ("Z", p([(0, 0), (60, 0), (0, 80), (60, 80)])),
            ("N", p([(0, 80), (0, 0), (50, 80), (50, 0)])), ("M", p([(0, 80), (10, 0), (40, 60), (70, 0), (80, 80)])),
            ("triângulo", p([(0, 100), (60, 0), (120, 100), (2, 98)])), ("visto", p([(0, 40), (20, 70), (90, 0)])),
            ("C", curve { t in CGPoint(x: 40 * cos(0.8 + t * 4.7), y: 50 * sin(0.8 + t * 4.7)) }),
            ("U", curve { t in t < 0.3 ? CGPoint(x: 0, y: t * 200) : t > 0.7 ? CGPoint(x: 50, y: (1 - t) * 200) : CGPoint(x: 25 - 25 * cos((t - 0.3) / 0.4 * .pi), y: 60 + 25 * sin((t - 0.3) / 0.4 * .pi)) }),
            ("S", curve { t in CGPoint(x: 30 * sin(t * 6.28), y: 100 * t) }),
            ("8", curve { t in CGPoint(x: 30 * sin(t * 12.56), y: 60 * cos(t * 6.28)) }),
            ("6", curve { t in t < 0.4 ? CGPoint(x: 30 - 30 * sin(t / 0.4 * 1.57), y: t * 200) : CGPoint(x: 25 - 25 * cos((t - 0.4) / 0.6 * 6.28), y: 80 + 25 * sin((t - 0.4) / 0.6 * 6.28)) }),
            ("e", curve { t in t < 0.25 ? CGPoint(x: -26 + 224 * t, y: 0) : CGPoint(x: 30 * cos((0.25 - t) * 7.2), y: 30 * sin((0.25 - t) * 7.2)) }),
            ("espiral", curve { t in CGPoint(x: 80 * t * cos(t * 19), y: 80 * t * sin(t * 19)) }),
            ("rabisco", curve { t in CGPoint(x: 100 * t + 40 * sin(t * 50), y: 30 * cos(t * 43)) }),
            ("hachura", curve { t in CGPoint(x: 60 * abs(sin(t * 20)), y: 60 * t) }),
            ("onda", curve { t in CGPoint(x: 200 * t, y: 18 * sin(t * 20)) }),
            ("estrela", p([(50, 0), (80, 95), (0, 36), (100, 36), (20, 95), (50, 2)])),
            ("D", [CGPoint(x: 0, y: 100)] + curve { t in CGPoint(x: 60 * sin(t * .pi), y: 50 - 50 * cos(t * .pi)) } + [CGPoint(x: 2, y: 98)]),
            ("coração", curve { t in let a = t * 6.28; return CGPoint(x: 48 * pow(sin(a), 3), y: -(39 * cos(a) - 15 * cos(2 * a) - 6 * cos(3 * a) - 3 * cos(4 * a))) }),
        ]
        // Um "o" no tamanho de letra continua sendo letra; um traço curtinho, também.
        samples.append(("o pequeno", curve { t in CGPoint(x: 15 * cos(t * 6.28), y: 17 * sin(t * 6.28)) }))
        samples.append(("hífen", p([(0, 0), (22, 1)])))
        for (name, s) in samples {
            for shake in [0.2, 1.2] as [CGFloat] { XCTAssertNil(recognize(s, shake: shake), "\(name) virou forma") }
        }
    }

    func testRecognitionFollowsTheScreenNotTheZoom() {
        let small = curve { t in CGPoint(x: 6 * cos(t * 6.28), y: 6 * sin(t * 6.28)) }
        XCTAssertNil(BoardShape.recognize(small))
        XCTAssertNotNil(BoardShape.recognize(small, zoom: 8))
    }

    func testDraggingAfterTheHoldResizesFromTheOppositeSide() {
        let box = BoardShape.Box(center: CGPoint(x: 50, y: 40), size: CGSize(width: 100, height: 80), angle: 0)
        guard case .rectangle(let r) = BoardShape.rectangle(box).dragged(from: CGPoint(x: 100, y: 80), to: CGPoint(x: 130, y: 90)) else { return XCTFail() }
        XCTAssertEqual(r.size, CGSize(width: 130, height: 90))
        XCTAssertEqual(r.center, CGPoint(x: 65, y: 45))
        guard case .rectangle(let k) = BoardShape.rectangle(box).dragged(from: CGPoint(x: 100, y: 80), to: CGPoint(x: 150, y: 80), proportional: true) else { return XCTFail() }
        XCTAssertEqual(k.size.width / k.size.height, 1.25, accuracy: 1e-6)
    }

    // MARK: Borracha

    func testEraserTouchesInkNotTheBox() {
        let ring = BoardStroke(id: 1, shape: BoardGeometry(isMarker: false, ink: .white, width: 4, points: BoardShape.ellipse(.init(center: .zero, size: CGSize(width: 200, height: 200), angle: 0)).points))
        XCTAssertFalse(ring.touches(from: .zero, to: CGPoint(x: 10, y: 0), radius: 9), "o miolo do círculo é vazio")
        XCTAssertTrue(ring.touches(from: CGPoint(x: 90, y: 0), to: CGPoint(x: 90, y: 0), radius: 9))
        XCTAssertTrue(ring.touches(from: .zero, to: CGPoint(x: 400, y: 0), radius: 1), "gesto rápido passa por cima sem parar")
        let moved = ring.moved(by: CGVector(dx: 1000, dy: 0))
        XCTAssertFalse(moved.touches(from: CGPoint(x: 90, y: 0), to: CGPoint(x: 90, y: 0), radius: 9))
        XCTAssertTrue(moved.touches(from: CGPoint(x: 1100, y: 0), to: CGPoint(x: 1100, y: 0), radius: 1))
        let dot = BoardStroke(id: 2, shape: BoardGeometry(isMarker: false, ink: .white, width: 4, points: [BoardPoint(x: 0, y: 0)]))
        XCTAssertTrue(dot.touches(from: CGPoint(x: 5, y: 0), to: CGPoint(x: 5, y: 0), radius: 4))
        XCTAssertFalse(dot.touches(from: CGPoint(x: 9, y: 0), to: CGPoint(x: 9, y: 0), radius: 4))
    }

    // MARK: Câmera

    func testCameraRoundTripAndAnchoredZoom() {
        let c = BoardCamera(origin: CGPoint(x: -312.5, y: 88), zoom: 2.4), p = CGPoint(x: 431, y: 207)
        let back = c.view(c.board(p))
        XCTAssertEqual(back.x, p.x, accuracy: 1e-9); XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
        for z in [0.01, 0.1, 1, 8, 90] as [CGFloat] {
            let n = c.zoomed(to: z, at: p), q = n.board(p)
            XCTAssertTrue(BoardCamera.range.contains(n.zoom))
            XCTAssertEqual(q.x, c.board(p).x, accuracy: 1e-6); XCTAssertEqual(q.y, c.board(p).y, accuracy: 1e-6)
            // No meio da animação o ponto embaixo do cursor também não anda.
            let mid = c.interpolated(to: n, 0.4).board(p)
            XCTAssertEqual(mid.x, c.board(p).x, accuracy: 1e-3); XCTAssertEqual(mid.y, c.board(p).y, accuracy: 1e-3)
        }
        XCTAssertEqual(c.panned(CGVector(dx: 24, dy: 0)).origin.x, c.origin.x - 10, accuracy: 1e-9)
        let r = CGRect(x: 1000, y: -500, width: 4000, height: 900), f = BoardCamera.fitting(r, in: CGSize(width: 800, height: 600), insets: NSEdgeInsets(top: 40, left: 40, bottom: 40, right: 40))
        XCTAssertTrue(f.visible(CGSize(width: 800, height: 600)).contains(r))
    }
}
