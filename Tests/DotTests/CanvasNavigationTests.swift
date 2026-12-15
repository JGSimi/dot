import AppKit
import XCTest
@testable import Dot

private final class EventWindow: NSWindow {
    var clicks = 0
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { clicks += 1 }
        super.sendEvent(event)
    }
}

final class CanvasNavigationTests: XCTestCase {
    func testGestureKeepsDestinationThroughMomentumAndModifierChanges() {
        var gesture = CanvasScrollGesture()
        XCTAssertEqual(gesture.route(phase: .mayBegin, momentum: []) { .content }, .content)
        XCTAssertEqual(gesture.route(phase: .began, momentum: []) { .zoom }, .zoom)
        for phase: NSEvent.Phase in [.changed, .ended] {
            XCTAssertEqual(gesture.route(phase: phase, momentum: []) { .pan }, .zoom)
        }
        for momentum: NSEvent.Phase in [.began, .changed, .ended] {
            XCTAssertEqual(gesture.route(phase: [], momentum: momentum) { .content }, .zoom)
        }
        // O Magic Mouse começa direto em .began. A roda comum não tem fases.
        XCTAssertEqual(gesture.route(phase: .began, momentum: []) { .pan }, .pan)
        XCTAssertEqual(gesture.route(phase: .changed, momentum: []) { .content }, .pan)
        XCTAssertEqual(gesture.route(phase: [], momentum: []) { .content }, .content)
        XCTAssertEqual(gesture.route(phase: [], momentum: []) { .zoom }, .zoom)
    }

    func testFocusedContentOnlyReceivesUnmodifiedScroll() {
        XCTAssertEqual(CanvasScrollGesture.destination(modifiers: [], overFocusedBody: true), .content)
        XCTAssertEqual(CanvasScrollGesture.destination(modifiers: [], overFocusedBody: false), .pan)
        XCTAssertEqual(CanvasScrollGesture.destination(modifiers: .option, overFocusedBody: true), .pan)
        for flags: NSEvent.ModifierFlags in [.command, .control, [.command, .option]] {
            XCTAssertEqual(CanvasScrollGesture.destination(modifiers: flags, overFocusedBody: true), .zoom)
        }
    }

    func testWheelZoomIsReversibleAndBounded() {
        for precise in [true, false] {
            for delta: CGFloat in [0.1, 1, 12, 1000] {
                let a = CanvasScrollGesture.zoomFactor(delta: delta, precise: precise)
                let b = CanvasScrollGesture.zoomFactor(delta: -delta, precise: precise)
                XCTAssertGreaterThan(a, 1)
                XCTAssertLessThan(a, 1.4)
                XCTAssertEqual(a * b, 1, accuracy: 1e-10)
            }
        }
    }

    func testAnchorStaysUnderCursorThroughoutAnimation() {
        let anchor = NSPoint(x: 4723, y: 5212)
        let start = CanvasViewport(center: NSPoint(x: 5200, y: 5100), scale: 0.7)
        for scale: CGFloat in [0.2, 1, 2] {
            let end = start.zoomed(to: scale, at: anchor)
            for t: CGFloat in [0, 0.1, 0.5, 0.9, 1] {
                let frame = start.interpolated(to: end, fraction: t)
                XCTAssertEqual((anchor.x - frame.center.x) * frame.scale, (anchor.x - start.center.x) * start.scale, accuracy: 1e-8)
                XCTAssertEqual((anchor.y - frame.center.y) * frame.scale, (anchor.y - start.center.y) * start.scale, accuracy: 1e-8)
            }
        }
    }

    func testFeedbackOnlyOnNewAlignmentsAndDistinctCrossings() {
        var feedback = CanvasFeedback()
        XCTAssertFalse(feedback.alignment(x: nil, y: nil))
        XCTAssertTrue(feedback.alignment(x: 72, y: nil))
        XCTAssertFalse(feedback.alignment(x: 72, y: nil))
        XCTAssertTrue(feedback.alignment(x: 72, y: 144))
        XCTAssertFalse(feedback.alignment(x: nil, y: 144))
        XCTAssertTrue(feedback.alignment(x: nil, y: 192))
        XCTAssertFalse(feedback.crossedActualSize(from: 1, to: 0.8))
        XCTAssertTrue(feedback.crossedActualSize(from: 0.95, to: 1.01))
        XCTAssertFalse(feedback.crossedActualSize(from: 1.01, to: 0.99))
        XCTAssertTrue(feedback.crossedActualSize(from: 1.25, to: 1))
        XCTAssertTrue(feedback.allowPulse(at: 1))
        XCTAssertFalse(feedback.allowPulse(at: 1.1))
        XCTAssertTrue(feedback.allowPulse(at: 1.2))
    }

    @MainActor
    func testAppKitZoomKeepsCenterAndRespectsLimits() {
        _ = NSApplication.shared
        let view = WorkflowView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let clip = view.scroll.contentView
        clip.scroll(to: NSPoint(x: 4200, y: 4400))
        let initial = clip.bounds
        for factor: CGFloat in [1.25, 0.8, 0.01, 100] {
            view.zoomStep(factor)
            XCTAssertEqual(clip.bounds.midX, initial.midX, accuracy: 1)
            XCTAssertEqual(clip.bounds.midY, initial.midY, accuracy: 1)
        }
        XCTAssertEqual(view.scroll.magnification, 2, accuracy: 1e-6)
        view.zoomStep(0.001)
        XCTAssertEqual(view.scroll.magnification, 0.2, accuracy: 1e-6)
    }

    @MainActor
    func testOptionDragThroughWindowPreservesFocusAndIgnoresOverlay() throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let window = EventWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = WorkflowView(frame: rect)
        let root = try XCTUnwrap(window.contentView)
        root.addSubview(view)
        defer { view.removeFromSuperview() }
        let clip = view.scroll.contentView
        view.scroll.magnification = 0.5
        clip.scroll(to: NSPoint(x: 4000, y: 4000))
        let before = clip.bounds.origin
        view.canvas.addSubview(NSView(frame: clip.bounds))
        func drag() throws {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let start = type == .leftMouseDown
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                    location: start ? NSPoint(x: 300, y: 250) : NSPoint(x: 390, y: 280),
                    modifierFlags: start ? .option : [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                NSApp.sendEvent(event)
            }
        }
        try drag()
        XCTAssertEqual(clip.bounds.minX, before.x - 180, accuracy: 1)
        XCTAssertEqual(clip.bounds.minY, before.y + 60, accuracy: 1)
        XCTAssertEqual(window.clicks, 0)
        XCTAssertFalse(view.canvas.nothingFocused)
        let after = clip.bounds
        root.addSubview(NSView(frame: rect))
        try drag()
        XCTAssertEqual(window.clicks, 1)
        XCTAssertEqual(clip.bounds, after)
    }
}
