import Network
import XCTest
@testable import Dot

final class LocalhostTests: XCTestCase {
    private func server(_ port: Int, pid: Int32, title: String? = "Página", dir: String = "/tmp/projeto", started: Date? = nil) -> LocalServer {
        LocalServer(port: port, pid: pid, command: "node", directory: URL(fileURLWithPath: dir), title: title, started: started)
    }

    func testRefusalIsAskedAgainWithGrowingWait() {
        let now = Date()
        var p = LocalServers.Probe.none(after: nil, http: true, now: now)
        var waits = [p.wait]
        for _ in 0..<6 { p = .none(after: p, http: true, now: now); waits.append(p.wait) }
        XCTAssertEqual(waits, [2, 4, 8, 16, 32, 60, 60])
        XCTAssertEqual(p.next, now.addingTimeInterval(60))
        XCTAssertEqual(LocalServers.Probe.none(after: nil, http: false, now: now).wait, 60)
        // Página que saiu do ar recomeça do intervalo curto.
        XCTAssertEqual(LocalServers.Probe.none(after: .page("x"), http: true, now: now).wait, 2)
    }

    /// O caso do João: a porta responde 404 enquanto a página não existe, e depois passa a abrir.
    func testPageThatStartsWith404Appears() throws {
        var ready = false
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { c in
            c.start(queue: .main)
            c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                let body = ready ? "<title>Minha LP</title>" : ""
                let head = "HTTP/1.1 \(ready ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                c.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        let up = expectation(description: "no ar")
        listener.stateUpdateHandler = { if $0 == .ready { up.fulfill() } }
        listener.start(queue: .main)
        defer { listener.cancel() }
        wait(for: [up], timeout: 5)
        let port = Int(try XCTUnwrap(listener.port).rawValue)

        func ask(_ last: LocalServers.Probe?) -> LocalServers.Probe? {
            var answer: LocalServers.Probe?
            let done = expectation(description: "resposta")
            LocalServers.ask(port, last: last) { a in DispatchQueue.main.async { answer = a; done.fulfill() } }
            wait(for: [done], timeout: 5)
            return answer
        }
        let first = try XCTUnwrap(ask(nil))
        XCTAssertFalse(first.page)
        XCTAssertLessThan(first.next, Date().addingTimeInterval(3))
        ready = true
        XCTAssertEqual(ask(first), .page("Minha LP"))
    }

    func testOnlyInternalPortsAreHidden() {
        // vercel dev: 3050 e a porta alta dele, na mesma pasta.
        XCTAssertEqual(LocalServers.distinct([server(61268, pid: 2), server(3050, pid: 1)]).map(\.port), [3050])
        // Dois servidores de verdade com o mesmo título: os dois aparecem.
        XCTAssertEqual(LocalServers.distinct([server(4173, pid: 2), server(3000, pid: 1)]).map(\.port), [3000, 4173])
        XCTAssertEqual(LocalServers.distinct([server(4400, pid: 1), server(4000, pid: 1)]).map(\.port), [4000])
        XCTAssertEqual(LocalServers.distinct([server(50001, pid: 1), server(50002, pid: 2)]).map(\.port), [50001])
    }

    func testAgeOnlyForForgottenServers() {
        let now = Date()
        XCTAssertNil(server(1, pid: 1, started: now.addingTimeInterval(-3600)).age(now: now))
        XCTAssertEqual(server(1, pid: 1, started: now.addingTimeInterval(-90_000)).age(now: now), "aberto há 1 dia")
        XCTAssertEqual(server(1, pid: 1, started: now.addingTimeInterval(-9.5 * 86_400)).age(now: now), "aberto há 9 dias")
    }

    func testDescendants() {
        let table: [(pid: Int32, parent: Int32)] = [(10, 1), (11, 10), (12, 11), (20, 1)]
        XCTAssertEqual(Set(LocalServers.descendants(of: 10, in: table)), [11, 12])
        XCTAssertEqual(LocalServers.descendants(of: 20, in: table), [])
    }

    /// Encerra o processo da porta e o filho dele; com o dono da porta trocado, não mexe em ninguém.
    func testStopEndsServerAndChildren() throws {
        let port = 43_917
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-MIO::Socket::INET", "-e",
                       "my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => '127.0.0.1', LocalPort => \(port)) or die; my $c = fork; if (!$c) { close $s; sleep 60; exit } $| = 1; print \"$c\\n\"; sleep 60"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        defer { if p.isRunning { p.terminate() } }
        let child = try XCTUnwrap(Int32(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        func stop(_ pid: Int32) -> Bool? {
            var ok: Bool?
            let done = expectation(description: "encerrou")
            LocalServers.stop(server(port, pid: pid)) { ok = $0; done.fulfill() }
            wait(for: [done], timeout: 10)
            return ok
        }
        _ = stop(getpid())   // não é o dono da porta
        XCTAssertTrue(p.isRunning)
        XCTAssertEqual(stop(p.processIdentifier), true)
        p.waitUntilExit()
        let gone = Date().addingTimeInterval(3)
        while kill(child, 0) == 0, Date() < gone { usleep(50_000) }
        XCTAssertNotEqual(kill(child, 0), 0)
    }
}
