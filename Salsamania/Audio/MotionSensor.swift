import AppKit
import CoreGraphics
import IOKit.hid

/// Golpes en la carcasa del MacBook, leídos del acelerómetro interno (Mac con Apple Silicon).
/// El sensor se lee en un hilo propio (unas 800 lecturas por segundo) y cada golpe se avisa en el hilo principal.
/// Si el Mac no tiene el sensor o no se puede abrir, `start()` devuelve falso y no hace nada.
final class MotionTapDetector: @unchecked Sendable {
    /// Se llama en el hilo principal con cada golpe detectado.
    var onTap: (@MainActor () -> Void)?

    /// 1 g son unas 65 500 unidades. Un golpecito con el dedo da cientos o miles de unidades de cambio
    /// entre dos lecturas; el ruido en reposo, unas decenas.
    private static let minThreshold: Double = 650
    private static let noiseFactor: Double = 9
    /// Tiempo mínimo entre dos golpes: el rebote de un mismo golpe no cuenta dos veces.
    private static let refractory: TimeInterval = 0.14
    /// Una tecla o un clic también sacuden la carcasa: los golpes tan cerca de uno no cuentan.
    private static let inputGuard: TimeInterval = 0.2

    private let lock = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var manager: IOHIDManager?
    private var buffer: UnsafeMutablePointer<UInt8>?
    // Solo se tocan desde el hilo del sensor.
    private var previous: (Int32, Int32, Int32)?
    private var noise: Double = 60
    private var lastTap = Date.distantPast

    deinit { stop() }

    /// Empieza a escuchar. Devuelve si el sensor está disponible.
    @discardableResult
    func start() -> Bool {
        lock.lock()
        if thread != nil { lock.unlock(); return true }
        lock.unlock()
        let ready = DispatchSemaphore(value: 0)
        var available = false
        let thread = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            available = self.open()
            ready.signal()
            guard available else { return }
            CFRunLoopRun()
            self.close()
        }
        thread.name = "Salsamania.MotionSensor"
        thread.qualityOfService = .userInteractive
        lock.lock(); self.thread = thread; lock.unlock()
        thread.start()
        _ = ready.wait(timeout: .now() + 2)
        if !available {
            lock.lock(); self.thread = nil; lock.unlock()
        }
        return available
    }

    func stop() {
        lock.lock()
        let loop = runLoop
        runLoop = nil
        thread = nil
        lock.unlock()
        if let loop { CFRunLoopStop(loop) }
    }

    /// En el hilo del sensor: activa el acelerómetro y se suscribe a sus lecturas.
    private func open() -> Bool {
        // Activa el sensor (no hace falta ser administrador en los Mac con Apple Silicon).
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDriver"), &iterator) == KERN_SUCCESS {
            var service = IOIteratorNext(iterator)
            while service != 0 {
                IORegistryEntrySetCFProperty(service, "SensorPropertyReportingState" as CFString, 1 as CFNumber)
                IORegistryEntrySetCFProperty(service, "SensorPropertyPowerState" as CFString, 1 as CFNumber)
                IORegistryEntrySetCFProperty(service, "ReportInterval" as CFString, 1000 as CFNumber)
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            IOObjectRelease(iterator)
        }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDPrimaryUsagePageKey: 0xFF00, kIOHIDPrimaryUsageKey: 3] as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return false }
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        guard let accel = devices.first(where: { (IOHIDDeviceGetProperty($0, kIOHIDProductKey as CFString) as? String) == "accel" }) else {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            return false
        }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(accel, buffer, 64, { context, _, _, _, _, report, length in
            guard let context, length >= 18 else { return }
            func int32(_ offset: Int) -> Int32 {
                Int32(bitPattern: UInt32(report[offset]) | UInt32(report[offset + 1]) << 8
                      | UInt32(report[offset + 2]) << 16 | UInt32(report[offset + 3]) << 24)
            }
            Unmanaged<MotionTapDetector>.fromOpaque(context).takeUnretainedValue().handle((int32(6), int32(10), int32(14)))
        }, context)
        let loop = CFRunLoopGetCurrent()
        IOHIDManagerScheduleWithRunLoop(manager, loop!, CFRunLoopMode.defaultMode.rawValue)
        lock.lock()
        self.manager = manager
        self.buffer = buffer
        self.runLoop = loop
        lock.unlock()
        return true
    }

    private func close() {
        lock.lock()
        let manager = self.manager, buffer = self.buffer
        self.manager = nil
        self.buffer = nil
        lock.unlock()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        buffer?.deallocate()
        previous = nil
    }

    private func handle(_ sample: (Int32, Int32, Int32)) {
        defer { previous = sample }
        guard let p = previous else { return }
        let dx = Double(sample.0 - p.0), dy = Double(sample.1 - p.1), dz = Double(sample.2 - p.2)
        let change = (dx * dx + dy * dy + dz * dz).squareRoot()
        let threshold = max(Self.minThreshold, noise * Self.noiseFactor)
        guard change > threshold else {
            // El ruido de fondo se adapta despacio (vibraciones de la mesa, altavoces…).
            noise += (change - noise) * 0.002
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastTap) > Self.refractory else { return }
        lastTap = now
        // Si se acaba de pulsar una tecla o hacer clic (en cualquier app), el golpe viene de ahí.
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let sinceClick = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        guard sinceKey > Self.inputGuard, sinceClick > Self.inputGuard else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onTap?() }
        }
    }
}
