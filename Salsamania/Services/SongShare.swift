import AppKit
import Foundation

/// Ficha de una canción para compartirla con otra persona que use la app.
///
/// No lleva el audio: lleva el vídeo de YouTube Music del que salió y el trabajo hecho sobre la canción
/// (título, artistas, etiquetas, marcas, velocidad). Quien la recibe descarga el audio por su cuenta.
struct SharedSong: Equatable {
    static let fileExtension = "salsamania"
    static let formatVersion = 1

    var videoID: String
    var title: String
    var artists: [String]
    var cantante: String?
    var compositor: String?
    var tags: [String]
    var start: Double?
    var end: Double?
    var speed: Int
    var noCrossfade: Bool
    var noCrossfadeIn: Bool
    var note: String?

    init(videoID: String, title: String, artists: [String], cantante: String? = nil, compositor: String? = nil, tags: [String] = [],
         start: Double? = nil, end: Double? = nil, speed: Int = 0, noCrossfade: Bool = false, noCrossfadeIn: Bool = false,
         note: String? = nil) {
        self.videoID = videoID
        self.title = title
        self.artists = artists
        self.cantante = cantante
        self.compositor = compositor
        self.tags = tags
        self.start = start
        self.end = end
        self.speed = speed
        self.noCrossfade = noCrossfade
        self.noCrossfadeIn = noCrossfadeIn
        self.note = note
    }

    /// Ficha de una canción de la biblioteca, o nil si no vino de YouTube (no hay de dónde descargarla).
    init?(song: Song) {
        guard song.ytid.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        self.init(videoID: song.ytid, title: song.name, artists: song.artists.map(\.name), cantante: song.cantante, compositor: song.compositor,
                  // La etiqueta automática de «agregado reciente» es de cada biblioteca: no se comparte.
                  tags: song.tags.filter { $0.id != Tag.recentID }.map(\.name),
                  start: song.start, end: song.end, speed: song.speed, noCrossfade: song.noCrossfade, noCrossfadeIn: song.noCrossfadeIn,
                  note: song.note?.nilIfEmpty)
    }

    func encoded() -> Data {
        var object: [String: Any] = [
            "salsamania": Self.formatVersion, "tipo": "cancion", "video": videoID, "titulo": title, "artistas": artists, "etiquetas": tags,
            "velocidad": speed, "sinCrossfade": noCrossfade, "arrancaSinCrossfade": noCrossfadeIn,
        ]
        if let cantante { object["cantante"] = cantante }
        if let compositor { object["compositor"] = compositor }
        if let start { object["inicio"] = start }
        if let end { object["fin"] = end }
        if let note { object["nota"] = note }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    static func decode(_ data: Data) throws -> SharedSong {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["salsamania"] != nil else {
            throw ToolError(message: "Ese archivo no es una canción compartida de Salsamanía")
        }
        if let version = object["salsamania"] as? Int, version > formatVersion {
            throw ToolError(message: "Esta canción se compartió desde una versión más nueva de Salsamanía. Actualiza la app para abrirla.")
        }
        guard let video = object["video"] as? String, video.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil,
              let title = (object["titulo"] as? String)?.trimmed, !title.isEmpty else {
            throw ToolError(message: "El archivo está incompleto: le falta el vídeo o el título")
        }
        func text(_ key: String) -> String? { (object[key] as? String)?.nilIfEmpty }
        func list(_ key: String) -> [String] { (object[key] as? [String] ?? []).map(\.trimmed).filter { !$0.isEmpty } }
        func seconds(_ key: String) -> Double? { (object[key] as? Double).flatMap { $0 > 0 ? $0 : nil } }
        return SharedSong(videoID: video, title: title, artists: list("artistas"), cantante: text("cantante"), compositor: text("compositor"),
                          tags: list("etiquetas"), start: seconds("inicio"), end: seconds("fin"),
                          speed: min(50, max(-50, object["velocidad"] as? Int ?? 0)), noCrossfade: object["sinCrossfade"] as? Bool ?? false,
                          noCrossfadeIn: object["arrancaSinCrossfade"] as? Bool ?? false,
                          note: text("nota"))
    }

    /// Nombre de archivo legible: «Título - Artista.salsamania».
    var fileName: String {
        let base = artists.isEmpty ? title : "\(title) - \(artists.joined(separator: ", "))"
        let safe = base.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: " ").trimmed
        return String(safe.prefix(120)) + "." + Self.fileExtension
    }

    /// Lo que trae la ficha además del título y los artistas, en una línea por dato.
    var summaryLines: [String] {
        var lines: [String] = []
        if !artists.isEmpty { lines.append("Artista: " + artists.joined(separator: ", ")) }
        if let cantante { lines.append("Cantante: \(cantante)") }
        if !tags.isEmpty { lines.append("Etiquetas: " + tags.joined(separator: ", ")) }
        if start != nil || end != nil {
            lines.append("Marcas: " + [start.map { "inicio \(Song.format(seconds: $0))" }, end.map { "fin \(Song.format(seconds: $0))" }].compactMap { $0 }.joined(separator: ", "))
        }
        if speed != 0 { lines.append("Velocidad: \(speed > 0 ? "+" : "")\(speed)") }
        if noCrossfadeIn { lines.append("Arranca sin crossfade") }
        if noCrossfade { lines.append("Termina sin crossfade") }
        return lines
    }
}

extension AppModel {
    /// Abre el archivo de una canción compartida.
    func openSharedSong(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            // El mismo tipo de archivo lleva canciones y efectos de sonido.
            if let effect = try SharedEffect.decodeFile(data) {
                openShared(effect)
            } else {
                openShared(try SharedSong.decode(data))
            }
        } catch {
            report(error)
        }
    }

    /// Recibe una canción compartida (de un archivo o de una tarjeta): comprueba si ya está y, si no,
    /// la lleva al formulario de descarga para revisarla.
    func openShared(_ shared: SharedSong) {
        // Ya está en la biblioteca: por el mismo vídeo, o por título y artista.
        let item = ImportList.Item(artists: shared.artists, title: shared.title, link: nil)
        if (try? db.songExists(ytid: shared.videoID)) == true || ListImport.findInLibrary(item, songs: library.songs) != nil {
            showToast("Ya tienes «\(shared.title)» en la biblioteca")
            return
        }
        if downloads.tasks.contains(where: { $0.videoID == shared.videoID && $0.isActive }) {
            showToast("«\(shared.title)» ya se está descargando")
            return
        }
        // Se abre el formulario de descarga ya rellenado, igual que al pegar un enlace: ahí se puede
        // cambiar cualquier dato antes de pulsar «Descargar».
        shareCard = nil
        pendingShared = shared
        panel = .download
    }
}
