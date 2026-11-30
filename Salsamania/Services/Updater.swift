import Foundation
import Sparkle

/// Actualizaciones con Sparkle. Solo se buscan al abrir la app (si el usuario lo deja activado)
/// o a mano; nunca durante la sesión, para que no aparezca una ventana en medio de un evento. La dirección del archivo de versiones y la clave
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
        // Sin búsquedas programadas de Sparkle: la única automática es la del arranque.
        controller.updater.automaticallyChecksForUpdates = false
        if checksOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { controller.updater.checkForUpdatesInBackground() }
        }
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            DispatchQueue.main.async { self?.canCheck = updater.canCheckForUpdates }
        }
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    private static let launchKey = "updates.checkOnLaunch"

    /// Buscar actualizaciones cada vez que se abre la app. Activado por defecto.
    var checksOnLaunch: Bool {
        get { UserDefaults.standard.object(forKey: Self.launchKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.launchKey)
            objectWillChange.send()
        }
    }

    var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }
}
