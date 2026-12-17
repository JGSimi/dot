import AppKit
import XCTest
@testable import Dot

final class SessionRestoreTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory

    func testLegacyToolsAndIndependentConversationsInSameFolder() throws {
        let suite = "DotTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([directory.path, directory.path, directory.path], forKey: "openDirectories")
        defaults.set(["codex", "claude"], forKey: "openSessionTools")
        var saved = Settings.sessions(in: defaults)
        XCTAssertEqual(saved.map(\.tool), [.codex, .claude, .claude])
        saved[2].tool = .codex
        for index in saved.indices {
            saved[index].conversation = UUID()
            saved[index].handle = "projeto-\(index + 3)"
        }
        saved[2].selected = true
        saved[2].frame = NSRect(x: 750, y: 24, width: 720, height: 440)
        Settings.save(saved, in: defaults)
        XCTAssertEqual(Settings.sessions(in: defaults), saved)
        Settings.save([], in: defaults)
        XCTAssertTrue(Settings.sessions(in: defaults).isEmpty)
    }

    func testCommandsPreserveBridgeAndResumeOnlyExactID() throws {
        for tool in SessionTool.allCases {
            let id = UUID()
            let command = Shell.sessionCommand(tool: tool, name: "dot-1", port: "local-test", conversation: id)
            let line = try XCTUnwrap(command.args.last?.components(separatedBy: "\n").first)
            XCTAssertTrue(line.contains("local-test"))
            XCTAssertTrue(line.hasSuffix((tool == .claude ? " --resume " : " resume ") + id.uuidString.lowercased()))
            XCTAssertFalse(line.contains("--last"))
            let picker = Shell.sessionCommand(tool: tool, name: "dot-1", port: "local-test", picker: true)
            XCTAssertTrue(picker.args.last!.contains(tool == .claude ? " --resume\n" : " resume\n"))
        }
    }

    func testCodexDoesNotGuessAmongOpenFiles() {
        let id = UUID()
        let base = "/tmp/home/sessions/2026/12/15/rollout-2026-12-15T00-01-02-"
        let path = base + id.uuidString + ".jsonl"
        XCTAssertEqual(SessionProcess.rolloutID([path, path, "/tmp/log.jsonl"]), id)
        XCTAssertNil(SessionProcess.rolloutID([path, base + UUID().uuidString + ".jsonl"]))
        XCTAssertNil(SessionProcess.rolloutID(["/tmp/thread-writer-locks/\(id).lock"]))
    }

    @MainActor func testSwitchingClientChangesExistingCardAndClearsOldHistory() throws {
        _ = NSApplication.shared
        let dot = Dot(directory: directory)
        let session = Session(directory: directory, handle: "dot-4")
        let card = SessionCard(session: session)
        let first = UUID(), second = UUID()
        session.observe(.init(pid: 1, tool: .claude, conversation: first))
        card.update(dot: dot, number: 1, focused: true, linkedTo: [])
        session.observe(.init(pid: 2, tool: .codex, conversation: nil))
        XCTAssertNil(session.conversation)
        XCTAssertTrue(session.picker)
        card.update(dot: dot, number: 1, focused: true, linkedTo: [])
        func labels(_ view: NSView) -> [NSTextField] {
            view.subviews.compactMap { $0 as? NSTextField } + view.subviews.flatMap(labels)
        }
        let label = try XCTUnwrap(labels(card).first { $0.stringValue == "Codex" })
        XCTAssertEqual(label.textColor, SessionTool.codex.color)
        session.observe(.init(pid: 2, tool: .codex, conversation: second))
        session.observe(.init(pid: 2, tool: .codex, conversation: nil))
        XCTAssertEqual(session.conversation, second)
        XCTAssertFalse(session.picker)
    }

    @MainActor func testTitleSpinnerDoesNotCauseReloads() {
        _ = NSApplication.shared
        let session = Session(directory: directory, handle: "dot-4", tool: .codex)
        var changes = 0
        session.onChange = { _ in changes += 1 }
        for prefix in ["⠋", "⠇", "⠙", "⠙", ""] {
            session.setTerminalTitle(source: session.terminal, title: prefix + " Navegação | dot")
        }
        XCTAssertEqual(changes, 1)
        session.setTerminalTitle(source: session.terminal, title: "Outra tarefa")
        XCTAssertEqual(changes, 2)
    }

    @MainActor func testUnruledCodexPromptAndConnectionWaitForEachPeer() {
        _ = NSApplication.shared
        let a = Session(directory: directory, handle: "dot-3")
        let b = Session(directory: directory, handle: "dot-4", tool: .codex)
        let c = Connection(a: a, b: b)
        b.pendingNotices.append(.init(text: "oi", peerID: a.statusID))
        XCTAssertEqual(c.waitingLabel, "Aguardando Codex")
        a.pendingNotices.append(.init(text: "oi", peerID: b.statusID))
        XCTAssertEqual(c.waitingLabel, "Aguardando as duas sessões")
        let t = b.terminal
        let i = t.terminalDimensions.rows - 4
        let esc = "\u{1b}["
        func render(_ text: String, status: String = "", next: String = "") {
            t.feed(text: "\(esc)?2004h\(esc)2J\(esc)\(i);1H\(status)\r\n\r\n\(esc)1m› \(esc)0m\(text)\r\n\(next)\r\n  ? for shortcuts\(esc)\(i+2);3H")
        }
        render("\(esc)2mAsk Codex to do anything\(esc)0m")
        XCTAssertTrue(t.isIdlePrompt(for: .codex))
        XCTAssertFalse(t.isIdlePrompt(for: .claude))
        render("", status: "esc to interrupt")
        XCTAssertFalse(t.isIdlePrompt(for: .codex))
        render("rascunho")
        XCTAssertFalse(t.isIdlePrompt(for: .codex))
        render("", next: "outra linha")
        XCTAssertFalse(t.isIdlePrompt(for: .codex))
    }
}

extension SessionRestoreTests {
    @MainActor func testOnlyFocusedTerminalKeepsReceivingFramesWhenOccluded() {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 600, height: 420)
        let window = TerminalWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let terminal = DotTerminalView(frame: frame)
        window.contentView?.addSubview(terminal)
        XCTAssertTrue(window.makeFirstResponder(terminal))
        window.becomeKey()
        XCTAssertFalse(terminal.suspendsRenderingWhenNotVisible)
        window.resignKey()
        XCTAssertTrue(terminal.suspendsRenderingWhenNotVisible)
        window.becomeKey()
        XCTAssertFalse(terminal.suspendsRenderingWhenNotVisible)
        window.resignKey()
    }
}

extension SessionRestoreTests {
    @MainActor func testClientStartedInShellUsesSameConnectionAndCannotSendAfterDisconnect() async throws {
        _ = NSApplication.shared
        let sender = Session(directory: directory, handle: "dot-4")
        let receiver = Session(directory: directory, handle: "dot-3")
        sender.observe(.init(pid: 10, tool: .codex, conversation: nil))
        let link = Connection(a: sender, b: receiver)
        let helper = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Dot")
        XCTAssertTrue(sender.sendInstructions(to: receiver).contains("--dot-send"))
        XCTAssertTrue(receiver.sendInstructions(to: sender).contains("dot_send"))
        XCTAssertTrue(sender.toolsHint.contains("--dot-peers"))
        XCTAssertFalse(sender.receivesContext)
        XCTAssertTrue(receiver.receivesContext)
        let port = sender.bridge.name, handle = receiver.handle
        for connected in [true, false] {
            sender.bridge.receive = { request in
                if case .failure(let f) = Links.enqueue(request.message, to: request.to, from: sender, in: connected ? [link] : []) {
                    return .failure(f.text)
                }
                return .init(text: "OK")
            }
            defer { sender.bridge.receive = nil }
            let status = try await Task.detached {
                let process = Process(), input = Pipe()
                process.executableURL = helper
                process.arguments = ["--dot-send", port, handle]
                process.standardInput = input
                process.standardOutput = FileHandle.nullDevice
                try process.run()
                try input.fileHandleForWriting.write(contentsOf: Data("olá".utf8))
                try input.fileHandleForWriting.close()
                process.waitUntilExit()
                return process.terminationStatus
            }.value
            XCTAssertEqual(status, connected ? 0 : 1)
            XCTAssertEqual(receiver.pendingNotices.count, 1)
        }
    }
}

extension SessionRestoreTests {
    func testSessionEnvironmentDropsInheritedDotVariables() {
        setenv("DOT_STATUS_FILE", "/tmp/outra-instancia/estado", 1)
        defer { unsetenv("DOT_STATUS_FILE") }
        let env = Shell.environment()
        XCTAssertFalse(env.contains { $0.hasPrefix("DOT_") })
        XCTAssertTrue(env.contains("TERM_PROGRAM=Dot"))
    }
}
