import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Control remoto: una página web que la app sirve en la red local para manejar la música desde el teléfono.
/// Está apagado hasta que el usuario lo activa en Ajustes. El enlace lleva una clave: sin ella no se entra.
@Observable
final class RemoteControl {
    enum Status: Equatable {
        case off
        case running
        case failed(String)
    }

    private(set) var status: Status = .off
    /// Clave del enlace. Quien no la tenga recibe «No encontrado».
    private(set) var token: String
    private(set) var port: UInt16 = 0

    var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "remote.enabled")
            enabled ? start() : stop()
        }
    }

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var server: HTTPServer?
    @ObservationIgnored private var libraryRevision = 1
    @ObservationIgnored private var songsCache: (revision: Int, data: Data)?
    @ObservationIgnored private let covers = NSCache<NSString, NSData>()
    @ObservationIgnored private var icon: Data?
    @ObservationIgnored private let files = DispatchQueue(label: "salsamania.remote.files", qos: .userInitiated)

    /// Puertos que se prueban, en orden. Casi siempre queda el primero, así el enlace guardado en el teléfono sigue sirviendo.
    static let ports: [UInt16] = [47810, 47811, 47812, 47813]

    init() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "remote.token") ?? ""
        let key = saved.count >= 12 ? saved : RemoteControl.newToken()
        token = key
        enabled = defaults.bool(forKey: "remote.enabled")
        if key != saved { defaults.set(key, forKey: "remote.token") }
    }

    private static func newToken() -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<14).map { _ in alphabet.randomElement()! })
    }

    // MARK: - Encendido

    func startIfEnabled() {
        if enabled { start() }
    }

    private func start() {
        let server = HTTPServer { [weak self] request, respond in
            guard let self else { return respond(.notFound) }
            self.handle(request, respond)
        }
        do {
            try server.start(ports: RemoteControl.ports)
            self.server = server
            port = server.port
            status = .running
        } catch {
            self.server = nil
            port = 0
            status = .failed("No se pudo abrir el puerto \(RemoteControl.ports[0]): lo está usando otra app.")
        }
    }

    private func stop() {
        server?.stop()
        server = nil
        port = 0
        status = .off
    }

    /// Cambia la clave: los teléfonos que tenían el enlace anterior dejan de entrar.
    func renewToken() {
        token = RemoteControl.newToken()
        UserDefaults.standard.set(token, forKey: "remote.token")
    }

    /// La biblioteca cambió: los teléfonos conectados vuelven a pedir la lista de canciones.
    func libraryChanged() {
        libraryRevision += 1
    }

    // MARK: - Enlaces

    /// Enlace principal, con el nombre del Mac en la red (sirve aunque cambie su dirección IP).
    var link: String? {
        guard status == .running else { return nil }
        if let name = LocalNetwork.bonjourName { return "http://\(name):\(port)/\(token)/" }
        return addressLinks.first
    }

    /// Enlaces con la dirección IP, para teléfonos que no encuentran el Mac por su nombre.
    var addressLinks: [String] {
        guard status == .running else { return [] }
        return LocalNetwork.ipv4Addresses.map { "http://\($0):\(port)/\(token)/" }
    }

    // MARK: - Peticiones

    /// Se llama en la cola del servidor. Todo lo que toca el estado de la app salta al hilo principal.
    private func handle(_ request: HTTPRequest, _ respond: @escaping (HTTPResponse) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let model = self.model else { return respond(.notFound) }
            let prefix = "/" + self.token
            guard request.path == prefix || request.path.hasPrefix(prefix + "/") else { return respond(.notFound) }
            if request.path == prefix { return respond(.redirect(to: prefix + "/")) }
            let route = String(request.path.dropFirst(prefix.count + 1))
            let isRead = request.method == "GET" || request.method == "HEAD"

            switch route {
            case "" where isRead:
                guard let url = Bundle.main.url(forResource: "remote", withExtension: "html"), let page = try? Data(contentsOf: url) else {
                    return respond(.text("Falta la página del control remoto", status: 500))
                }
                respond(.data(page, type: "text/html; charset=utf-8"))
            case "manifest.json" where isRead:
                respond(.json(RemoteControl.manifest))
            case "icon.png" where isRead:
                if self.icon == nil { self.icon = RemoteControl.makeIcon() }
                respond(self.icon.map { .data($0, type: "image/png") } ?? .notFound)
            case "api/state" where isRead:
                respond(.json(self.state(model)))
            case "api/songs" where isRead:
                respond(.data(self.songsData(model), type: "application/json; charset=utf-8"))
            case "api/playlists" where isRead:
                let lists = (try? model.db.loadPlaylists()) ?? []
                respond(.json(lists.map { ["id": $0.id, "name": $0.name, "count": $0.songCount] }))
            case "api/cmd" where request.method == "POST":
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
                let error = self.run(body, model)
                var out: [String: Any] = ["ok": error == nil, "state": self.state(model)]
                if let error { out["error"] = error }
                respond(.json(out))
            default:
                if isRead, route.hasPrefix("cover/") {
                    self.cover(String(route.dropFirst(6)), respond)
                } else if isRead, route.hasPrefix("audio/"), let id = Int64(route.dropFirst(6)),
                          let song = model.library.song(id), !model.library.missingFiles.contains(id) {
                    let url = song.fileURL
                    let range = request.headers["range"]
                    self.files.async {
                        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return respond(.notFound) }
                        respond(.file(data, type: "audio/mpeg", range: range))
                    }
                } else {
                    respond(.notFound)
                }
            }
        }
    }

    // MARK: - Estado

    private static func json(_ song: Song) -> [String: Any] {
        var out: [String: Any] = ["id": song.id, "name": song.name, "artist": song.artistsJoined, "dur": song.duration,
                                  "plays": song.playCount, "ytid": song.ytid]
        if let bpm = song.bpm { out["bpm"] = Int(bpm.rounded()) }
        if let key = song.musicalKey { out["key"] = key }
        if let start = song.start, start > 0 { out["start"] = start }
        return out
    }

    private func state(_ model: AppModel) -> [String: Any] {
        let mixer = model.mixer
        let deck = mixer.activeDeck
        var out: [String: Any] = [
            "lib": libraryRevision,
            "playing": mixer.isAnySounding,
            "canPlay": mixer.canPlay,
            "canPause": mixer.canPause,
            "canNext": mixer.canNext,
            "queue": mixer.queue.map { ["e": $0.id.uuidString, "id": $0.song.id] as [String: Any] },
        ]
        if let label = mixer.undoLabel { out["undo"] = label }
        out["volume"] = Int((model.audio.volume * 100).rounded())
        out["muted"] = model.audio.isMuted
        out["decks"] = model.audio.decks.map { deck -> [String: Any] in
            var item: [String: Any] = ["name": deck.name, "canLoad": mixer.canLoad(into: deck)]
            if deck.status.isSounding { item["busy"] = "sonando" } else if deck.status == .loading { item["busy"] = "cargando" }
            return item
        }
        if let target = mixer.deckForNext { out["nextDeck"] = target.name }
        let effects = model.audio.effects
        out["effects"] = effects.pads.map { ["id": $0.id, "emoji": $0.emoji, "name": $0.name, "on": effects.playing[$0.id] != nil] as [String: Any] }
        if let deck, let song = deck.song {
            out["now"] = ["song": RemoteControl.json(song), "pos": deck.position, "start": deck.startMark, "end": deck.endMark,
                          "rate": deck.status == .playing ? deck.rate : 0, "canSeek": deck.canSeek] as [String: Any]
        }
        // La siguiente: la que espera en el otro deck o, si no hay, la primera de la cola.
        let waiting = model.audio.decks.first { $0 !== deck && $0.song != nil && !$0.status.isSounding }
        if let next = waiting?.song ?? mixer.queue.first?.song { out["next"] = RemoteControl.json(next) }
        return out
    }

    private func songsData(_ model: AppModel) -> Data {
        if let cache = songsCache, cache.revision == libraryRevision { return cache.data }
        let missing = model.library.missingFiles
        let songs = model.library.songs.filter { !missing.contains($0.id) }.map(RemoteControl.json)
        let data = (try? JSONSerialization.data(withJSONObject: ["lib": libraryRevision, "songs": songs] as [String: Any])) ?? Data("{}".utf8)
        songsCache = (libraryRevision, data)
        return data
    }

    // MARK: - Órdenes

    /// Ejecuta una orden del teléfono. Devuelve el texto del error, o nil si se hizo.
    private func run(_ body: [String: Any], _ model: AppModel) -> String? {
        let mixer = model.mixer
        func int(_ key: String) -> Int64? { (body[key] as? NSNumber)?.int64Value }
        func entry() -> UUID? { (body["entry"] as? String).flatMap(UUID.init(uuidString:)) }
        func songs() -> [Song] {
            let ids = (body["ids"] as? [NSNumber] ?? []).map(\.int64Value)
            return ids.compactMap { model.library.song($0) }.filter { !model.library.missingFiles.contains($0.id) }
        }

        switch body["cmd"] as? String {
        case "play": mixer.play()
        case "pause": mixer.pause()
        case "toggle": mixer.togglePlayPause()
        case "next": mixer.next()
        case "mix": mixer.mixNow()
        case "restart": mixer.restartCurrent()
        case "seek":
            guard let deck = mixer.activeDeck, deck.canSeek, let pos = (body["pos"] as? NSNumber)?.doubleValue else { return "No se puede mover ahora" }
            // Igual que con el teclado: no se entra en los últimos 10 s, donde empieza la mezcla.
            deck.seek(to: min(max(deck.startMark, pos), max(deck.startMark, deck.endMark - 10)))
            model.updateNowPlaying()
        case "add":
            let list = songs()
            guard !list.isEmpty else { return "Esa canción ya no está en la biblioteca" }
            mixer.add(list, mode: body["mode"] as? String == "next" ? .prepend : .append)
        case "playNow":
            let list = songs()
            guard !list.isEmpty else { return "Esa canción ya no está en la biblioteca" }
            mixer.playNow(list)
        case "remove":
            guard let id = entry() else { return "Falta la fila" }
            mixer.remove(entry: id)
        case "move":
            guard let id = entry(), let to = int("to") else { return "Falta la fila" }
            mixer.move(entry: id, to: Int(to))
        case "mute":
            model.audio.isMuted = body["on"] as? Bool ?? !model.audio.isMuted
        case "volume":
            guard let value = (body["value"] as? NSNumber)?.doubleValue else { return "Falta el volumen" }
            model.audio.volume = min(1, max(0, value / 100))
        case "loadNext":
            // A continuación: en el deck que sonará después. Si ese deck no admite carga ahora, queda la primera de la cola.
            if let id = entry() {
                if let deck = mixer.deckForNext { mixer.load(entry: id, into: deck, previousFirst: true) } else { mixer.move(entry: id, to: 0) }
            } else {
                guard let song = songs().first else { return "Esa canción ya no está en la biblioteca" }
                if let deck = mixer.deckForNext { mixer.load(song, into: deck) } else { mixer.add([song], mode: .prepend) }
            }
        case "loadDeck":
            guard let deck = model.audio.decks.first(where: { $0.name == body["deck"] as? String }) else { return "Falta el deck" }
            guard mixer.canLoad(into: deck) else { return "El deck \(deck.name) está \(deck.status == .loading ? "cargando" : "sonando")" }
            if let id = entry() {
                mixer.load(entry: id, into: deck)
            } else {
                guard let song = songs().first else { return "Esa canción ya no está en la biblioteca" }
                mixer.load(song, into: deck)
            }
        case "effect":
            // Igual que en el panel: si el efecto ya está sonando, lo corta.
            guard let pad = model.audio.effects.pads.first(where: { $0.id == body["id"] as? String }) else { return "Ese efecto ya no existe" }
            model.audio.effects.trigger(pad)
        case "shuffle": mixer.shuffle(afterSelection: false)
        case "undo": mixer.undo()
        case "playlist":
            guard let id = int("id"), let ids = try? model.db.playlistSongIDs(id: id) else { return "No se encontró la playlist" }
            let list = ids.compactMap { model.library.song($0) }.filter { !model.library.missingFiles.contains($0.id) }
            guard !list.isEmpty else { return "La playlist no tiene canciones que se puedan reproducir" }
            switch body["mode"] as? String {
            case "now": mixer.playNow(list)
            case "replace": mixer.replaceQueue(with: list)
            default: mixer.add(list, mode: .append)
            }
        default:
            return "Orden desconocida"
        }
        return nil
    }

    // MARK: - Portadas e icono

    private func cover(_ name: String, _ respond: @escaping (HTTPResponse) -> Void) {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !name.isEmpty, name.count <= 64, name.unicodeScalars.allSatisfy(allowed.contains) else { return respond(.notFound) }
        let covers = self.covers
        files.async {
            if let hit = covers.object(forKey: name as NSString) {
                return respond(.data(hit as Data, type: "image/jpeg", cache: "private, max-age=300"))
            }
            guard let url = CoverStore.shared.url(ytid: name), let data = RemoteControl.thumbnail(url) else { return respond(.notFound) }
            covers.setObject(data as NSData, forKey: name as NSString)
            respond(.data(data, type: "image/jpeg", cache: "private, max-age=300"))
        }
    }

    /// Portada reducida en JPEG: las originales pueden pesar varios MB o venir en formatos que el teléfono no abre.
    private static func thumbnail(_ url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 600]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    private static let manifest: [String: Any] = [
        "name": "Salsamanía", "short_name": "Salsamanía", "display": "standalone", "start_url": "./", "scope": "./",
        "background_color": "#0b0b0d", "theme_color": "#0b0b0d",
        "icons": [["src": "icon.png?v=3", "sizes": "180x180", "type": "image/png"]],
    ]

    /// Icono para la pantalla de inicio del teléfono: el de la app sobre fondo oscuro (iOS pinta de negro lo transparente).
    private static func makeIcon() -> Data? {
        let side = 180
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(srgbRed: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        // El icono de macOS trae un margen transparente de un 10 % por lado: se amplía para dejar un borde oscuro de un 5 %.
        let grown = CGFloat(side) * 1.125
        let offset = (CGFloat(side) - grown) / 2
        NSApp.applicationIconImage.draw(in: NSRect(x: offset, y: offset, width: grown, height: grown))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
