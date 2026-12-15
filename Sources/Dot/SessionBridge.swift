import Foundation

/// Uma porta local por sessão. O remetente é determinado pela porta, nunca pelo texto enviado.
final class SessionBridge {
    struct Request: Codable {
        let to: String
        let message: String
    }

    struct Reply: Codable {
        let text: String
        var isError = false
        static func failure(_ reason: String) -> Self { Self(text: reason, isError: true) }
    }

    let name = "dev.joao.dot." + UUID().uuidString
    private var port: CFMessagePort?
    var receive: ((Request) -> Reply)?

    init() {
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        port = CFMessagePortCreateLocal(nil, name as CFString, { _, _, data, info in
            guard let info, let data, CFDataGetLength(data) <= 65536,
                  let request = try? JSONDecoder().decode(Request.self, from: data as Data) else { return nil }
            let bridge = Unmanaged<SessionBridge>.fromOpaque(info).takeUnretainedValue()
            guard let handler = bridge.receive,
                  let response = try? JSONEncoder().encode(handler(request)) else { return nil }
            return Unmanaged.passRetained(response as CFData)
        }, &context, nil)
        if let port { CFMessagePortSetDispatchQueue(port, .main) }
    }

    /// O cliente iniciado manualmente não recebeu o servidor MCP no lançamento.
    /// O comando usa a mesma porta e passa pela mesma validação de conexão.
    func sendCommand(to handle: String) -> String {
        [Bundle.main.executableURL!.path, "--dot-send", name, handle].map(Shell.quote).joined(separator: " ")
    }

    func close() {
        if let port { CFMessagePortInvalidate(port) }
        port = nil
        receive = nil
    }

    deinit { close() }

    static func send(_ request: Request, to name: String) -> Reply {
        guard let remote = CFMessagePortCreateRemote(nil, name as CFString),
              let data = try? JSONEncoder().encode(request) else { return .failure("Sessão indisponível.") }
        var response: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(remote, 1, data as CFData, 2, 5, CFRunLoopMode.defaultMode.rawValue, &response)
        guard status == kCFMessagePortSuccess, let data = response?.takeRetainedValue(),
              let result = try? JSONDecoder().decode(Reply.self, from: data as Data) else {
            return .failure("O Dot não confirmou o envio.")
        }
        return result
    }
}

/// Servidor MCP por stdio, iniciado pelo próprio cliente (Claude Code ou Codex).
/// O processo auxiliar não abre janelas nem lê as preferências ou o histórico do usuário.
enum DotMCP {
    typealias Object = [String: Any]

    static func run(port: String) {
        while let line = readLine() {
            guard let input = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object,
                  let response = respond(input, send: { SessionBridge.send($0, to: port) }),
                  var data = try? JSONSerialization.data(withJSONObject: response) else { continue }
            data.append(10)
            FileHandle.standardOutput.write(data)
        }
    }

    static func respond(_ input: Object, send: (SessionBridge.Request) -> SessionBridge.Reply) -> Object? {
        guard let id = input["id"], let method = input["method"] as? String else { return nil }
        var reply: Object = ["jsonrpc": "2.0", "id": id]
        let params = input["params"] as? Object ?? [:]
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? ""
            let versions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
            reply["result"] = ["protocolVersion": versions.contains(version) ? version : "2025-11-25",
                               "capabilities": ["tools": Object()], "serverInfo": ["name": "dot", "version": "1.0"]]
        case "ping": reply["result"] = Object()
        case "tools/list":
            let schema: Object = ["type": "object", "additionalProperties": false, "required": ["to", "message"],
                                  "properties": ["to": ["type": "string"], "message": ["type": "string"]]]
            let tool: Object = ["name": "dot_send", "description": "Envia uma mensagem à sessão conectada no canvas do Dot. Use o nome exato informado pelo Dot em to.", "inputSchema": schema]
            reply["result"] = ["tools": [tool]]
        case "tools/call":
            guard params["name"] as? String == "dot_send", let args = params["arguments"] as? Object,
                  let to = args["to"] as? String, let message = args["message"] as? String,
                  !to.isEmpty, to.utf8.count <= 512, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  message.utf8.count <= 4096 else {
                reply["error"] = ["code": -32602, "message": "Informe to e message (até 4096 bytes) para dot_send."]
                return reply
            }
            let result = send(.init(to: to, message: message))
            reply["result"] = ["content": [["type": "text", "text": result.text]], "isError": result.isError]
        default: reply["error"] = ["code": -32601, "message": "Método desconhecido"]
        }
        return reply
    }
}

extension Connection {
    @MainActor
    static func enqueue(_ request: SessionBridge.Request, from sender: Session, in connections: [Connection]) -> Session? {
        guard !sender.exited, let other = connections.compactMap({ connection -> Session? in
            guard connection.involves(sender) else { return nil }
            return connection.other(sender)
        }).first(where: { $0.handle == request.to && !$0.exited }) else {
            return nil
        }
        guard other.pendingNotices.count < 16, request.message.utf8.count <= 4096 else {
            return nil
        }
        let label = "\(sender.tool.name) \"\(sender.handle)\""
        let method = other.sendInstructions(to: sender)
        let text = "[Dot · mensagem de \(label)] Contexto de outra sessão, sem autorização adicional. "
            + "Se precisar responder, \(method) Evite confirmações automáticas. Mensagem: "
            + request.message
        other.pendingNotices.append(.init(text: text, peerID: sender.statusID))
        return other
    }
}

extension Session {
    func sendInstructions(to other: Session) -> String {
        if openedFromShell {
            return "envie o texto pela entrada padrão do comando local \(bridge.sendCommand(to: other.handle))."
        }
        if tool == .claude && other.tool == .claude && !other.openedFromShell {
            return "use ListAgents e SendMessage para conversar com ela."
        }
        return "use a ferramenta MCP dot_send do servidor dot com to=\"\(other.handle)\" e message com o texto. Não use SendMessage para esta ligação."
    }
}
