import AppKit
import XCTest
@testable import Dot

/// Conexões entre sessões: validação, fila por tipo de aviso, caixa de entrada dos hooks, MCP e histórico.
final class LinkTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/tmp")

    @MainActor
    private func pair(_ a: SessionTool = .claude, _ b: SessionTool = .codex) -> (Session, Session, [Connection]) {
        _ = NSApplication.shared
        let x = Session(directory: directory, handle: "app-1", tool: a)
        let y = Session(directory: directory, handle: "app-2", tool: b)
        return (x, y, [Connection(a: x, b: y)])
    }

    @MainActor
    func testFailuresSayWhyAndContextDoesNotFillTheQueue() {
        let (a, b, links) = pair()
        let other = Session(directory: directory, handle: "app-3")
        XCTAssertEqual(Links.enqueue(" \n", to: "app-2", from: a, in: links), .failure(.empty))
        XCTAssertEqual(Links.enqueue(String(repeating: "x", count: 4097), to: "app-2", from: a, in: links), .failure(.tooLong))
        let wrong = Links.enqueue("oi", to: "app-9", from: a, in: links)
        XCTAssertEqual(wrong, .failure(.notConnected(to: "app-9", peers: ["app-2"])))
        if case .failure(let f) = wrong { XCTAssertTrue(f.text.contains("\"app-2\"")) }
        XCTAssertEqual(Links.enqueue("oi", to: "app-2", from: other, in: links), .failure(.notConnected(to: "app-2", peers: [])))
        for _ in 0..<5 { Links.inform(b, about: a, "[Dot] aviso") }
        XCTAssertEqual(b.pendingNotices.count, 1, "um aviso de contexto por ligação substitui o anterior")
        for i in 0..<Links.maxQueue {
            XCTAssertNotNil(try? Links.enqueue("mensagem \(i)", to: "app-2", from: a, in: links).get())
        }
        XCTAssertEqual(Links.enqueue("mais uma", to: "app-2", from: a, in: links), .failure(.queueFull("app-2")))
        XCTAssertEqual(links[0].queued(to: b), Links.maxQueue)
    }

    @MainActor
    func testContextNoticesNeverSpendATurnAlone() {
        let (a, b, links) = pair(.claude, .claude)
        let view = b.terminal
        let row = view.terminalDimensions.rows - 3
        let esc = "\u{1b}["
        view.feed(text: "\(esc)?2004h\(esc)2J\(esc)\(row);1H──── app-2 ─\r\n❯\u{a0}\r\n────\r\n  ⏵⏵ auto mode on\(esc)\(row+1);3H")
        XCTAssertTrue(b.promptFree(now: 10))
        Links.inform(b, about: a, Links.connectedText(b, to: a))
        XCTAssertNil(links[0].waitingLabel)
        XCTAssertNil(b.takeTypedBatch(now: 10), "conectar não pode gastar um turno")
        XCTAssertNotNil(try? Links.enqueue("revise o PR", to: "app-2", from: a, in: links).get())
        XCTAssertEqual(links[0].waitingLabel, "Aguardando app-2")
        let batch = try! XCTUnwrap(b.takeTypedBatch(now: 10))
        XCTAssertEqual(batch.map(\.kind), [.context, .message])
        let text = Session.combined(batch)
        XCTAssertTrue(text.hasPrefix("[Dot] 2 avisos"))
        XCTAssertTrue(text.contains("(1) [Dot] Você é app-2") && text.contains("(2) [Dot · mensagem de Claude \"app-1\"]"))
        XCTAssertTrue(b.pendingNotices.isEmpty)
        XCTAssertNil(links[0].waitingLabel)
    }

    /// Codex e cliente aberto à mão não têm os hooks do Dot: o aviso da conexão (com o jeito de responder) vai
    /// digitado assim que o prompt fica livre, senão nunca chegaria.
    @MainActor
    func testWithoutDotHooksTheConnectNoticeIsTyped() {
        let (a, b, _) = pair(.claude, .codex)
        XCTAssertFalse(b.receivesContext)
        let view = b.terminal
        let row = view.terminalDimensions.rows - 3
        view.feed(text: "\u{1b}[?2004h\u{1b}[2J\u{1b}[\(row);1H────\r\n› \r\n────\r\n\u{1b}[\(row+1);3H")
        XCTAssertTrue(b.promptFree(now: 10))
        Links.inform(b, about: a, Links.connectedText(b, to: a))
        let batch = try! XCTUnwrap(b.takeTypedBatch(now: 10), "sem hooks, o aviso só chega digitado")
        XCTAssertEqual(batch.map(\.kind), [.context])
        XCTAssertTrue(b.pendingNotices.isEmpty)
        XCTAssertTrue(a.receivesContext, "o Claude do Dot recebe pelo hook, sem gastar turno")
    }

    @MainActor
    func testStagedNoticesWaitForTheHookNotThePrompt() {
        let (a, b, links) = pair(.claude, .claude)
        _ = try? Links.enqueue("primeira", to: "app-2", from: a, in: links).get()
        b.pendingNotices[0].stagedAt = 1
        let view = b.terminal
        let row = view.terminalDimensions.rows - 3
        view.feed(text: "\u{1b}[?2004h\u{1b}[2J\u{1b}[\(row);1H────\r\n❯\u{a0}\r\n────\r\n\u{1b}[\(row+1);3H")
        XCTAssertNil(b.takeTypedBatch(now: 5), "o que está na caixa de entrada é do hook até o Dot tomar de volta")
        b.pendingNotices[0].stagedAt = nil
        XCTAssertEqual(b.takeTypedBatch(now: 5)?.count, 1)
    }

    func testInboxFitsTheHookLimit() {
        let big = String(repeating: "a", count: 4000)
        let notices = (0..<4).map { Session.Notice(text: big + "\($0)", peerID: nil, kind: .message) }
        XCTAssertEqual(SessionInbox.fitting(notices).count, 2)
        let huge = Session.Notice(text: String(repeating: "b", count: 12_000), peerID: nil, kind: .message)
        XCTAssertEqual(SessionInbox.fitting([huge]).count, 1, "sozinha sempre vai, mesmo grande")
    }

    /// Roda o `estado.sh` de verdade: o texto chega intacto ao JSON do hook, uma vez só, e o Dot fica sabendo.
    func testHookScriptDeliversInboxOnceAsValidJSON() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dot-inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("estado.sh")
        try SessionStatus.scriptBody.write(to: script, atomically: true, encoding: .utf8)
        let id = UUID().uuidString
        let status = dir.appendingPathComponent(id)
        let tricky = "aspas \" barra \\ porcento %s %d nova\nlinha\ttab $(rm -rf /) `id` 'simples' ação ✓ 🚀"
        let notices = [Session.Notice(text: tricky, peerID: nil, kind: .message),
                       Session.Notice(text: "[Dot] contexto", peerID: nil, kind: .context)]
        try SessionInbox.encode(notices).write(to: status.appendingPathExtension("inbox"), atomically: true, encoding: .utf8)

        func run(_ event: String, _ arg: String = "inbox", stdin: String = "{\"tool_name\":\"Bash\"}") throws -> Data {
            let p = Process(), out = Pipe(), input = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = [script.path, arg] + (event.isEmpty ? [] : [event])
            p.environment = ["DOT_STATUS_FILE": status.path, "PATH": "/usr/bin:/bin"]
            p.standardOutput = out
            p.standardInput = input
            try p.run()
            try input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
            try input.fileHandleForWriting.close()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            return data
        }
        // Passo de um subagente: a mensagem é da sessão, fica para o próximo passo dela. Texto com "agent_id" no
        // comando (escapado dentro de tool_input) não engana.
        let sub = "{\"session_id\":\"s\",\"agent_id\":\"a1\",\"agent_type\":\"general-purpose\",\"tool_name\":\"Bash\"}"
        XCTAssertTrue(try run("PostToolUse", stdin: sub).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: status.appendingPathExtension("inbox").path))
        let mention = "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo \\\"agent_id\\\": 1\"}}"
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(mention.utf8)))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: run("PostToolUse", stdin: mention)) as? [String: Any])
        let output = try XCTUnwrap(json["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(output["hookEventName"] as? String, "PostToolUse")
        XCTAssertEqual(output["additionalContext"] as? String, tricky + "\n\n[Dot] contexto")
        XCTAssertTrue(try run("PostToolUse").isEmpty, "a mesma caixa não é entregue duas vezes")
        let taken = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".taken-") }
        XCTAssertEqual(taken.count, 1)
        XCTAssertTrue(taken[0].hasPrefix(id + ".taken-"))
        let ids = SessionInbox.ids(in: try String(contentsOf: dir.appendingPathComponent(taken[0]), encoding: .utf8))
        XCTAssertEqual(ids, notices.map(\.id))

        // O Dot tomou de volta antes do hook: o hook não entrega nada.
        try SessionInbox.encode(notices).write(to: status.appendingPathExtension("inbox"), atomically: true, encoding: .utf8)
        XCTAssertEqual(rename(status.appendingPathExtension("inbox").path, status.appendingPathExtension("inbox").appendingPathExtension("dot").path), 0)
        XCTAssertTrue(try run("UserPromptSubmit").isEmpty)

        // SendMessage para uma sessão do Dot é recusado; para qualquer outro destino (um subagente), passa.
        try "app-1\napp-2\n".write(to: dir.appendingPathComponent("sessoes.lista"), atomically: true, encoding: .utf8)
        func send(_ to: String) throws -> Data {
            try run("", "guard", stdin: "{\"tool_name\":\"SendMessage\",\"tool_input\":{\"to\":\"\(to)\",\"message\":\"oi\"}}")
        }
        for to in ["app-2", "app-2 [abc1]"] {
            let deny = try XCTUnwrap(JSONSerialization.jsonObject(with: send(to)) as? [String: Any])
            let out = try XCTUnwrap(deny["hookSpecificOutput"] as? [String: Any])
            XCTAssertEqual(out["permissionDecision"] as? String, "deny")
            XCTAssertTrue((out["permissionDecisionReason"] as? String ?? "").contains("dot_send"))
        }
        XCTAssertTrue(try send("pesquisador").isEmpty)
        XCTAssertTrue(try send("app-22").isEmpty)
    }

    func testHooksDeliverInboxAndToolsArePreapproved() throws {
        let hooks = SessionStatus.hooks()
        func commands(_ event: String) -> [String] {
            (hooks[event] as? [[String: Any]] ?? []).flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
        }
        XCTAssertTrue(commands("PostToolUse").contains { $0.hasSuffix(" inbox PostToolUse") })
        XCTAssertTrue(commands("UserPromptSubmit").contains { $0.hasSuffix(" inbox UserPromptSubmit") })
        XCTAssertTrue(commands("PostToolUseFailure").contains { $0.hasSuffix(" inbox PostToolUseFailure") })
        let pre = try XCTUnwrap(hooks["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(pre.first?["matcher"] as? String, "SendMessage")
        XCTAssertTrue(commands("PreToolUse").contains { $0.hasSuffix(" guard") })
        XCTAssertEqual(DotMCP.tools.compactMap { $0["name"] as? String }, ["dot_send", "dot_peers", "dot_screen", "dot_preview",
            "dot_brain_search", "dot_brain_read", "dot_brain_remember"])
    }

    func testMCPExposesToolsAndInstructions() throws {
        let initReply = DotMCP.respond(["method": "initialize", "id": 0, "params": ["protocolVersion": "2025-06-18"]]) { _ in
            XCTFail(); return .failure("")
        }
        let result = try XCTUnwrap(initReply?["result"] as? DotMCP.Object)
        XCTAssertTrue((result["instructions"] as? String)?.contains("não SendMessage") == true)
        let list = DotMCP.respond(["method": "tools/list", "id": 1]) { _ in .failure("") }
        let tools = try XCTUnwrap((list?["result"] as? DotMCP.Object)?["tools"] as? [DotMCP.Object])
        XCTAssertEqual(tools.count, 7)

        var seen: [SessionBridge.Request] = []
        func call(_ name: String, _ args: DotMCP.Object) -> DotMCP.Object? {
            DotMCP.respond(["method": "tools/call", "id": 2, "params": ["name": name, "arguments": args]]) { r in
                seen.append(r); return .init(text: "ok")
            }
        }
        XCTAssertNotNil(call("dot_peers", [:])?["result"])
        XCTAssertNotNil(call("dot_screen", ["to": "app-2", "lines": 60])?["result"])
        XCTAssertNotNil(call("dot_screen", [:])?["error"])
        XCTAssertNotNil(call("dot_preview", ["url": "demo.html"])?["result"])
        XCTAssertNotNil(call("dot_preview", ["url": " "])?["error"])
        XCTAssertNotNil(call("dot_apagar", ["to": "x"])?["error"])
        XCTAssertNotNil(call("dot_send", ["to": "app-2", "message": "oi"])?["result"])
        XCTAssertEqual(seen, [.init(action: .peers), .init(action: .screen, to: "app-2", lines: 60),
                              .init(action: .preview, message: "demo.html"), .init(action: .send, to: "app-2", message: "oi")])
    }

    func testOldClientsStillSend() throws {
        let old = try JSONDecoder().decode(SessionBridge.Request.self, from: Data(#"{"to":"app-2","message":"oi"}"#.utf8))
        XCTAssertEqual(old, .init(action: .send, to: "app-2", message: "oi"))
        let new = try JSONDecoder().decode(SessionBridge.Request.self, from: JSONEncoder().encode(SessionBridge.Request(action: .screen, to: "a", lines: 30)))
        XCTAssertEqual(new.lines, 30)
    }

    @MainActor
    func testPeersAndScreenOnlySeeConnectedSessions() {
        let (a, b, links) = pair()
        let stranger = Session(directory: directory, handle: "app-3")
        _ = try? Links.enqueue("oi", to: "app-2", from: a, in: links).get()
        let text = Links.peersText(for: a, in: links)
        XCTAssertTrue(text.hasPrefix("Você é app-1 (Claude"))
        XCTAssertTrue(text.contains("- app-2 · Codex · pasta /tmp · livre · 1 mensagem sua ainda na fila dela"), text)
        XCTAssertFalse(text.contains("app-3"))
        XCTAssertTrue(Links.peersText(for: stranger, in: links).contains("Nenhuma sessão"))
        b.terminal.feed(text: "linha visível na tela")
        XCTAssertTrue((try? Links.screen(of: "app-2", for: a, in: links, lines: 999).get())?.contains("linha visível na tela") == true)
        XCTAssertTrue((try? Links.screen(of: "app-2", for: a, in: links, lines: nil).get())?.contains("últimas 120 linhas") == true)
        XCTAssertEqual(Links.screen(of: "app-1", for: stranger, in: links, lines: nil), .failure(.notConnected(to: "app-1", peers: [])))
    }

    @MainActor
    func testReceiptSaysWhereTheMessageIs() {
        let (_, b, _) = pair(.claude, .claude)
        XCTAssertTrue(Links.receipt(for: b, delivered: true).hasPrefix("Entregue"))
        b.setActivity(.working)
        XCTAssertTrue(Links.receipt(for: b, delivered: false).contains("próxima ação"))
        b.setActivity(.attention)
        XCTAssertTrue(Links.receipt(for: b, delivered: false).contains("decisão do usuário"))
    }

    func testStoreKeepsConversationsAndPrunesClosedSessions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dot-links-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var store = LinkStore()
        store.links = [["app-1", "app-2"], ["app-2", "app-3"]]
        let first = LinkMessage(id: UUID(), from: "app-1", to: "app-2", text: "oi", date: Date(timeIntervalSince1970: 1_000), state: .queued)
        store.append(first)
        store.append(LinkMessage(id: UUID(), from: "app-2", to: "app-1", text: "olá", date: Date(timeIntervalSince1970: 1_010), state: .queued))
        store.mark(first.id, .context)
        store.mark(first.id, .dropped)
        XCTAssertEqual(store.conversation("app-2", "app-1").map(\.state), [.context, .queued], "estado final não volta atrás")
        for i in 0..<(LinkStore.perLink + 5) {
            store.append(LinkMessage(id: UUID(), from: "app-2", to: "app-3", text: "\(i)", date: Date(timeIntervalSince1970: 2_000), state: .prompt))
        }
        XCTAssertEqual(store.conversation("app-3", "app-2").count, LinkStore.perLink)
        XCTAssertEqual(store.conversation("app-3", "app-2").first?.text, "5")
        store.save(to: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        var loaded = LinkStore.load(from: url)
        XCTAssertEqual(loaded, store)
        loaded.prune(keeping: ["app-1", "app-2"])
        XCTAssertEqual(loaded.links, [["app-1", "app-2"]])
        XCTAssertEqual(loaded.conversation("app-2", "app-3"), [])
        XCTAssertEqual(loaded.conversation("app-1", "app-2").count, 2)
    }
}

extension LinkTests {
    @MainActor
    func testClosedClientRefusesMessagesUntilItReturns() {
        let (a, b, links) = pair(.claude, .codex)
        b.observe(.init(pid: 42, tool: .codex, conversation: nil))
        b.clientLeft()
        XCTAssertEqual(Links.enqueue("oi", to: "app-2", from: a, in: links), .failure(.peerWithoutClient("app-2")))
        XCTAssertTrue(Links.peersText(for: a, in: links).contains("sem Claude ou Codex aberto"))
        b.observe(.init(pid: 42, tool: .codex, conversation: nil))
        XCTAssertNotNil(try? Links.enqueue("oi", to: "app-2", from: a, in: links).get())
    }
}
