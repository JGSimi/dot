import AppKit
import XCTest
@testable import Dot

final class WorkspaceNavigationTests: XCTestCase {
    func testLayoutAdaptsToWindowWithoutSplittingProjects() {
        let wide = NSSize(width: 1394, height: 860)
        let tall = NSSize(width: 500, height: 980)
        XCTAssertEqual(CanvasArrangement.layout(counts: [4], viewport: wide).rows, 2)
        XCTAssertEqual(CanvasArrangement.layout(counts: [2], viewport: wide).rows, 1)
        XCTAssertEqual(CanvasArrangement.layout(counts: [2], viewport: tall).rows, 2)
        for counts in [[1], [4], [5, 1], [7, 2, 3]] {
            let groups = CanvasArrangement.layout(counts: counts, viewport: wide).groups
            XCTAssertEqual(groups.map(\.count), counts)
            let frames = groups.flatMap { $0 }
            for (index, frame) in frames.enumerated() {
                XCTAssertEqual(frame.origin.x, CanvasStyle.snap(frame.origin.x))
                XCTAssertEqual(frame.origin.y, CanvasStyle.snap(frame.origin.y))
                XCTAssertFalse(frames.dropFirst(index + 1).contains { $0.intersects(frame) })
            }
            let areas = groups.map { group in group.reduce(NSRect.null) { $0.union($1) }.insetBy(dx: -20, dy: -56) }
            for (i, area) in areas.enumerated() {
                XCTAssertFalse(areas.dropFirst(i + 1).contains { area.intersects($0) })
            }
        }
        let pages = Array(repeating: NSRect(x: 0, y: 0, width: 768, height: 576), count: 2)
        let plan = CanvasArrangement.layout(counts: [1, 1, 1, 1], viewport: wide, pages: pages)
        let cards = plan.groups.flatMap { $0 } + plan.items
        XCTAssertGreaterThan(Set(cards.map(\.minY)).count, 1)
        XCTAssertEqual(plan.items.map(\.size), pages.map(\.size))
        for (i, card) in cards.enumerated() {
            XCTAssertFalse(cards.dropFirst(i + 1).contains { card.intersects($0) })
        }
    }

    func testNewSessionAvoidsOtherProjectAndPreview() {
        let first = NSRect(origin: NSPoint(x: 4800, y: 4800), size: CanvasStyle.cardSize)
        let right = first.offsetBy(dx: first.width + 144, dy: 0)
        let below = first.offsetBy(dx: 0, dy: first.height + 96)
        let added = CanvasArrangement.insert(right, grid: [first, right], siblings: [first], obstacles: [right, below])
        XCTAssertFalse(first.intersects(added))
        XCTAssertFalse(first.union(added).intersects(right))
        XCTAssertFalse(first.union(added).intersects(below))
    }

    @MainActor func testSearchRanksRequestsAndMatchesTaskProjectToolAndState() {
        _ = NSApplication.shared
        let dot = Dot(directory: URL(fileURLWithPath: "/tmp/Estúdio"))
        for (i, activity) in [SessionActivity.working, .ready, .attention].enumerated() {
            let s = Session(directory: dot.directory, handle: "estudio-\(i)", tool: i == 1 ? .codex : .claude)
            s.setActivity(activity)
            dot.sessions.append(s)
        }
        let task = dot.sessions[1]
        task.setTerminalTitle(source: task.terminal, title: "Revisar a página inicial")
        let items = SearchResult.items(dots: [dot], current: dot.sessions[0], canvas: true,
                                       brain: false, explorer: false, localhost: false)
        XCTAssertEqual(items.prefix(3).map(\.activity), [.attention, .ready, .working])
        XCTAssertEqual(SearchResult.filter(items, by: "  PAGINA estudio codex pronta ").map(\.destination), [.session(task.handle)])
        XCTAssertEqual(SearchResult.filter(items, by: "estudio-1").map(\.destination), [.session(task.handle)])
        XCTAssertEqual(SearchResult.filter(items, by: "memoria").map(\.destination), [.brain])
        XCTAssertEqual(SearchResult.filter(items, by: "retomar codex").map(\.destination), [.resumeCodex])
        XCTAssertEqual(SearchResult.filter(items, by: "   ").count, items.count)
        XCTAssertTrue(SearchResult.filter(items, by: "nada-aqui").isEmpty)
    }

    @MainActor func testSearchKeyboardKeepsDestinationWhenListChangesAndCancels() throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 520, height: 320)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = QuickSearch(frame: rect)
        window.contentView?.addSubview(view)
        let items = SearchResult.items(dots: [], current: nil, canvas: false,
                                       brain: false, explorer: false, localhost: false)
        var chosen: [SearchResult.Destination?] = []
        view.onFinish = { chosen.append($0) }
        view.update(items)
        view.layoutSubtreeIfNeeded()
        view.focus()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let field = try XCTUnwrap(editor.delegate as? NSTextField)
        func command(_ selector: Selector) {
            XCTAssertTrue(view.control(field, textView: editor, doCommandBy: selector))
        }
        command(#selector(NSResponder.moveDown(_:)))
        view.update(Array(items.reversed()))
        command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(chosen, [.codex])
        field.stringValue = "não tem"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        command(#selector(NSResponder.moveDown(_:)))
        command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(chosen, [.codex])
        command(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(chosen, [.codex, nil])
    }

    @MainActor func testSidebarKeepsSelectedDotVisibleInShortWindow() throws {
        _ = NSApplication.shared
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: SidebarView.width, height: 320))
        let dots = (1...12).map { Dot(directory: URL(fileURLWithPath: "/tmp/project-\($0)")) }
        sidebar.reload(dots: dots, current: dots.last)
        let scroll = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
        let items = try XCTUnwrap(scroll.documentView).subviews.compactMap { $0 as? DotItemView }
        XCTAssertTrue(scroll.documentVisibleRect.contains(try XCTUnwrap(items.last).frame))
        sidebar.reload(dots: dots, current: dots.first)
        XCTAssertTrue(scroll.documentVisibleRect.contains(try XCTUnwrap(items.first).frame))
        for button in sidebar.subviews.compactMap({ $0 as? IconButton }) where !button.isHidden {
            XCTAssertFalse(scroll.frame.intersects(button.frame))
        }
    }

    @MainActor func testEmptyStateButtonsStayVisibleWithLongFolderName() {
        _ = NSApplication.shared
        let view = EmptyStateView(frame: NSRect(x: 0, y: 0, width: 344, height: 320))
        let url = URL(fileURLWithPath: "/tmp/" + String(repeating: "pasta-", count: 22))
        view.setRecent(url)
        view.layoutSubtreeIfNeeded()
        let buttons = view.subviews.compactMap { $0 as? TextButton }
        XCTAssertEqual(buttons.count, 5)
        for (i, button) in buttons.enumerated() {
            XCTAssertTrue(view.bounds.contains(button.frame), button.title)
            for other in buttons.dropFirst(i + 1) { XCTAssertFalse(button.frame.intersects(other.frame), button.title) }
        }
        var created = 0
        view.onCreate = { created += 1 }
        XCTAssertTrue(buttons[1].accessibilityPerformPress())
        XCTAssertEqual(created, 1)
        var chosen: [SessionTool] = []
        view.onOpenRecent = { folder, tool in XCTAssertEqual(folder, url); chosen.append(tool) }
        for button in buttons.suffix(2) { XCTAssertTrue(button.accessibilityPerformPress()) }
        XCTAssertEqual(chosen, [.codex, .claude])
    }
}

@MainActor private final class LayoutHost: @preconcurrency WorkflowHost {
    var dots: [Dot] = []
    var currentSession: Session? { dots.first?.current }
    var connections: [Connection] = []
    func workflowFocus(_ session: Session) { dots.first?.current = session }
    func workflowConnect(_ a: Session, _ b: Session) {}
    func workflowDisconnect(_ a: Session, _ b: Session) {}
    var connectedAll: [Dot] = []
    func workflowConnectAll(in dot: Dot) { connectedAll.append(dot) }
    var messages: [LinkMessage] = []
    func workflowConversation(_ c: Connection) -> [LinkMessage] { messages }
    func workflowClose(_ session: Session) {}
    func workflowTogglePin(_ session: Session) {}
    func workflowTogglePin(_ dot: Dot) {}
    func workflowNewSession(in dot: Dot, tool: SessionTool) {}
    func workflowExpand(_ session: Session) {}
    func workflowOpenFile(_ url: URL) {}
    func workflowBrain(_ note: URL?) {}
}

extension WorkspaceNavigationTests {
    @MainActor func testRestorePreservesManualFramesAndReturnsToSameZoom() throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 1100, height: 720)
        let host = LayoutHost()
        let dot = Dot(directory: URL(fileURLWithPath: "/tmp/project"))
        host.dots = [dot]
        let first = Session(directory: dot.directory, handle: "project-1")
        let second = Session(directory: dot.directory, handle: "project-2")
        let manual = NSRect(x: 2016, y: 1704, width: 720, height: 480)
        first.canvasFrame = manual
        dot.sessions = [first, second]
        dot.current = first
        let view = WorkflowView(frame: rect)
        view.host = host
        view.reload()
        XCTAssertEqual(first.canvasFrame, manual)
        XCTAssertFalse(try XCTUnwrap(second.canvasFrame).intersects(manual))
        view.focusSession(second)
        XCTAssertTrue(host.currentSession === second)
        view.zoomStep(0.8)
        let viewport = view.viewport
        view.detachAll()
        let restored = WorkflowView(frame: rect)
        restored.host = host
        restored.initialViewport = viewport
        restored.reload()
        XCTAssertEqual(restored.viewport.scale, viewport.scale, accuracy: 0.001)
        XCTAssertEqual(restored.viewport.center.x, viewport.center.x, accuracy: 1)
        XCTAssertEqual(restored.viewport.center.y, viewport.center.y, accuracy: 1)
        restored.arrange(animated: false)
        XCTAssertNotEqual(first.canvasFrame, manual)
        restored.detachAll()
    }
}

extension WorkspaceNavigationTests {
    @MainActor func testNarrowTabPreservesBothTaskAndTool() throws {
        _ = NSApplication.shared
        let session = Session(directory: URL(fileURLWithPath: "/tmp/project"), handle: "project-1", tool: .codex)
        session.setTerminalTitle(source: session.terminal, title: "Revisar a página inicial")
        session.setActivity(.attention)
        let tab = SessionPill(frame: NSRect(x: 0, y: 0, width: 144, height: 38))
        tab.update(session: session, number: 1, active: true)
        tab.layoutSubtreeIfNeeded()
        let labels = tab.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        let tool = try XCTUnwrap(labels.first { $0.stringValue == "Codex" })
        let title = try XCTUnwrap(labels.first { $0.stringValue == session.taskTitle })
        XCTAssertGreaterThan(title.frame.width, 100)
        XCTAssertTrue(tab.bounds.contains(title.frame))
        XCTAssertTrue(tab.bounds.contains(tool.frame))
        XCTAssertFalse(title.frame.intersects(tool.frame))
    }
}

extension WorkspaceNavigationTests {
    /// A área do dot oferece "Conectar sessões" só enquanto falta ligar alguma; a linha mostra quantas mensagens houve.
    @MainActor func testCanvasOffersConnectAllAndCountsMessages() throws {
        _ = NSApplication.shared
        func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { views(type, in: $0) }
        }
        func connectButton(_ view: WorkflowView) -> TextButton? {
            views(GroupHeader.self, in: view.canvas).first.flatMap { header in
                header.layoutSubtreeIfNeeded()
                return views(TextButton.self, in: header).first { $0.title == "Conectar sessões" }
            }
        }
        let host = LayoutHost()
        let dot = Dot(directory: URL(fileURLWithPath: "/tmp/project"))
        let a = Session(directory: dot.directory, handle: "project-1")
        let b = Session(directory: dot.directory, handle: "project-2", tool: .codex)
        dot.sessions = [a, b]
        dot.current = a
        host.dots = [dot]
        let view = WorkflowView(frame: NSRect(x: 0, y: 0, width: 1100, height: 720))
        view.host = host
        view.reload()
        XCTAssertEqual(connectButton(view)?.isHidden, false)
        connectButton(view)?.action?()
        XCTAssertTrue(host.connectedAll.first === dot)

        host.connections = [Connection(a: a, b: b)]
        host.messages = [LinkMessage(id: UUID(), from: "project-1", to: "project-2", text: "oi", date: Date(), state: .prompt),
                         LinkMessage(id: UUID(), from: "project-2", to: "project-1", text: "olá", date: Date(), state: .context)]
        view.reload()
        XCTAssertEqual(connectButton(view)?.isHidden, true)
        let pills = views(WirePill.self, in: view.canvas).filter { !$0.isHidden }
        let labels = pills.flatMap { views(NSTextField.self, in: $0) }.map(\.stringValue)
        XCTAssertEqual(labels, ["2 mensagens"])
        view.detachAll()
    }
}

extension WorkspaceNavigationTests {
    @MainActor func testLiveBrainOnCanvas() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = LayoutHost()
        let dot = Dot(directory: root)
        let session = Session(directory: root, handle: "demo-1")
        host.dots = [dot]
        dot.sessions = [session]
        dot.current = session
        let rect = NSRect(x: 0, y: 0, width: 1400, height: 780)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = WorkflowView(frame: rect)
        window.contentView = view
        view.host = host
        view.reload()
        view.canvas.openBrain(root: root)
        let item = try XCTUnwrap(BrainMap.current)
        defer {
            if BrainMap.current === item { item.map.canvas?.closeItem(item) }
            view.detachAll()
            window.contentView = nil
        }
        XCTAssertNil(view.canvas.focusedItem)
        XCTAssertFalse(item.frame.intersects(try XCTUnwrap(session.canvasFrame)))
        let tools = BrainTools(root: root)
        for name in ["design", "movimento", "projetos", "ideias", "swift"] {
            XCTAssertFalse(tools.call("dot_brain_remember", ["path": name + "/teste.md", "text": "Registro [[projetos/teste]]"]).isError)
        }
        let limit = Date().addingTimeInterval(4)
        while item.map.graph.linkCount != 4 && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(item.map.graph.zones.count, 5)
        XCTAssertEqual(item.map.graph.linkCount, 4)
        XCTAssertFalse(tools.call("dot_brain_remember", ["path": "swift/teste.md", "text": "Outra descoberta"]).isError)
        let updated = Date().addingTimeInterval(4)
        while !item.map.activity.contains("Nota atualizada") && Date() < updated {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(item.map.activity, "Nota atualizada · swift/teste")
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(item.map.graph.isHidden)
        if let out = ProcessInfo.processInfo.environment["DOT_RENDER"] {
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent("brain-canvas.png"))
        }
        view.canvas.openBrain(root: root)
        XCTAssertTrue(view.canvas.focusedItem === item)
        XCTAssertEqual(CanvasItem.open.filter { $0 is BrainMap }.count, 1)
        let frame = item.frame
        view.detachAll()
        let restored = WorkflowView(frame: rect)
        restored.host = host
        window.contentView = restored
        restored.reload()
        XCTAssertTrue(item.card.superview === restored.canvas)
        XCTAssertEqual(item.card.frame, frame)
        XCTAssertTrue(restored.canvas.closeItem(item))
        XCTAssertNil(BrainMap.current)
        restored.detachAll()
    }
}
