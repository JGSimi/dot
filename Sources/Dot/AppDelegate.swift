import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [MainWindowController] = []
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.start()
        NSApp.mainMenu = MainMenu.build()
        keyMonitor = KeyRemapper.install()
        Brain.prepare()
        SessionStatus.prepare()
        ClaudeStatusLine.prepare()
        openWindow(sessions: Settings.initialSessions())
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Fechar a janela já perguntou; aqui, ⌘Q e a atualização.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        windows.isEmpty || MainWindowController.confirmUnsavedFiles() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        windows.forEach { $0.saveForTermination() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func openWindow(sessions: [SessionLocation]) {
        let controller = MainWindowController(sessions: sessions)
        controller.onClose = { [weak self, weak controller] in
            self?.windows.removeAll { $0 === controller }
        }
        windows.append(controller)
        controller.showWindow(nil)
    }

    /// Só é chamado quando não há janela aberta (senão a janela atende primeiro).
    @objc func newDot(_ sender: Any?) {
        guard let project = FolderPicker.chooseProject(startingAt: nil) else { return }
        openWindow(sessions: [project])
    }
}
