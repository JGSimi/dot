import AppKit
import XCTest
@testable import Dot

final class SessionBridgeTests: XCTestCase {
    @MainActor
    func testClaudeDoneReleasesSecondConnectionWithoutEscapeOrStopHook() async {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory
        let claude = Session(directory: directory, handle: "dot-1", tool: .claude)
        let first = Session(directory: directory, handle: "dot-3", tool: .codex)
        let second = Session(directory: directory, handle: "dot-2", tool: .codex)
        let link = Connection(a: claude, b: second)
        let view = claude.terminal
        let row = view.terminalDimensions.rows - 3
        let esc = "\u{1b}["
        func prompt(_ text: String) {
            view.feed(text: "\(esc)?2004h\(esc)2J\(esc)\(row);1H──── dot-1 ─\r\n❯\u{a0}\(text)\r\n────\r\n  ⏵⏵ auto mode on\(esc)\(row+1);3H")
        }
        func signal(_ state: String) async {
            view.feed(text: "\u{1b}]7501;state=\(state)\u{7}")
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        prompt("")
        claude.pendingNotices.append(.init(text: "primeira", peerID: first.statusID, kind: .message))
        XCTAssertEqual(claude.takeTypedBatch(now: 1)?.map(\.peerID), [first.statusID])
        await signal("working")
        XCTAssertEqual(claude.activity, .working)
        claude.pendingNotices.append(.init(text: "segunda", peerID: second.statusID, kind: .message))
        XCTAssertNil(claude.takeTypedBatch(now: 3))
        XCTAssertEqual(link.waitingLabel, "Aguardando Claude")
        await signal("done")
        XCTAssertEqual(claude.activity, .ready)
        prompt("rascunho")
        XCTAssertNil(claude.takeTypedBatch(now: 4))
        prompt("")
        XCTAssertEqual(claude.takeTypedBatch(now: 5)?.map(\.peerID), [second.statusID])
        XCTAssertNil(link.waitingLabel)
        XCTAssertNil(claude.takeTypedBatch(now: 7))
    }

    @MainActor
    func testConnectedClientsExchangeMessagesOnlyWhileLinked() {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath: "/tmp")
        let claude = Session(directory: directory, handle: "app-1", tool: .claude)
        let codex = Session(directory: directory, handle: "app-2", tool: .codex)
        let links = [Connection(a: claude, b: codex)]
        for (source, destination) in [(claude, codex), (codex, claude)] {
            let message = "Revisão pronta"
            XCTAssertEqual(Links.enqueue(message, to: destination.handle, from: source, in: []),
                           .failure(.notConnected(to: destination.handle, peers: [])))
            XCTAssertEqual(Links.enqueue(message, to: destination.handle, from: destination, in: links),
                           .failure(.notConnected(to: destination.handle, peers: [source.handle])))
            XCTAssertTrue((try? Links.enqueue(message, to: destination.handle, from: source, in: links).get()) === destination)
            XCTAssertEqual(destination.pendingNotices.count, 1)
            XCTAssertEqual(destination.pendingNotices.first?.peerID, source.statusID)
            XCTAssertEqual(destination.pendingNotices.first?.kind, .message)
            XCTAssertTrue(destination.pendingNotices.first?.text.contains(source.tool.name) == true)
            XCTAssertTrue(destination.pendingNotices.first?.text.contains(message) == true)
            XCTAssertTrue(destination.pendingNotices.first?.text.contains("dot_send") == true)
            XCTAssertFalse(destination.pendingNotices.first?.text.contains("ListAgents") == true)
        }
    }

    @MainActor
    func testMCPTransportToRunningSession() async throws {
        let bridge = SessionBridge()
        bridge.receive = { request in
            .init(text: request.to + " recebeu " + request.message)
        }
        let name = bridge.name
        let result = await Task.detached {
            SessionBridge.send(.init(to: "dot-1", message: "olá"), to: name)
        }.value
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.text, "dot-1 recebeu olá")
        bridge.close()
        let failure = await Task.detached {
            SessionBridge.send(.init(to: "dot-1", message: "olá"), to: name)
        }.value
        XCTAssertTrue(failure.isError)
    }

    func testMCPHandlesHandshakeToolAndInvalidMessage() throws {
        let initReply = DotMCP.respond(["method": "initialize", "id": 0, "params": ["protocolVersion": "2025-06-18"]]) { _ in
            XCTFail(); return .failure("Unexpected call")
        }
        let capabilities = try XCTUnwrap(initReply?["result"] as? DotMCP.Object)
        XCTAssertEqual(capabilities["protocolVersion"] as? String, "2025-06-18")
        func call(_ text: String) -> DotMCP.Object? {
            let args = ["to": "app-1", "message": text]
            return DotMCP.respond(["method": "tools/call", "id": 2,
                                   "params": ["name": "dot_send", "arguments": args]]) { request in
                XCTAssertEqual(request.message, "olá")
                XCTAssertEqual(request.to, "app-1")
                return .init(text: "OK")
            }
        }
        XCTAssertNotNil(call("olá")?["result"])
        XCTAssertNotNil(call(" ")?["error"])
        XCTAssertNotNil(call(String(repeating: "x", count: 4097))?["error"])
    }

    @MainActor
    func testCodexAndClaudePromptsProtectDraftsAndDialogs() {
        _ = NSApplication.shared
        for tool in SessionTool.allCases {
            let view = DotTerminalView(frame: NSRect(x: 0, y: 0, width: 700, height: 360))
            let mark = tool == .codex ? "›" : "❯"
            let row = view.terminalDimensions.rows - 3
            let esc = "\u{1b}["
            func render(_ text: String, footer: String = "") {
                view.feed(text: "\(esc)?2004h\(esc)2J\(esc)\(row);1H────\r\n\(mark) \(text)\r\n────\r\n\(footer)\(esc)\(row+1);3H")
            }
            render("\(esc)2mAsk Codex to do anything\(esc)0m")
            XCTAssertTrue(view.isIdlePrompt(for: tool))
            render("rascunho")
            XCTAssertFalse(view.isIdlePrompt(for: tool))
            render("", footer: "esc to interrupt")
            XCTAssertFalse(view.isIdlePrompt(for: tool))
            render("", footer: "enter to confirm")
            XCTAssertFalse(view.isIdlePrompt(for: tool))
            view.feed(text: "\(esc)2J% ")
            XCTAssertFalse(view.isIdlePrompt(for: tool))
        }
    }

    @MainActor
    func testClaudeNonbreakingSeparatorAndStyledHintAreNotDrafts() {
        _ = NSApplication.shared
        let view = DotTerminalView(frame: NSRect(x: 0, y: 0, width: 650, height: 360))
        let row = view.terminalDimensions.rows - 3
        let esc = "\u{1b}["
        func render(_ input: String, column: Int = 3, footer: String = "⏵⏵ auto mode on") -> Bool {
            view.feed(text: "\(esc)?2004h\(esc)2J\(esc)\(row);1H──── dot-1 ─\r\n❯\u{a0}\(input)\(esc)0m\r\n────\r\n\(footer)\(esc)\(row+1);\(column)H")
            return view.isIdlePrompt(for: .claude)
        }
        let hint = "\(esc)7mT\(esc)27m\(esc)38;2;136;136;136mry \"fix lint errors\""
        XCTAssertTrue(render("\(esc)7m "))
        XCTAssertTrue(render(hint))
        XCTAssertTrue(render("\(esc)38;2;136;136;136mTry \"fix lint errors\""))
        XCTAssertTrue(render("\(esc)2mTry \"fix lint errors\""))
        XCTAssertFalse(render(hint, column: 4))
        XCTAssertFalse(render(hint, footer: "enter to confirm"))
        XCTAssertFalse(render(hint, footer: "esc to interrupt"))
        XCTAssertFalse(render("Try \"fix lint errors\""))
        XCTAssertFalse(render("\(esc)7mT\(esc)27mry \"fix lint errors\""))
        XCTAssertFalse(render(hint + "\(esc)0m rascunho"))
        XCTAssertFalse(render("rascunho"))
        XCTAssertFalse(render("\u{a0}"))
    }

    @MainActor
    func testStdioHelperDeliversToLinkedSession() async throws {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath: "/tmp")
        let claude = Session(directory: directory, handle: "app-1", tool: .claude)
        let codex = Session(directory: directory, handle: "app-2", tool: .codex)
        let link = Connection(a: claude, b: codex)
        let helper = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Dot")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw XCTSkip("O executável do Dot deve estar ao lado do pacote de testes.")
        }
        for (source, destination) in [(claude, codex), (codex, claude)] {
            source.bridge.receive = { request in
                switch request.action {
                case .peers: return .init(text: Links.peersText(for: source, in: [link]))
                case .preview: return .init(text: request.message)
                case .screen: return .failure("sem tela")
                case .send:
                    if case .failure(let f) = Links.enqueue(request.message, to: request.to, from: source, in: [link]) { return .failure(f.text) }
                    return .init(text: "OK")
                }
            }
            defer { source.bridge.receive = nil }
            let port = source.bridge.name
            let handle = destination.handle
            let data = try await Task.detached {
                let process = Process(), input = Pipe(), output = Pipe()
                process.executableURL = helper
                process.arguments = ["--dot-mcp", port]
                process.standardInput = input
                process.standardOutput = output
                try process.run()
                let rpc = """
                {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
                {"jsonrpc":"2.0","method":"notifications/initialized"}
                {"jsonrpc":"2.0","id":2,"method":"tools/list"}
                {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"dot_peers","arguments":{}}}
                {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"dot_preview","arguments":{"url":"demo.html"}}}
                {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"dot_send","arguments":{"to":"\(handle)","message":"olá"}}}

                """
                try input.fileHandleForWriting.write(contentsOf: Data(rpc.utf8))
                try input.fileHandleForWriting.close()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return data
            }.value
            let messages = data.split(separator: 10)
            XCTAssertEqual(messages.count, 5)
            XCTAssertTrue(String(decoding: messages[3], as: UTF8.self).contains("demo.html"))
            let peers = try JSONSerialization.jsonObject(with: messages[2]) as? DotMCP.Object
            let peersText = ((peers?["result"] as? DotMCP.Object)?["content"] as? [DotMCP.Object])?.first?["text"] as? String
            XCTAssertTrue(peersText?.contains("- \(handle) · ") == true, peersText ?? "")
            let last = try JSONSerialization.jsonObject(with: XCTUnwrap(messages.last)) as? DotMCP.Object
            let result = last?["result"] as? DotMCP.Object
            XCTAssertEqual(result?["isError"] as? Bool, false)
            XCTAssertEqual(destination.pendingNotices.first?.peerID, source.statusID)
        }
    }

    @MainActor
    func testToolLabelsInCompactCardsAndTabs() throws {
        _ = NSApplication.shared
        func fields(_ view: NSView) -> [NSTextField] {
            view.subviews.compactMap { $0 as? NSTextField } + view.subviews.flatMap(fields)
        }
        for tool in SessionTool.allCases {
            let dot = Dot(directory: URL(fileURLWithPath: "/tmp"))
            let session = Session(directory: dot.directory, handle: "um-projeto-com-nome-longo-1", tool: tool)
            let card = SessionCard(session: session)
            card.frame.size = NSSize(width: 360, height: 240)
            card.update(dot: dot, number: 1, focused: true, linkedTo: [])
            let pill = SessionPill(frame: NSRect(x: 0, y: 0, width: 96, height: 28))
            pill.update(session: session, number: 1, active: true)
            for view in [card as NSView, pill] {
                view.layoutSubtreeIfNeeded()
                let label = try XCTUnwrap(fields(view).first { $0.stringValue == tool.name })
                let color = try XCTUnwrap(label.textColor?.usingColorSpace(.sRGB))
                XCTAssertEqual(color.redComponent > color.blueComponent, tool == .claude)
                XCTAssertFalse(label.isHidden)
                XCTAssertGreaterThan(label.frame.width, 24)
                XCTAssertTrue(label.superview?.bounds.contains(label.frame) == true)
            }
        }
    }
}
