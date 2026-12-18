import AppKit
import SwiftTerm

/// Ajustes de teclado pensados para o Claude Code.
enum KeyRemapper {
    static func install() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let terminal = NSApp.keyWindow?.firstResponder as? TerminalView else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // ⌃⇥ navega pelo canvas: não é digitação na sessão.
            if event.keyCode != 48 || !mods.contains(.control) { (terminal as? DotTerminalView)?.onKeyDown?(event) }
            let isReturn = event.keyCode == 36 || event.keyCode == 76

            // Shift+Enter = nova linha no prompt. Se o programa ligou o protocolo de teclado
            // do kitty, o SwiftTerm já manda a tecla certa; senão mandamos ESC+CR (Meta+Enter),
            // que o Claude Code entende como quebra de linha.
            if isReturn, mods == .shift, terminal.keyboardEnhancementFlags.isEmpty {
                terminal.send(txt: "\u{1b}\r")
                return nil
            }
            return event
        }
    }
}
