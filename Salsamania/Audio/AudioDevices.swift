import AVFoundation
import CoreAudio

struct OutputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func hasOutput(_ device: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private static func all() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func outputs() -> [OutputDevice] {
        all().filter(hasOutput).compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return OutputDevice(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid)
        }
    }

    static func defaultOutputID() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    /// Identificador del dispositivo predeterminado del Mac (salida, alertas o entrada, según `selector`).
    static func defaultUID(_ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    @discardableResult
    static func setDefault(_ selector: AudioObjectPropertySelector, uid: String) -> OSStatus {
        guard var id = all().first(where: { string($0, kAudioDevicePropertyDeviceUID) == uid }) else { return kAudioHardwareBadDeviceError }
        var addr = address(selector)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
    }

    /// Dispositivo recordado si sigue conectado; si no, la salida predeterminada del sistema.
    static func resolve(uid: String) -> AudioDeviceID? {
        if !uid.isEmpty, let match = outputs().first(where: { $0.uid == uid }) { return match.id }
        return defaultOutputID()
    }
}

/// Un AVAudioEngine atado a un dispositivo de salida concreto.
final class OutputEngine {
    let engine = AVAudioEngine()
    private(set) var deviceID: AudioDeviceID?
    var onReconfigured: (() -> Void)?
    private var observer: NSObjectProtocol?
    /// Lo último que pidió el usuario en Ajustes ("" = salida predeterminada).
    private var requestedUID: String?

    init() {
        _ = engine.mainMixerNode
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self else { return }
            AudioLog.write("Motor de audio: cambio de configuración · salida \(AudioLog.describe(self.engine.outputNode.outputFormat(forBus: 0)))")
            self.reassertDevice()
            self.start()
            self.onReconfigured?()
        }
    }

    /// Si el motor se reconfigura solo (por ejemplo al cambiar la salida predeterminada del Mac),
    /// se vuelve a fijar el dispositivo en el que estaba, siempre que siga conectado.
    private func reassertDevice() {
        guard !engine.isRunning, var id = deviceID, let unit = engine.outputNode.audioUnit,
              AudioDevices.outputs().contains(where: { $0.id == id }) else { return }
        var current = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &current, &size)
        guard current != id else { return }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, size)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        AudioLog.write("Motor de audio: se mantiene la salida \(id) (estado \(status))")
    }

    /// `keepCurrent`: hay algo sonando. En ese caso, si el usuario no eligió otra salida y el dispositivo
    /// actual sigue conectado, no se toca nada aunque cambie la salida predeterminada del Mac.
    func setDevice(uid: String, keepCurrent: Bool = false) {
        if keepCurrent, uid == requestedUID, engine.isRunning, let current = deviceID,
           AudioDevices.outputs().contains(where: { $0.id == current }) { return }
        requestedUID = uid
        let target = AudioDevices.resolve(uid: uid)
        guard target != deviceID || !engine.isRunning else { return }
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }
        var applied = target
        if var id = target, let unit = engine.outputNode.audioUnit {
            let size = UInt32(MemoryLayout<AudioDeviceID>.size)
            var status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, size)
            if status != noErr, var fallback = AudioDevices.defaultOutputID(), fallback != id {
                // El dispositivo elegido no está disponible: se usa la salida predeterminada.
                NSLog("No se pudo usar la salida elegida (\(status)); se usa la predeterminada")
                status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &fallback, size)
                applied = fallback
            }
            if status != noErr { NSLog("No se pudo cambiar la salida de audio (\(status))") }
        }
        deviceID = applied
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        AudioLog.write("Motor de audio: salida \(applied.map(String.init) ?? "predeterminada") · \(AudioLog.describe(engine.outputNode.outputFormat(forBus: 0)))")
        start()
        if wasRunning { onReconfigured?() }
    }

    func start() {
        guard !engine.isRunning else { return }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            NSLog("No se pudo iniciar el motor de audio: \(error.localizedDescription)")
        }
    }
}
