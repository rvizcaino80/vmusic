import Foundation

/// Lee las canciones de una playlist o un álbum de Spotify a partir de su enlace, sin cuenta ni claves.
///
/// Usa la página pública que Spotify ofrece para incrustar listas en otras webs, que trae el título y
/// los artistas de cada canción. Solo se leen esos textos; el audio se busca después en YouTube Music.
/// Límite conocido: esa página muestra como mucho las primeras 100 canciones.
enum SpotifyList {
    /// Tipo e identificador de un enlace de Spotify ("playlist" o "album"), o nil si no lo es.
    static func reference(from text: String) -> (kind: String, id: String)? {
        let trimmed = text.trimmed
        // Forma corta que copia la app de Spotify: spotify:playlist:ID
        let parts = trimmed.split(separator: ":").map(String.init)
        if parts.count == 3, parts[0] == "spotify", ["playlist", "album"].contains(parts[1]), isID(parts[2]) { return (parts[1], parts[2]) }
        guard let components = URLComponents(string: trimmed), components.host?.lowercased() == "open.spotify.com" else { return nil }
        // El enlace puede traer un prefijo de idioma o "embed" delante: /intl-es/playlist/ID
        let path = components.path.split(separator: "/").map(String.init)
        guard let index = path.firstIndex(where: { ["playlist", "album"].contains($0) }), index + 1 < path.count, isID(path[index + 1]) else { return nil }
        return (path[index], path[index + 1])
    }

    private static func isID(_ text: String) -> Bool {
        text.range(of: "^[A-Za-z0-9]{16,32}$", options: .regularExpression) != nil
    }

    /// Interpreta la página de incrustación: nombre de la lista y, de cada canción, título y artistas.
    static func parseEmbed(html: String) -> ImportList? {
        guard let start = html.range(of: "<script id=\"__NEXT_DATA__\" type=\"application/json\">"),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let props = root["props"] as? [String: Any], let page = props["pageProps"] as? [String: Any],
              let state = page["state"] as? [String: Any], let data = state["data"] as? [String: Any],
              let entity = data["entity"] as? [String: Any], let tracks = entity["trackList"] as? [[String: Any]] else { return nil }
        func clean(_ value: Any?) -> String {
            ((value as? String) ?? "").replacingOccurrences(of: "\u{00A0}", with: " ")
                .components(separatedBy: .newlines).joined(separator: " ")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmed
        }
        let songs: [ImportList.Item] = tracks.compactMap { track in
            let title = clean(track["title"])
            // Los artistas vienen en un solo texto, separados por comas.
            let artists = clean(track["subtitle"]).split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
            guard !title.isEmpty, !artists.isEmpty else { return nil }
            return ImportList.Item(artists: artists, title: title, link: nil)
        }
        guard !songs.isEmpty else { return nil }
        // Nombre sin emojis ni signos sueltos al final, que no sirven para nombrar una playlist.
        var name = clean(entity["name"] ?? entity["title"])
        name = String(name.unicodeScalars.filter { !$0.properties.isEmojiPresentation }).trimmingCharacters(in: CharacterSet(charactersIn: " ,;-·"))
        let kind = (entity["type"] as? String) == "album" ? "Álbum de Spotify" : "Playlist de Spotify"
        return ImportList(name: name.isEmpty ? "Lista de Spotify" : name, source: kind, songs: songs)
    }

    static func fetch(kind: String, id: String) async throws -> ImportList {
        guard let url = URL(string: "https://open.spotify.com/embed/\(kind)/\(id)") else { throw ToolError(message: "Enlace de Spotify no válido") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        // Sin un navegador reconocible, Spotify devuelve una página sin los datos.
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { throw ToolError(message: "Spotify no encuentra esa lista. Comprueba que sea pública.") }
        guard let list = parseEmbed(html: String(decoding: data, as: UTF8.self)) else {
            throw ToolError(message: "No se pudieron leer las canciones de Spotify. Puede que la lista sea privada o que Spotify haya cambiado su página.")
        }
        return list
    }
}
