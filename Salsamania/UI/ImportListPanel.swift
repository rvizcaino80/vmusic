import SwiftUI
import UniformTypeIdentifiers

/// Importar una lista de canciones (JSON estándar): cruza con la biblioteca, busca las que faltan
/// en YouTube Music y deja revisar el resultado antes de descargar.
struct ImportListPanel: View {
    @Environment(AppModel.self) private var model
    @State private var filter = "all"
    @State private var tags: Set<Int64> = []
    @State private var makePlaylist = true
    @State private var playlistName = ""

    private typealias Row = ListImportSession.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let session = model.listImport {
                content(session)
            } else {
                PanelHeader(title: "Importar lista")
                Text("No hay ninguna lista abierta.").foregroundStyle(.secondary)
                Button("Importar lista") { model.openImportList() }
                Spacer()
            }
        }
        .padding(20)
        .onAppear {
            model.reloadPlaylists()
            model.listImport?.refreshOwned()
            if playlistName.isEmpty { playlistName = model.listImport?.list.name ?? "" }
        }
    }

    // MARK: - Clasificación de filas

    private func isOwned(_ row: Row) -> Bool { if case .owned = row.status { return true } else { return false } }
    private func candidate(_ row: Row) -> ImportCandidate? { if case .found(let c) = row.status { return c } else { return nil } }
    private func isDoubtful(_ row: Row) -> Bool { candidate(row).map { !$0.confident } ?? false }
    private func isMissing(_ row: Row) -> Bool {
        switch row.status {
        case .notFound, .failed: return true
        default: return false
        }
    }

    private func visible(_ rows: [Row]) -> [Row] {
        switch filter {
        case "found": return rows.filter { candidate($0)?.confident == true }
        case "doubtful": return rows.filter(isDoubtful)
        case "missing": return rows.filter(isMissing)
        case "owned": return rows.filter(isOwned)
        default: return rows
        }
    }

    // MARK: - Contenido

    @ViewBuilder private func content(_ session: ListImportSession) -> some View {
        let rows = session.rows
        let owned = rows.filter(isOwned).count
        let found = rows.filter { candidate($0)?.confident == true }.count
        let doubtful = rows.filter(isDoubtful).count
        let missing = rows.filter(isMissing).count
        let pending = session.pendingCount
        let chosen = rows.filter { $0.selected && candidate($0) != nil }

        PanelHeader(title: "Importar «\(session.list.name)»") {
            Button("Abrir otra lista") { model.openImportList() }
        }
        HStack(spacing: 10) {
            if !session.list.source.isEmpty { Text(session.list.source).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            if pending > 0 {
                if session.searching { ProgressView().controlSize(.small) }
                Text(session.searching ? "Buscando… faltan \(pending)" : "\(pending) sin buscar").foregroundStyle(.secondary).monospacedDigit()
                Button(session.searching ? "Pausar" : "Buscar las que faltan") {
                    session.searching ? session.stopSearch() : session.startSearch()
                }
                .helpTip("Busca cada canción en YouTube Music, de tres en tres. Tarda unos segundos por canción; puedes cerrar el panel y seguir usando la app. Lo ya buscado se recuerda.")
            }
        }
        HStack(spacing: 10) {
            ButtonGroup {
                Button { filter = "all" } label: { TabLabel("Todas \(rows.count)", selected: filter == "all") }
                GroupDivider()
                Button { filter = "owned" } label: { TabLabel("Ya las tienes \(owned)", selected: filter == "owned") }
                GroupDivider()
                Button { filter = "found" } label: { TabLabel("Encontradas \(found)", selected: filter == "found") }
                GroupDivider()
                Button { filter = "doubtful" } label: { TabLabel("Dudosas \(doubtful)", selected: filter == "doubtful") }
                GroupDivider()
                Button { filter = "missing" } label: { TabLabel("Sin resultado \(missing)", selected: filter == "missing") }
            }
            HelpIcon(text: "Encontradas: el título y el artista coinciden con la lista. Dudosas: se encontró algo, pero no coincide del todo; vienen desmarcadas para que las revises. Usa el botón de reproducir para escuchar lo encontrado sin salir de la app, «Ver» para abrirlo en YouTube Music y «Enlace» para pegar el vídeo correcto.")
            Spacer()
            ButtonGroup {
                Button { session.setAllSelected(true) { row in visible([row]).count == 1 && candidate(row) != nil } } label: { GroupLabel("Marcar") }
                GroupDivider()
                Button { session.setAllSelected(false) { row in visible([row]).count == 1 } } label: { GroupLabel("Desmarcar") }
            }
            if missing > 0 { Button("Reintentar fallidas") { session.retryFailed() } }
        }
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(visible(rows)) { row in
                    rowView(row, session: session)
                    Rectangle().fill(Ink.gray(0.93)).frame(height: 1)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.975)))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.gray(0.82), lineWidth: 1))

        Text("Etiquetas para las que se descarguen").font(.gl(.headline))
        TagPicker(selection: $tags, model: model)
        HStack(spacing: 12) {
            Toggle("Crear una playlist con la lista", isOn: $makePlaylist).toggleStyle(CheckToggleStyle())
            if makePlaylist {
                InputField(placeholder: "Nombre de la playlist", text: $playlistName).frame(width: FormField.width)
                Text(playlistExists ? "Ya existe: las canciones se agregan a ella." : "En el orden de la lista; incluye las que ya tienes.")
                    .foregroundStyle(playlistExists ? Ink.warning : .secondary)
            }
            Spacer()
        }
        .frame(minHeight: 34)
        HStack(spacing: 12) {
            Text("Los artistas que no existan se crean con el nombre de la lista.").foregroundStyle(.secondary)
            Spacer()
            Button("Cerrar") { model.panel = .download }
            Button(chosen.isEmpty && makePlaylist && owned > 0 ? "Crear playlist" : "Descargar \(chosen.count) canciones") { submit(session, chosen: chosen) }
                .buttonStyle(PanelButtonStyle(primary: true))
                .disabled(submitDisabled(chosen: chosen, owned: owned))
                .helpTip(submitTip(chosen: chosen, owned: owned))
        }
    }

    private func rowView(_ row: Row, session: ListImportSession) -> some View {
        let found = candidate(row)
        return HStack(spacing: 10) {
            Button { session.setSelected(!row.selected, for: row.id) } label: { CheckMark(isOn: row.selected && found != nil) }
                .buttonStyle(.plain).disabled(found == nil)
                .accessibilityLabel("Descargar \(row.item.title)")
            Text("\(row.id + 1)").foregroundStyle(Ink.gray(0.5)).monospacedDigit().frame(width: 36, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.item.title).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                Text(row.item.artists.joined(separator: ", ")).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            status(row).frame(maxWidth: .infinity, alignment: .leading)
            // Las acciones ocupan siempre el mismo ancho: así la columna de estado empieza en el mismo
            // punto en todas las filas, tengan botones o no.
            HStack(spacing: 8) {
                if let found {
                    listenButton(found)
                    Button("Ver") {
                        if let url = URL(string: "https://music.youtube.com/watch?v=\(found.id)") { NSWorkspace.shared.open(url) }
                    }
                    .tip("Abre en el navegador lo que se encontró, para escucharlo")
                }
                if !isOwned(row), row.status != .searching {
                    Button("Enlace") { askLink(row, session: session) }
                        .tip("Pegar el enlace del vídeo correcto de YouTube Music o YouTube")
                    Button { session.retry(row.id) } label: { Image(systemName: "arrow.clockwise") }
                        .tip("Volver a buscar").accessibilityLabel("Volver a buscar \(row.item.title)")
                }
            }
            .frame(width: 230, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .opacity(isOwned(row) ? 0.55 : 1)
    }

    /// Escuchar lo encontrado sin descargarlo ni salir de la app. Otro clic lo detiene.
    private func listenButton(_ found: ImportCandidate) -> some View {
        let preview = model.streamPreview
        let playing = preview.playingID == found.id
        let loading = preview.loadingID == found.id
        return Button { preview.toggle(found.id) } label: {
            Group {
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: playing ? "stop.fill" : "play.fill")
                }
            }
            .frame(width: 16, height: 16)
        }
        .tip(loading ? "Preparando el audio… (clic para cancelar)" : playing ? "Detener" : "Escuchar lo encontrado, sin descargarlo. Tarda unos segundos en empezar y suena por la salida secundaria.")
        .accessibilityLabel(playing || loading ? "Detener la escucha" : "Escuchar \(found.title)")
    }

    @ViewBuilder private func status(_ row: Row) -> some View {
        switch row.status {
        case .owned:
            Label("Ya la tienes", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.success)
        case .pending:
            Text("Sin buscar").foregroundStyle(Ink.gray(0.5))
        case .searching:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Buscando…").foregroundStyle(Ink.gray(0.5))
            }
        case .found(let found):
            VStack(alignment: .leading, spacing: 1) {
                Text(found.confident ? "Encontrada" : "Dudosa: revisa").font(.gl(.callout).weight(.medium))
                    .foregroundStyle(found.confident ? Ink.success : Ink.warning)
                Text(found.author.isEmpty ? found.title : "\(found.title) · \(found.author)").font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
            }
            .lineLimit(1)
        case .notFound:
            Text("Sin resultado").foregroundStyle(Ink.warning)
        case .failed(let message):
            Text("Falló: \(message)").foregroundStyle(.red).lineLimit(1)
        }
    }

    // MARK: - Acciones

    private var playlistExists: Bool {
        let name = playlistName.trimmed.lowercased()
        return !name.isEmpty && model.playlists.contains { $0.name.lowercased() == name }
    }

    private func submitDisabled(chosen: [Row], owned: Int) -> Bool {
        if makePlaylist && playlistName.trimmed.isEmpty { return true }
        if chosen.isEmpty { return !(makePlaylist && owned > 0) }
        return tags.isEmpty
    }

    private func submitTip(chosen: [Row], owned: Int) -> String {
        if makePlaylist && playlistName.trimmed.isEmpty { return "Escribe el nombre de la playlist" }
        if chosen.isEmpty { return makePlaylist && owned > 0 ? "Crea la playlist con las canciones que ya tienes" : "Marca al menos una canción encontrada" }
        if tags.isEmpty { return "Elige al menos una etiqueta" }
        return "Se descargan de dos en dos y puedes seguir usando la app. Con muchas canciones tarda: cuenta medio minuto por canción."
    }

    private func askLink(_ row: Row, session: ListImportSession) {
        model.prompt(title: "Enlace de «\(row.item.title)»", message: "Pega el enlace del vídeo correcto de YouTube Music o YouTube.",
                     placeholder: "https://music.youtube.com/watch?v=…", initial: "", confirm: "Usar este") { text in
            guard let id = Metadata.videoID(from: text) else {
                model.showToast("Ese enlace no es de un vídeo de YouTube", error: true)
                return
            }
            session.setVideo(id, for: row.id)
        }
    }

    /// Vídeo de cada fila que cuenta para el orden de la playlist: el de la canción que ya tienes o el encontrado y marcado.
    private func videoID(_ row: Row) -> String? {
        if case .owned(let id) = row.status { return model.library.song(id)?.ytid }
        if row.selected, let found = candidate(row) { return found.id }
        return nil
    }

    /// Crea la playlist (o usa la que ya existe con ese nombre) y mete ya las canciones que están en la biblioteca.
    private func preparePlaylist(_ session: ListImportSession) -> PlaylistTarget? {
        guard makePlaylist else { return nil }
        do {
            guard let id = try model.db.playlistID(named: playlistName, createIfMissing: true) else { return nil }
            var songs = try model.db.playlistSongIDs(id: id)
            for row in session.rows {
                if case .owned(let songID) = row.status, !songs.contains(songID) { songs.append(songID) }
            }
            try model.db.setPlaylistSongs(id: id, songIDs: songs)
            model.reloadPlaylists()
            return PlaylistTarget(id: id, order: session.rows.compactMap(videoID))
        } catch {
            model.report(error)
            return nil
        }
    }

    private func submit(_ session: ListImportSession, chosen: [Row]) {
        let target = preparePlaylist(session)
        if makePlaylist && target == nil { return }
        if chosen.isEmpty {
            model.showToast("Playlist «\(playlistName.trimmed)» creada")
            model.panel = .playlists
            return
        }
        var started = 0
        for row in chosen {
            guard let found = candidate(row) else { continue }
            var artistIDs: [Int64] = []
            for name in row.item.artists {
                if let match = ArtistMatcher.match(name, in: model.library.artists) {
                    artistIDs.append(match.artist.id)
                } else if let created = try? model.db.createArtist(name: name) {
                    artistIDs.append(created.id)
                    model.library.reload()
                }
            }
            guard !artistIDs.isEmpty else { continue }
            model.downloads.start(DownloadRequest(videoID: found.id, title: model.titleStyle.format(row.item.title), cantante: nil, compositor: nil,
                                                  note: nil, artistIDs: artistIDs, tagIDs: Array(tags), coverURL: nil, playlist: target))
            started += 1
        }
        model.showToast(target == nil ? "\(started) descargas en cola" : "\(started) descargas en cola; se van agregando a «\(playlistName.trimmed)»")
        model.downloads.revealList = true
        model.panel = .download
    }
}

extension AppModel {
    /// Pregunta de dónde sale la lista: un enlace de Spotify o un archivo JSON.
    func openImportList() {
        choose(title: "Importar lista", message: "La app marca las canciones que ya tienes, busca las demás en YouTube Music y te deja revisarlas antes de descargar.",
               options: [
                ("Enlace de Spotify", { [weak self] in
                    // El diálogo de opciones se cierra al elegir; el del enlace se abre justo después.
                    DispatchQueue.main.async {
                        self?.prompt(title: "Enlace de Spotify", message: "Pega el enlace de una playlist o un álbum públicos. Se leen hasta las primeras 100 canciones.",
                                     placeholder: "https://open.spotify.com/playlist/…", initial: "", confirm: "Leer la lista") { text in
                            self?.importSpotifyList(text)
                        }
                    }
                }),
                ("Enlace de YouTube Music", { [weak self] in
                    DispatchQueue.main.async {
                        self?.prompt(title: "Enlace de YouTube Music", message: "Pega el enlace de una playlist o un álbum de YouTube Music o YouTube.",
                                     placeholder: "https://music.youtube.com/playlist?list=…", initial: "", confirm: "Leer la lista") { text in
                            self?.importYouTubeList(text)
                        }
                    }
                }),
                ("Archivo JSON", { [weak self] in DispatchQueue.main.async { self?.openImportFile() } }),
               ])
    }

    /// Lee una playlist o un álbum de YouTube Music y abre el panel de importación con sus canciones.
    /// Cada canción ya trae su vídeo, así que no hace falta buscarla: solo se cruza con la biblioteca.
    func importYouTubeList(_ link: String) {
        guard let listID = DownloadManager.playlistID(from: link) else {
            showToast("Ese enlace no es de una playlist ni de un álbum de YouTube Music", error: true)
            return
        }
        showToast("Leyendo la lista de YouTube Music…")
        Task { @MainActor in
            do {
                let result = try await downloads.fetchPlaylist(listID: listID)
                let songs = result.entries.map { entry -> ImportList.Item in
                    let artists = Metadata.splitArtists(entry.uploader)
                    return ImportList.Item(artists: artists.isEmpty ? ["Sin artista"] : artists, title: entry.title,
                                           link: "https://www.youtube.com/watch?v=\(entry.id)")
                }
                listImport?.stopSearch()
                listImport = ListImportSession(list: ImportList(name: result.title, source: "Lista de YouTube Music", songs: songs), model: self)
                panel = .importList
                showToast("\(songs.count) canciones leídas de YouTube Music")
            } catch {
                report(error)
            }
        }
    }

    /// Lee una playlist o álbum de Spotify y abre el panel de importación con sus canciones.
    func importSpotifyList(_ link: String) {
        guard let reference = SpotifyList.reference(from: link) else {
            showToast("Ese enlace no es de una playlist ni de un álbum de Spotify", error: true)
            return
        }
        showToast("Leyendo la lista de Spotify…")
        Task { @MainActor in
            do {
                let list = try await SpotifyList.fetch(kind: reference.kind, id: reference.id)
                listImport?.stopSearch()
                listImport = ListImportSession(list: list, model: self)
                panel = .importList
                showToast("\(list.songs.count) canciones leídas de Spotify")
            } catch {
                report(error)
            }
        }
    }

    /// Pide un archivo JSON con una lista de canciones y abre el panel de importación.
    func openImportFile() {
        let panel = NSOpenPanel()
        panel.title = "Lista de canciones"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let list = try ListImport.parse(Data(contentsOf: url))
            listImport?.stopSearch()
            listImport = ListImportSession(list: list, model: self)
            self.panel = .importList
        } catch {
            report(error)
        }
    }
}
