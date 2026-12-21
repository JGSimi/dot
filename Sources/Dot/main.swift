import AppKit

if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--dot-mcp",
   CommandLine.arguments.count == 3 || (CommandLine.arguments.count == 5 && CommandLine.arguments[3] == "--brain-root") {
    DotMCP.run(port: CommandLine.arguments[2])
    exit(0)
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--dot-send" {
    let data = FileHandle.standardInput.readData(ofLength: 4097)
    guard data.count <= 4096, let message = String(data: data, encoding: .utf8),
          !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        print("Informe uma mensagem de até 4096 bytes na entrada padrão.")
        exit(1)
    }
    let reply = SessionBridge.send(.init(to: CommandLine.arguments[3], message: message), to: CommandLine.arguments[2])
    print(reply.text)
    exit(reply.isError ? 1 : 0)
}

// Hook PermissionRequest com o aceite automático ligado: imprime a decisão que aceita, ou nada.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--dot-permission" {
    exit(PermissionPolicy.runHook(project: CommandLine.arguments[2]))
}

// Os mesmos pedidos do servidor MCP, para o cliente aberto à mão no shell da sessão.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--dot-peers" {
    let reply = SessionBridge.send(.init(action: .peers), to: CommandLine.arguments[2])
    print(reply.text)
    exit(reply.isError ? 1 : 0)
}

if (4...5).contains(CommandLine.arguments.count), CommandLine.arguments[1] == "--dot-screen" {
    let lines = CommandLine.arguments.count == 5 ? Int(CommandLine.arguments[4]) : nil
    let reply = SessionBridge.send(.init(action: .screen, to: CommandLine.arguments[3], lines: lines), to: CommandLine.arguments[2])
    print(reply.text)
    exit(reply.isError ? 1 : 0)
}

// Em tela cheia o relógio da NSView pode espaçar os quadros do terminal.
// O SwiftTerm consulta esta opção ao ligar cada terminal à janela.
setenv("SWIFTTERM_FORCE_CVDISPLAYLINK", "1", 0)
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
