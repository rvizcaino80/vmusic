import SwiftUI

/// Playlists guardadas. El armado de secuencias está en el panel Automatizaciones.
struct PlaylistsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Playlists")
            SavedPlaylistsView(model: model)
        }
        .padding(20)
    }
}

// MARK: - Guardadas

private struct SavedPlaylistsView: View {
    let model: AppModel
    @State private var contents: [Int64: [Song]] = [:]
    @State private var editing: Int64?
    @State private var hovered: Int64?

    var body: some View {
        Group {
            if let id = editing, let playlist = model.playlists.first(where: { $0.id == id }) {
                PlaylistEditor(model: model, playlist: playlist, close: { editing = nil })
            } else {
                overview
            }
        }
        .onAppear(perform: reload)
        .onChange(of: model.playlists) { _, _ in loadContents() }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button("Nueva playlist") { create() }
                    .helpTip("Crea una playlist vacía y abre su editor")
                Button("Guardar la cola actual") { saveQueue() }
                    .disabled(model.mixer.queue.isEmpty)
                    .helpTip("Crea una playlist con las canciones que hay ahora en la cola")
                Spacer()
                Text(model.playlists.count == 1 ? "1 playlist" : "\(model.playlists.count) playlists").foregroundStyle(.secondary)
            }
            if model.playlists.isEmpty {
                VStack(spacing: 8) {
                    Image("IconPlaylist").resizable().scaledToFit().frame(width: 40, height: 40).foregroundStyle(Ink.gray(0.75))
                    Text("Todavía no hay playlists").font(.gl(.title3).weight(.semibold))
                    Text("Crea una nueva, guarda la cola actual o arma una secuencia por bloques en Automatizaciones.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(model.playlists) { playlist in card(playlist) }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
    }

    private func reload() {
        model.reloadPlaylists()
        loadContents()
    }

    private func loadContents() {
        var result: [Int64: [Song]] = [:]
        for playlist in model.playlists {
            let ids = (try? model.db.playlistSongIDs(id: playlist.id)) ?? []
            result[playlist.id] = ids.compactMap { model.library.song($0) }
        }
        contents = result
    }

    private func card(_ playlist: Playlist) -> some View {
        let songs = contents[playlist.id] ?? []
        let seconds = songs.reduce(0.0) { $0 + SetBuilder.playSeconds($1) }
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).font(.gl(.body).weight(.semibold)).foregroundStyle(Ink.gray(0.1)).lineLimit(1)
                Text("\(songs.count == 1 ? "1 canción" : "\(songs.count) canciones") · \(SetBuilder.describe(seconds: seconds))")
                    .foregroundStyle(Ink.gray(0.45)).monospacedDigit()
            }
            Spacer(minLength: 8)
            if hovered == playlist.id {
                Button("Eliminar", role: .destructive) { delete(playlist) }
            }
            Button("Editar") { editing = playlist.id }
                .tip("Agregar, quitar y reordenar canciones")
            Button("Cargar") { PlaylistActions.load(playlist, model: model) }
                .buttonStyle(PanelButtonStyle(primary: true))
                .disabled(songs.isEmpty)
        }
        .padding(.horizontal, 12)
        .frame(height: 56)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { editing = playlist.id }
        .onHover { hovered = $0 ? playlist.id : (hovered == playlist.id ? nil : hovered) }
    }

    private func create() {
        model.prompt(title: "Nueva playlist", placeholder: "Nombre", initial: "", confirm: "Crear") { name in
            do {
                if try model.db.playlistID(named: name, createIfMissing: false) != nil {
                    model.showToast("Ya existe una playlist con ese nombre", error: true)
                    return
                }
                let id = try model.db.playlistID(named: name, createIfMissing: true)
                model.reloadPlaylists()
                editing = id
            } catch {
                model.report(error)
            }
        }
    }

    private func saveQueue() {
        model.prompt(title: "Guardar playlist", message: "Si ya existe una playlist con ese nombre, se reemplaza su contenido.",
                     placeholder: "Nombre", initial: AppModel.defaultPlaylistName(), confirm: "Guardar") { name in
            _ = model.savePlaylist(name: name, songIDs: model.mixer.queue.map(\.song.id), message: "Playlist guardada")
        }
    }

    private func delete(_ playlist: Playlist) {
        PlaylistActions.delete(playlist, model: model) {}
    }
}

/// Acciones comunes a la lista de playlists y a su editor.
private enum PlaylistActions {
    static func load(_ playlist: Playlist, model: AppModel) {
        let queued = model.mixer.queue.count
        let loaded = model.audio.decks.filter { $0.song != nil }.count
        var options: [(String, () -> Void)] = [
            ("Reproducir ahora", { model.playPlaylistNow(playlist) }),
            ("Agregar al final de la cola", { model.loadPlaylist(playlist, replace: false) }),
        ]
        // Sin nada en la cola, reemplazar y agregar son lo mismo.
        if queued > 0 { options.append(("Reemplazar la cola", { model.loadPlaylist(playlist, replace: true) })) }
        var state: [String] = []
        if loaded > 0 { state.append(loaded == 1 ? "hay 1 canción en los decks" : "hay \(loaded) canciones en los decks") }
        if queued > 0 { state.append(queued == 1 ? "1 en la cola" : "\(queued) en la cola") }
        let now = "«Reproducir ahora» corta lo que suena, vacía los decks y la cola, y empieza por la primera canción."
        model.choose(title: "Cargar «\(playlist.name)»",
                     message: state.isEmpty ? now : "Ahora \(state.joined(separator: " y ")). \(now)", options: options)
    }

    static func delete(_ playlist: Playlist, model: AppModel, done: @escaping () -> Void) {
        model.confirm(title: "¿Eliminar la playlist «\(playlist.name)»?", message: "Las canciones siguen en la biblioteca.",
                      confirm: "Eliminar", destructive: true) {
            do {
                try model.db.deletePlaylist(id: playlist.id)
            } catch {
                model.report(error)
            }
            model.reloadPlaylists()
            done()
        }
    }
}

// MARK: - Editor de una playlist

/// Editor completo: buscar y agregar canciones, quitarlas y reordenarlas arrastrando. Cada cambio se guarda al momento.
private struct PlaylistEditor: View {
    static let rowHeight: CGFloat = 36

    let model: AppModel
    let playlist: Playlist
    let close: () -> Void
    @State private var songs: [Song] = []
    @State private var search = ""
    @State private var dragFrom: Int?
    @State private var dropIndex: Int?

    private var seconds: Double { songs.reduce(0.0) { $0 + SetBuilder.playSeconds($1) } }

    /// Canciones de la biblioteca que coinciden con la búsqueda (por título o artista).
    private var matches: [Song] {
        let words = PlaylistEditing.fold(search).split(separator: " ")
        guard !words.isEmpty else { return [] }
        var result: [Song] = []
        for song in model.library.songs {
            let text = PlaylistEditing.fold(song.name + " " + song.artistsJoined)
            if words.allSatisfy({ text.contains($0) }) {
                result.append(song)
                if result.count == 8 { break }
            }
        }
        return result
    }

    var body: some View {
        let included = Set(songs.map(\.id))
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { close() } label: { Label("Playlists", systemImage: "chevron.left") }
                    .tip("Volver a la lista de playlists")
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.name).font(.gl(.title3).weight(.semibold)).foregroundStyle(Ink.gray(0.1)).lineLimit(1)
                    Text("\(songs.count == 1 ? "1 canción" : "\(songs.count) canciones") · \(SetBuilder.describe(seconds: seconds))")
                        .foregroundStyle(Ink.gray(0.45)).monospacedDigit()
                }
                .padding(.leading, 4)
                Spacer(minLength: 8)
                Menu {
                    Button("Renombrar") { rename() }
                    Button("Agregar la cola actual") { append(model.mixer.queue.map(\.song)) }.disabled(model.mixer.queue.isEmpty)
                    Button("Quitar todas las canciones") { clear() }.disabled(songs.isEmpty)
                    Divider()
                    Button("Eliminar playlist", role: .destructive) { PlaylistActions.delete(playlist, model: model, done: close) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(Ink.gray(0.3))
                        .frame(width: 30, height: 26).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .tip("Más acciones").accessibilityLabel("Más acciones de la playlist")
                Button("Cargar") { PlaylistActions.load(playlist, model: model) }
                    .buttonStyle(PanelButtonStyle(primary: true))
                    .disabled(songs.isEmpty)
            }

            VStack(alignment: .leading, spacing: 0) {
                InputField(placeholder: "Buscar una canción para agregar (título o artista)", text: $search, onSubmit: addFirstMatch)
                if !search.trimmed.isEmpty {
                    let found = matches
                    if found.isEmpty {
                        Text("Ninguna canción coincide").foregroundStyle(Ink.gray(0.5)).padding(.top, 8)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(found) { song in result(song, added: included.contains(song.id)) }
                        }
                        .padding(.top, 6)
                    }
                }
            }

            if songs.isEmpty {
                VStack(spacing: 6) {
                    Text("Esta playlist está vacía").font(.gl(.title3).weight(.semibold))
                    Text("Busca canciones arriba para agregarlas.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(songs.enumerated()), id: \.offset) { index, song in row(index: index, song: song) }
                    }
                    .padding(.vertical, 4)
                }
                .background(shape.fill(Ink.gray(1)))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
                Text("Arrastra una canción para cambiarla de lugar. Los cambios se guardan al momento.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: load)
        .onChange(of: playlist.id) { _, _ in load() }
    }

    private func result(_ song: Song, added: Bool) -> some View {
        Button { if !added { append([song]) } } label: {
            HStack(spacing: 10) {
                Image(systemName: added ? "checkmark" : "plus").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(added ? AnyShapeStyle(Ink.success) : AnyShapeStyle(.tint)).frame(width: 20)
                Text(song.name).foregroundStyle(Ink.gray(0.1)).lineLimit(1)
                Text(song.artistsJoined).foregroundStyle(Ink.gray(0.5)).lineLimit(1)
                Spacer(minLength: 6)
                Text(added ? "Ya está" : song.durationText).foregroundStyle(Ink.gray(0.5)).monospacedDigit()
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(ResultRowStyle())
        .disabled(added)
        .accessibilityLabel(added ? "\(song.name), ya está en la playlist" : "Agregar \(song.name)")
    }

    private func row(index: Int, song: Song) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.gray(0.6)).frame(width: 16)
            Text("\(index + 1)").foregroundStyle(Ink.gray(0.55)).monospacedDigit().frame(width: 26, alignment: .trailing)
            Text(song.name).foregroundStyle(Ink.gray(0.1)).lineLimit(1)
            Text(song.artistsJoined).foregroundStyle(Ink.gray(0.5)).lineLimit(1)
            Spacer(minLength: 6)
            Text(song.durationText).foregroundStyle(Ink.gray(0.5)).monospacedDigit()
            Button { remove(at: index) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.gray(0.45))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Quitar de esta playlist")
            .accessibilityLabel("Quitar \(song.name) de la playlist")
        }
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight)
        .background(dragFrom == index ? Color.primary.opacity(0.08) : .clear)
        .opacity(dragFrom == index ? 0.55 : 1)
        .overlay(alignment: .top) { if dropIndex == index { Rectangle().fill(.tint).frame(height: 2) } }
        .overlay(alignment: .bottom) { if dropIndex == songs.count && index == songs.count - 1 { Rectangle().fill(.tint).frame(height: 2) } }
        .contentShape(Rectangle())
        // Arrastrar en vertical: mueve la canción a la posición donde se suelta.
        .gesture(DragGesture(minimumDistance: 6)
            .onChanged { value in
                dragFrom = index
                dropIndex = PlaylistEditing.dropIndex(from: index, translation: value.translation.height, rowHeight: Self.rowHeight, count: songs.count)
            }
            .onEnded { _ in
                if let target = dropIndex { move(from: index, to: target) }
                dragFrom = nil
                dropIndex = nil
            })
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Subir") { move(from: index, to: index - 1) }
        .accessibilityAction(named: "Bajar") { move(from: index, to: index + 2) }
    }

    // MARK: Cambios

    private func load() {
        let ids = (try? model.db.playlistSongIDs(id: playlist.id)) ?? []
        songs = ids.compactMap { model.library.song($0) }
        search = ""
    }

    private func save(_ updated: [Song]) {
        do {
            try model.db.setPlaylistSongs(id: playlist.id, songIDs: updated.map(\.id))
            songs = updated
            model.reloadPlaylists()
        } catch {
            model.report(error)
        }
    }

    /// Agrega al final las canciones que aún no están.
    private func append(_ new: [Song]) {
        var updated = songs
        var present = Set(songs.map(\.id))
        for song in new where present.insert(song.id).inserted { updated.append(song) }
        guard updated.count != songs.count else {
            model.showToast("Esas canciones ya están en la playlist")
            return
        }
        save(updated)
    }

    private func addFirstMatch() {
        let present = Set(songs.map(\.id))
        if let song = matches.first(where: { !present.contains($0.id) }) { append([song]) }
    }

    private func remove(at index: Int) {
        guard songs.indices.contains(index) else { return }
        var updated = songs
        updated.remove(at: index)
        save(updated)
    }

    private func move(from: Int, to target: Int) {
        let updated = PlaylistEditing.moving(songs, from: from, to: target)
        if updated.map(\.id) != songs.map(\.id) { save(updated) }
    }

    private func clear() {
        model.confirm(title: "¿Quitar todas las canciones de «\(playlist.name)»?", message: "La playlist queda vacía. Las canciones siguen en la biblioteca.",
                      confirm: "Quitar todas", destructive: true) { save([]) }
    }

    private func rename() {
        model.prompt(title: "Renombrar playlist", placeholder: "Nombre", initial: playlist.name, confirm: "Guardar") { name in
            do {
                try model.db.renamePlaylist(id: playlist.id, name: name)
                model.reloadPlaylists()
            } catch {
                model.report(error)
            }
        }
    }
}

/// Fila de resultado de búsqueda: se resalta al pasar el cursor.
private struct ResultRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { hovering = $0 }
        }
    }
}

/// Lógica del editor de playlists, sin interfaz.
enum PlaylistEditing {
    /// Texto en minúsculas y sin tildes, para buscar.
    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// Posición de inserción (0…count) según cuánto se arrastró la fila.
    static func dropIndex(from index: Int, translation: CGFloat, rowHeight: CGFloat, count: Int) -> Int {
        let steps = Int((translation / rowHeight).rounded())
        let target = translation > 0 ? index + steps + 1 : index + steps
        return min(max(0, target), count)
    }

    /// Mueve un elemento a la posición de inserción `target` (contada antes de quitarlo).
    static func moving<T>(_ items: [T], from: Int, to target: Int) -> [T] {
        guard items.indices.contains(from) else { return items }
        var result = items
        let item = result.remove(at: from)
        let destination = target > from ? target - 1 : target
        result.insert(item, at: min(max(0, destination), result.count))
        return result
    }
}
