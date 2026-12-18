import AppKit
import XCTest
@testable import Dot

final class PinnedTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory

    /// A lista gravada por uma versão sem os campos novos precisa abrir inteira, com conversa e posição.
    func testWorkspaceSavedByPreviousVersionStillOpens() throws {
        struct Old: Codable {
            let directory: URL, tool: SessionTool, conversation: UUID?, handle: String?, frame: NSRect?, selected: Bool, picker: Bool
        }
        let suite = "DotTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = Old(directory: directory, tool: .codex, conversation: UUID(), handle: "dot-3",
                      frame: NSRect(x: 24, y: 48, width: 816, height: 552), selected: true, picker: false)
        defaults.set(try PropertyListEncoder().encode([old]), forKey: "sessionWorkspace")
        let saved = try XCTUnwrap(Settings.sessions(in: defaults).first)
        XCTAssertEqual(saved.conversation, old.conversation)
        XCTAssertEqual(saved.handle, "dot-3")
        XCTAssertEqual(saved.frame, old.frame)
        XCTAssertNil(saved.pinned)
        XCTAssertNil(saved.asleep)
    }

    @MainActor func testSleepingSessionKeepsConversationTitleAndPlace() {
        _ = NSApplication.shared
        let id = UUID()
        let saved = SessionLocation(directory: directory, tool: .codex, conversation: id, handle: "dot-2",
                                    frame: NSRect(x: 24, y: 24, width: 816, height: 552), pinned: true, asleep: true, title: "Revisar a busca")
        let s = Session(directory: directory, handle: "dot-2", tool: .codex)
        s.restore(saved)
        s.canvasFrame = saved.frame
        s.sleep(conversation: id)
        XCTAssertEqual(s.location(selected: false), saved)
        XCTAssertEqual(s.taskTitle, "Revisar a busca")
        XCTAssertTrue(s.exited)
        XCTAssertFalse(s.promptFree(now: .greatestFiniteMagnitude))
        XCTAssertTrue(s.terminal.subviews.contains { $0 is SleepView })
    }

    /// Sem histórico em disco, a sessão fechada não oferece retomar (daria erro).
    @MainActor func testSleepingClaudeWithoutHistoryOnlyOffersNewConversation() {
        _ = NSApplication.shared
        let s = Session(directory: directory, handle: "dot-9")
        s.sleep(conversation: UUID())
        XCTAssertNil(s.conversation)
        let view = s.terminal.subviews.first { $0 is SleepView }
        let shown = view?.subviews.compactMap { $0 as? TextButton }.filter { !$0.isHidden }.map(\.title)
        XCTAssertEqual(shown, ["Começar conversa nova"])
    }

    @MainActor func testButtonsReopenAndPin() async {
        _ = NSApplication.shared
        func buttons(_ v: NSView) -> [NSView] { v.subviews.flatMap { [$0] + buttons($0) } }
        func press(_ label: String, in v: NSView) -> Bool {
            buttons(v).first { $0.accessibilityLabel() == label && !$0.isHidden }?.accessibilityPerformPress() ?? false
        }
        let s = Session(directory: directory, handle: "dot-2", tool: .codex)
        s.sleep(conversation: UUID())
        var asked: [Bool] = []
        let done = expectation(description: "reabrir")
        done.expectedFulfillmentCount = 2
        s.onWake = { _, fresh in asked.append(fresh); done.fulfill() }
        XCTAssertTrue(press("Retomar conversa", in: s.terminal))
        XCTAssertTrue(press("Começar conversa nova", in: s.terminal))
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(asked, [false, true])

        let dot = Dot(directory: directory)
        dot.sessions = [s]
        s.pinned = true
        let card = SessionCard(session: s)
        card.update(dot: dot, number: 1, focused: false, linkedTo: [])
        XCTAssertFalse(press("Fechar sessão", in: card), "fixa e fechada: sem o botão de fechar")
        XCTAssertTrue(press("Desafixar sessão", in: card))
        let header = GroupHeader()
        var pinned = 0
        header.onPin = { pinned += 1 }
        header.update(name: "loja", count: 1, color: .white, pinned: true)
        XCTAssertTrue(press("Desafixar dot", in: header))
        XCTAssertEqual(pinned, 1)
    }

    @MainActor func testWhatClosingKeeps() {
        _ = NSApplication.shared
        let dot = Dot(directory: directory)
        let a = Session(directory: directory, handle: "a"), b = Session(directory: directory, handle: "b")
        dot.sessions = [a, b]
        XCTAssertFalse(dot.keeps(a))
        a.pinned = true
        XCTAssertTrue(dot.keeps(a))
        XCTAssertFalse(dot.keeps(b))
        a.sleep(conversation: nil)
        XCTAssertFalse(dot.canClose(a), "fixa e fechada: só sai depois de desafixar")
        a.pinned = false
        XCTAssertTrue(dot.canClose(a))
        dot.pinned = true
        XCTAssertFalse(dot.keeps(b), "num dot fixo, só a última fica")
        dot.sessions = [b]
        XCTAssertTrue(dot.keeps(b))
        XCTAssertTrue(dot.canClose(b))
        b.sleep(conversation: nil)
        XCTAssertFalse(dot.canClose(b))
        XCTAssertTrue(dot.asleep)
    }

    @MainActor func testGlobalDotDoesNotOwnEveryProject() {
        let home = Dot.home
        XCTAssertEqual(Dot(directory: home).name, "Global")
        let project = home.appendingPathComponent("Developer/app")
        XCTAssertEqual(Dot.name(for: project), "app")
        XCTAssertTrue(Dot.contains(home.path, in: home))
        XCTAssertFalse(Dot.contains(project.path, in: home))
        XCTAssertTrue(Dot.contains(project.path + "/web", in: project))
        XCTAssertFalse(Dot.contains(project.path + "-2", in: project))
    }

    func testCreateProjectNeverTouchesExistingFolder() throws {
        let url = directory.appendingPathComponent("dot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try ProjectCreator.create(url)
        let file = url.appendingPathComponent("a.txt")
        try "oi".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ProjectCreator.create(url))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "oi")
    }

    func testOnlyConversationsOnDiskAreResumed() throws {
        let config = directory.appendingPathComponent("dot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: config) }
        let project = config.appendingPathComponent("projects/-tmp-x", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let id = UUID()
        XCTAssertFalse(ClaudeStatusLine.hasConversation(id, in: config))
        try "{}".write(to: project.appendingPathComponent(id.uuidString.lowercased() + ".jsonl"), atomically: true, encoding: .utf8)
        XCTAssertTrue(ClaudeStatusLine.hasConversation(id, in: config))
    }
}
