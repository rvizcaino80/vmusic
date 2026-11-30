import Foundation
import Sparkle

/// Actualizaciones automáticas con Sparkle. La dirección del archivo de versiones y la clave
/// pública van en Info.plist (SUFeedURL y SUPublicEDKey, definidos en project.yml).
final class Updater: ObservableObject {
    static let shared = Updater()

    private var controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false
    private var observation: NSKeyValueObservation?

    /// La compilación tiene clave pública: sin ella Sparkle no puede validar nada.
    static var isConfigured: Bool {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        return !key.isEmpty && key != "PENDIENTE"
    }

    /// Arranca el actualizador. No se usa en pruebas automáticas.
    func start() {
        guard controller == nil, Updater.isConfigured, !AppModel.isTestRun else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            DispatchQueue.main.async { self?.canCheck = updater.canCheckForUpdates }
        }
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            objectWillChange.send()
        }
    }

    var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }
}
