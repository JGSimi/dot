import AppKit

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--dot-mcp" {
    DotMCP.run(port: CommandLine.arguments[2])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
