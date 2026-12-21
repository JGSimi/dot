import WebKit
import XCTest
@testable import Dot

final class BrowserTests: XCTestCase {
    func testAddresses() {
        XCTAssertEqual(BrowserTarget.parse(" 3000 ")?.absoluteString, "http://localhost:3000")
        XCTAssertEqual(BrowserTarget.parse("127.0.0.1:8000/demo")?.scheme, "http")
        XCTAssertEqual(BrowserTarget.parse("example.org/demo?a=1#ok")?.absoluteString, "https://example.org/demo?a=1#ok")
        XCTAssertEqual(BrowserTarget.parse("http://example.org:8080")?.scheme, "http")
        for address in ["", "0", "99999", "não é um site", "file:///etc/passwd", "javascript:alert(1)",
                        "https://user:pass@example.org", "data:text/html,test", "ftp://example.org", "https://"] {
            XCTAssertNil(BrowserTarget.parse(address), address)
        }
    }

    func testArtifactScope() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let project = root.appendingPathComponent("Projeto", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = project.appendingPathComponent("prévia 1.html")
        let outside = root.appendingPathComponent("fora.html")
        try Data().write(to: file)
        try Data().write(to: outside)
        try fm.createSymbolicLink(at: project.appendingPathComponent("link.html"), withDestinationURL: outside)
        for name in [file.path, file.lastPathComponent, file.absoluteString] {
            XCTAssertEqual(BrowserTarget.preview(name, in: project), file.resolvingSymlinksInPath())
        }
        for name in ["../fora.html", "link.html", outside.absoluteString, "ausente.html", "javascript:alert(1)"] {
            XCTAssertNil(BrowserTarget.preview(name, in: project))
        }
        XCTAssertEqual(BrowserTarget.preview("localhost:3000/path", in: project)?.path, "/path")
    }

    @MainActor func testBrowserRendersStandaloneHTML() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try Data("<title>Artefato</title><script>document.title += ' pronto'</script>".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let page = WebPage(url: file, frame: NSRect(x: 0, y: 0, width: 768, height: 576))
        let card = page.web
        card.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(card.subviews.flatMap(\.subviews).compactMap { $0 as? WKWebView }.first)
        for _ in 0..<100 where web.title != "Artefato pronto" { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(web.title, "Artefato pronto")
        card.updateServers([])
        XCTAssertFalse(card.isStopped)
        withExtendedLifetime(page) {}
    }
}
