import AppKit
import Sparkle

/// Atualização automática (Sparkle). Só liga no app de distribuição: o `release.sh` põe `SUFeedURL` no Info.plist;
/// o build de desenvolvimento não tem a chave e nunca se troca pelo release.
/// Checa ao abrir e a cada hora. Com `SUAutomaticallyUpdate`, a versão nova é baixada em segundo plano; pronta, aparece
/// o botão na lateral. Sem clique, ela entra quando o app fecha: o Dot nunca se relança sozinho no meio das sessões.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()
    static let didChange = Notification.Name("DotUpdaterDidChange")

    struct Update {
        let version: String
        let notes: String
        /// Instala e reabre o Dot. `nil`: achada mas não baixada (download automático desligado); o Sparkle conduz.
        let install: (() -> Void)?
    }
    private(set) var update: Update? {
        didSet { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
    private var installing = false
    private var controller: SPUStandardUpdaterController?

    var isAvailable: Bool { controller != nil }

    func start() {
        if CommandLine.arguments.contains("--update-demo") {  // depuração: botão da lateral sem rede nem Sparkle
            update = Update(version: "9.9.9", notes: "Versão de exemplo.") { SessionStatus.log("teste: instalaria a versão nova") }
            return
        }
        let info = Bundle.main.infoDictionary ?? [:]
        guard let feed = info["SUFeedURL"] as? String, !feed.isEmpty,
              let key = info["SUPublicEDKey"] as? String, !key.isEmpty else { return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        controller = c
        // O Sparkle só aceita a checagem forçada logo depois de ligar; as outras são dele, a cada hora.
        if c.updater.automaticallyChecksForUpdates { c.updater.checkForUpdatesInBackground() }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        // Já baixada: o Sparkle não checa de novo até ela entrar; mostra a mesma pergunta do botão.
        if update?.install != nil { NSApp.sendAction(#selector(MainWindowController.installUpdate(_:)), to: nil, from: sender) }
        else { controller?.checkForUpdates(sender) }
    }

    /// Depois do "Atualizar e reabrir".
    func install() {
        guard let update else { return }
        guard let run = update.install else { controller?.checkForUpdates(nil); return }
        installing = true
        run()
    }
}

extension Updater: SPUUpdaterDelegate {
    /// `true`: quem manda instalar é o botão. Se ninguém clicar, o Sparkle instala ao fechar do mesmo jeito.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        SessionStatus.log("atualização \(item.displayVersionString) pronta")
        update = Update(version: item.displayVersionString, notes: item.itemDescription ?? "", install: immediateInstallHandler)
        return true
    }

    /// Também é chamado quando não há versão nova: só interessa se havia uma na lateral.
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        SessionStatus.log("atualização: \(error.localizedDescription)")
        guard update != nil else { return }
        update = nil
        guard installing else { return }
        installing = false
        let a = NSAlert()
        a.messageText = "Não deu para atualizar o Dot"
        a.informativeText = "Nada mudou nesta versão. Tente de novo em Dot › Buscar atualizações…"
        a.runModal()
    }
}

/// Com o download automático desligado, o aviso também é o botão, no lugar da janela do Sparkle.
extension Updater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        update = Update(version: item.displayVersionString, notes: item.itemDescription ?? "", install: nil)
    }

    func standardUserDriverWillFinishUpdateSession() {
        if update?.install == nil, update != nil { update = nil }
    }
}
