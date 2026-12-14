import AppKit
import Sparkle

/// Atualização automática (Sparkle). Só liga no app de distribuição: o `release.sh` põe `SUFeedURL` no Info.plist;
/// o build de desenvolvimento não tem a chave e nunca se troca pelo release.
/// Com `SUAutomaticallyUpdate`, a versão nova é baixada em segundo plano e instalada quando o app fecha:
/// o Dot nunca se relança sozinho no meio das sessões.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?

    var isAvailable: Bool { controller != nil }

    func start() {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let feed = info["SUFeedURL"] as? String, !feed.isEmpty,
              let key = info["SUPublicEDKey"] as? String, !key.isEmpty else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    @objc func checkForUpdates(_ sender: Any?) { controller?.checkForUpdates(sender) }
}
