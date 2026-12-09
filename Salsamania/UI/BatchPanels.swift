import SwiftUI

// MARK: - Edición en lote

/// Cambia etiquetas y artistas de varias canciones a la vez. Lo que no se toca queda como estaba.
struct BatchEditPanel: View {
    let songIDs: [Int64]
    @Environment(AppModel.self) private var model
    @State private var addTags: Set<Int64> = []
    @State private var removeTags: Set<Int64> = []
    @State private var artists: [Int64?] = [nil]
    @State private var replaceArtists = false

    private var songs: [Song] { songIDs.compactMap { model.library.song($0) } }
    private var chosenArtists: [Int64] { artists.compactMap { $0 } }
    private var hasChanges: Bool { !addTags.isEmpty || !removeTags.isEmpty || !chosenArtists.isEmpty }

    var body: some View {
        let songs = songs
        let allTags = model.library.assignableTags
        // Agregar: las que no tienen todas las canciones. Quitar: las que tiene al menos una.
        let toAdd = allTags.filter { tag in !songs.allSatisfy { $0.tags.contains { $0.id == tag.id } } }
        let toRemove = allTags.filter { tag in songs.contains { $0.tags.contains { $0.id == tag.id } } }
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Editar \(songs.count) canciones")
            Text(songs.prefix(4).map(\.name).joined(separator: ", ") + (songs.count > 4 ? " y \(songs.count - 4) más" : ""))
                .foregroundStyle(.secondary).lineLimit(2)
            Form {
                Section("Agregar etiquetas") {
                    if toAdd.isEmpty {
                        Text("Todas las canciones tienen ya todas las etiquetas.").foregroundStyle(.secondary)
                    } else {
                        TagPicker(selection: $addTags, model: model, tags: toAdd)
                    }
                }
                Section("Quitar etiquetas") {
                    if toRemove.isEmpty {
                        Text("Ninguna canción tiene etiquetas.").foregroundStyle(.secondary)
                    } else {
                        TagPicker(selection: $removeTags, model: model, tags: toRemove, removing: true)
                    }
                }
                Section("Artistas") {
                    ArtistsEditor(artists: $artists, model: model)
                    Toggle("Reemplazar los artistas actuales (si no, se agregan)", isOn: $replaceArtists)
                        .toggleStyle(CheckToggleStyle())
                        .disabled(chosenArtists.isEmpty)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, -20)
            if !addTags.isDisjoint(with: removeTags) {
                Text("Hay etiquetas marcadas a la vez para agregar y para quitar.").foregroundStyle(Ink.warning)
            }
            HStack {
                Spacer()
                Button("Cancelar") { model.closeDetail() }
                Button("Aplicar a \(songs.count) canciones", action: apply)
                    .buttonStyle(PanelButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasChanges || !addTags.isDisjoint(with: removeTags) || songs.isEmpty)
            }
        }
        .padding(20)
        .unsavedChanges(hasChanges, "Los cambios elegidos no se han aplicado a las canciones.")
    }

    private func apply() {
        let ids = songs.map(\.id)
        do {
            if !addTags.isEmpty || !removeTags.isEmpty {
                try model.db.batchUpdateTags(songIDs: ids, add: Array(addTags), remove: Array(removeTags))
            }
            if !chosenArtists.isEmpty {
                try model.db.batchSetArtists(songIDs: ids, artistIDs: chosenArtists, replace: replaceArtists)
            }
            model.library.reload()
            for id in ids { if let song = model.library.song(id) { model.mixer.songUpdated(song) } }
            model.showToast("\(ids.count) canciones actualizadas")
            model.closeDetail()
        } catch {
            model.report(error)
        }
    }
}

// MARK: - Descarga de una playlist

/// Revisión de las canciones de una playlist de YouTube antes de descargarlas.
struct PlaylistDownloadPanel: View {
    let listID: String
    @Environment(AppModel.self) private var model

    private struct Row: Identifiable, Equatable {
        let id: String
        var selected: Bool
        var title: String
        var artistText: String
        var seconds: Int
        var exists: Bool
    }

    @State private var rows: [Row] = []
    /// La lista tal como llegó, para saber si se ha revisado algo.
    @State private var loadedRows: [Row] = []
    @State private var title = ""
    @State private var loading = true
    @State private var failure: String?
    @State private var tags: Set<Int64> = []
    @State private var createArtists = true
    @State private var makePlaylist = false
    @State private var playlistName = ""

    private var existing: [Row] { rows.filter(\.exists) }
    private var playlistExists: Bool {
        let name = playlistName.trimmed.lowercased()
        return !name.isEmpty && model.playlists.contains { $0.name.lowercased() == name }
    }
    /// Con todo ya descargado solo queda crear la playlist.
    private var onlyPlaylist: Bool { chosen.isEmpty && makePlaylist && !existing.isEmpty }
    private var submitDisabled: Bool {
        if makePlaylist && playlistName.trimmed.isEmpty { return true }
        if onlyPlaylist { return false }
        return chosen.isEmpty || tags.isEmpty || !canSubmit
    }
    private var submitTip: String {
        if makePlaylist && playlistName.trimmed.isEmpty { return "Escribe el nombre de la playlist" }
        if onlyPlaylist { return "Todas las canciones ya están en la biblioteca" }
        return tags.isEmpty ? "Elige al menos una etiqueta" : "Se descargan de dos en dos; puedes seguir usando la app"
    }

    private var chosen: [Row] { rows.filter { $0.selected && !$0.exists } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: title.isEmpty ? "Descargar playlist" : "Descargar «\(title)»")
            if loading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Leyendo las canciones de la playlist…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                VStack(spacing: 10) {
                    Text("No se pudo leer la playlist").font(.gl(.title3).weight(.semibold))
                    Text(failure).foregroundStyle(.secondary).textSelection(.enabled).multilineTextAlignment(.center)
                    Button("Reintentar", action: load)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .padding(20)
        .onAppear(perform: load)
        .unsavedChanges(rows != loadedRows || !tags.isEmpty, "Lo que has revisado de la playlist se pierde y no se descarga nada.")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ButtonGroup {
                    Button { setAll(true) } label: { GroupLabel("Todas") }
                    GroupDivider()
                    Button { setAll(false) } label: { GroupLabel("Ninguna") }
                }
                Text("\(chosen.count) de \(rows.count) para descargar").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Text("Revisa el título y el artista de cada una antes de descargar.").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach($rows) { $row in
                        HStack(spacing: 10) {
                            Button { row.selected.toggle() } label: { CheckMark(isOn: row.selected && !row.exists) }
                                .buttonStyle(.plain).disabled(row.exists)
                                .accessibilityLabel("Descargar \(row.title)")
                            ListenButton(videoID: row.id, title: row.title, model: model)
                            InputField(placeholder: "Título", text: $row.title)
                            InputField(placeholder: "Artista (varios, separados por coma)", text: $row.artistText).frame(width: 300)
                            Group {
                                if row.exists {
                                    Text("Ya está").foregroundStyle(Ink.success)
                                } else {
                                    Text(artistStatus(row.artistText)).foregroundStyle(artistIsKnown(row.artistText) ? Ink.gray(0.45) : Ink.warning)
                                }
                            }
                            .frame(width: 110, alignment: .leading)
                            Text(Song.format(seconds: Double(row.seconds))).foregroundStyle(Ink.gray(0.5)).monospacedDigit().frame(width: 50, alignment: .trailing)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .opacity(row.exists ? 0.55 : 1)
                        Rectangle().fill(Ink.gray(0.93)).frame(height: 1)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.975)))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.gray(0.82), lineWidth: 1))

            Text("Etiquetas para todas").font(.gl(.headline))
            TagPicker(selection: $tags, model: model)
            HStack(spacing: 12) {
                Toggle("Crear una playlist en Salsamanía", isOn: $makePlaylist).toggleStyle(CheckToggleStyle())
                if makePlaylist {
                    InputField(placeholder: "Nombre de la playlist", text: $playlistName).frame(width: FormField.width)
                    Text(playlistExists ? "Ya existe: las canciones se agregan a ella." : "En el orden original; incluye las que ya tienes.")
                        .foregroundStyle(playlistExists ? Ink.warning : .secondary)
                }
                Spacer()
            }
            .frame(minHeight: 34)
            HStack(spacing: 12) {
                Toggle("Crear los artistas que no existan", isOn: $createArtists).toggleStyle(CheckToggleStyle())
                Spacer()
                Button("Cancelar") { model.panel = .download }
                Button(onlyPlaylist ? "Crear playlist" : "Descargar \(chosen.count) canciones", action: submit)
                    .buttonStyle(PanelButtonStyle(primary: true))
                    .disabled(submitDisabled)
                    .helpTip(submitTip)
            }
        }
    }

    // MARK: Artistas

    private func names(_ text: String) -> [String] { Metadata.splitArtists(text) }

    private func artistIsKnown(_ text: String) -> Bool {
        let list = names(text)
        return !list.isEmpty && list.allSatisfy { ArtistMatcher.match($0, in: model.library.artists) != nil }
    }

    private func artistStatus(_ text: String) -> String {
        if names(text).isEmpty { return "Sin artista" }
        return artistIsKnown(text) ? "Artista existente" : "Artista nuevo"
    }

    /// Sin crear artistas, todas las elegidas deben tener artistas que ya existan.
    private var canSubmit: Bool {
        chosen.allSatisfy { !names($0.artistText).isEmpty && !$0.title.trimmed.isEmpty && (createArtists || artistIsKnown($0.artistText)) }
    }

    // MARK: Acciones

    private func setAll(_ value: Bool) {
        for index in rows.indices where !rows[index].exists { rows[index].selected = value }
    }

    private func load() {
        loading = true
        failure = nil
        Task { @MainActor in
            do {
                let result = try await model.downloads.fetchPlaylist(listID: listID)
                title = result.title
                if playlistName.isEmpty { playlistName = result.title }
                model.reloadPlaylists()
                rows = result.entries.map { entry in
                    let exists = (try? model.db.songExists(ytid: entry.id)) == true
                    let artist = Metadata.splitArtists(entry.uploader).joined(separator: ", ")
                    return Row(id: entry.id, selected: !exists, title: model.titleStyle.format(entry.title), artistText: artist, seconds: entry.seconds, exists: exists)
                }
                loadedRows = rows
            } catch {
                failure = error.localizedDescription
            }
            loading = false
        }
    }

    /// Crea la playlist (o usa la que ya existe con ese nombre) con las canciones que ya están en la biblioteca.
    private func preparePlaylist() -> PlaylistTarget? {
        guard makePlaylist else { return nil }
        do {
            guard let id = try model.db.playlistID(named: playlistName, createIfMissing: true) else { return nil }
            let order = rows.filter { $0.exists || $0.selected }.map(\.id)
            var songs = try model.db.playlistSongIDs(id: id)
            for row in existing {
                if let songID = try model.db.songID(ytid: row.id), !songs.contains(songID) { songs.append(songID) }
            }
            try model.db.setPlaylistSongs(id: id, songIDs: songs)
            model.reloadPlaylists()
            return PlaylistTarget(id: id, order: order)
        } catch {
            model.report(error)
            return nil
        }
    }

    private func submit() {
        let target = preparePlaylist()
        if makePlaylist && target == nil { return }
        if chosen.isEmpty {
            model.showToast("Playlist «\(playlistName.trimmed)» creada")
            model.panel = .playlists
            return
        }
        var started = 0
        for row in chosen {
            var artistIDs: [Int64] = []
            for name in names(row.artistText) {
                if let match = ArtistMatcher.match(name, in: model.library.artists) {
                    artistIDs.append(match.artist.id)
                } else if createArtists, let created = try? model.db.createArtist(name: name) {
                    artistIDs.append(created.id)
                    model.library.reload()
                }
            }
            guard !artistIDs.isEmpty else { continue }
            model.downloads.start(DownloadRequest(videoID: row.id, title: model.titleStyle.format(row.title), cantante: nil, compositor: nil,
                                                  note: nil, artistIDs: artistIDs, tagIDs: Array(tags), coverURL: nil, playlist: target))
            started += 1
        }
        model.showToast(target == nil ? "\(started) descargas en cola" : "\(started) descargas en cola; se van agregando a «\(playlistName.trimmed)»")
        model.downloads.revealList = true
        model.panel = .download
    }
}
