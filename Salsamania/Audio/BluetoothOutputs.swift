import CoreAudio
import CoreBluetooth
import IOBluetooth
import Observation

/// Dispositivo de audio Bluetooth emparejado con el Mac, esté conectado o no.
struct PairedAudioDevice: Hashable {
    let address: String
    let name: String
}

/// Altavoces y audífonos Bluetooth emparejados que macOS no ofrece como salida por estar desconectados.
/// Los conecta para usarlos solo en Salsamanía: si al conectarlos macOS les pasa el sonido del Mac, se devuelve
/// a donde estaba.
@Observable
final class BluetoothOutputs: NSObject {
    private(set) var paired: [PairedAudioDevice] = []
    /// Dirección del dispositivo que se está conectando.
    private(set) var connecting: String?
    private(set) var message: String?
    /// Se activa desde Ajustes: hasta entonces no se toca el Bluetooth ni macOS pide permiso.
    private(set) var enabled = UserDefaults.standard.bool(forKey: BluetoothOutputs.enabledKey)

    private static let enabledKey = "audio.showPairedBluetooth"
    /// Lo que se espera a que la salida aparezca después de conectar, y lo que se vigila la salida del Mac desde entonces.
    private static let appearTimeout = 15.0
    private static let guardTime = 5.0
    private static let defaults = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice,
                                   kAudioHardwarePropertyDefaultInputDevice]

    @ObservationIgnored private var manager: CBCentralManager?
    @ObservationIgnored private var target: IOBluetoothDevice?
    @ObservationIgnored private var previous: [AudioObjectPropertySelector: String] = [:]
    @ObservationIgnored private var onReady: ((String) -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var deadline = Date.distantPast
    @ObservationIgnored private var appeared = false

    // MARK: - Lista

    func enable() {
        enabled = true
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        refresh()
    }

    func refresh() {
        guard enabled else { return }
        switch CBCentralManager.authorization {
        case .notDetermined:
            // Crear el administrador hace que macOS pida el permiso; la respuesta llega por el delegado.
            if manager == nil { manager = CBCentralManager(delegate: self, queue: .main) }
        case .denied, .restricted:
            paired = []
            message = "Salsamanía no tiene permiso para usar Bluetooth. Actívalo en Ajustes del Sistema > Privacidad y seguridad > Bluetooth."
        default:
            if connecting == nil { message = nil }
            let audio = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
                .filter { $0.deviceClassMajor == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorAudio) }
                .compactMap { device in device.addressString.map { PairedAudioDevice(address: Self.normalize($0), name: device.name ?? $0) } }
            paired = Self.unique(audio)
        }
    }

    /// macOS puede devolver dos veces el mismo dispositivo.
    static func unique(_ devices: [PairedAudioDevice]) -> [PairedAudioDevice] {
        var seen = Set<String>()
        return devices.filter { seen.insert($0.address).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Emparejados que no están ya entre las salidas de audio.
    static func disconnected(_ paired: [PairedAudioDevice], outputs: [OutputDevice]) -> [PairedAudioDevice] {
        paired.filter { device in !outputs.contains { matches(uid: $0.uid, address: device.address) } }
    }

    static func normalize(_ address: String) -> String { address.lowercased().filter(\.isHexDigit) }

    /// El identificador de audio de un dispositivo Bluetooth empieza por su dirección: «AA-BB-CC-DD-EE-FF:output».
    static func matches(uid: String, address: String) -> Bool {
        let address = normalize(address)
        return address.count == 12 && normalize(String(uid.prefix(17))) == address
    }

    // MARK: - Conexión

    /// Conecta el dispositivo y llama a `ready` con su identificador de salida cuando macOS lo ofrece.
    func connect(_ device: PairedAudioDevice, ready: @escaping (String) -> Void) {
        guard connecting == nil else { return }
        guard let match = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?
            .first(where: { Self.normalize($0.addressString ?? "") == device.address }) else {
            message = "\(device.name) ya no está emparejado con este Mac."
            return
        }
        finish()
        target = match
        onReady = ready
        connecting = device.address
        message = "Conectando \(device.name)…"
        previous = Dictionary(uniqueKeysWithValues: Self.defaults.compactMap { selector in
            AudioDevices.defaultUID(selector).map { (selector, $0) }
        })
        // Asíncrona: si el dispositivo está apagado, tarda unos 15 s en fallar.
        if match.openConnection(self) != kIOReturnSuccess { fail() }
    }

    /// La llama IOBluetooth al terminar `openConnection(_:)`.
    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            // Se ignora la respuesta tardía de un intento anterior.
            guard let self, let connecting = self.connecting, self.timer == nil,
                  Self.normalize(device?.addressString ?? "") == connecting else { return }
            guard status == kIOReturnSuccess else { return self.fail() }
            self.deadline = Date().addingTimeInterval(Self.appearTimeout)
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.step() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func step() {
        guard let address = target?.addressString else { return finish() }
        restoreDefaults(from: address)
        if !appeared, let uid = AudioDevices.outputs().first(where: { Self.matches(uid: $0.uid, address: address) })?.uid {
            appeared = true
            deadline = Date().addingTimeInterval(Self.guardTime)
            connecting = nil
            message = nil
            onReady?(uid)
        }
        guard Date() >= deadline else { return }
        if appeared { finish() } else { fail() }
    }

    /// Solo deshace el cambio hacia el dispositivo recién conectado: cualquier otra elección es del usuario.
    private func restoreDefaults(from address: String) {
        for (selector, uid) in previous where !Self.matches(uid: uid, address: address) {
            guard let current = AudioDevices.defaultUID(selector), Self.matches(uid: current, address: address) else { continue }
            let status = AudioDevices.setDefault(selector, uid: uid)
            AudioLog.write("Bluetooth: macOS cambió su salida o entrada al conectar; se devuelve a la anterior (estado \(status))")
        }
    }

    private func fail() {
        let name = target?.name ?? "el dispositivo"
        finish()
        message = "No se pudo conectar \(name). Comprueba que esté encendido, cerca del Mac y sin usar en otro equipo."
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        target = nil
        onReady = nil
        connecting = nil
        appeared = false
        previous = [:]
    }
}

extension BluetoothOutputs: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard CBCentralManager.authorization != .notDetermined else { return }
        manager = nil
        refresh()
    }
}
