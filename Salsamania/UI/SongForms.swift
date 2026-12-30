import SwiftUI
import UniformTypeIdentifiers

// MARK: - Piezas comunes

/// Selector de un artista con búsqueda (sin acentos) y opción de crear uno nuevo.
struct ArtistField: View {
    let label: String
    @Binding var selection: Int64?
    var suggestion: String = ""
    // El modelo se pasa a mano: dentro de un Form el entorno puede no llegar al refrescar (mismo fallo que en Table).
    let model: AppModel
    // -testOpenArtist YES abre el desplegable al mostrarse (capturas de prueba).
    @State private var open = UserDefaults.standard.bool(forKey: "testOpenArtist")
    @State private var query = UserDefaults.standard.string(forKey: "testArtistQuery") ?? ""

    var body: some View {
        let current = model.library.artists.first { $0.id == selection }
        Button {
            query = current == nil ? suggestion : ""
            open = true
        } label: {
            HStack(spacing: 8) {
                Text(current?.name ?? "Seleccionar artista").foregroundStyle(current == nil ? Ink.gray(0.55) : Ink.gray(0.1)).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.gray(0.45))
            }
            .frame(maxWidth: .infinity)
            .modifier(InputBox())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: FormField.width)
        .accessibilityLabel(label)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ArtistPopover(query: $query, selection: $selection, open: $open, model: model)
        }
    }
}

/// Lista desplegable de artistas: búsqueda, filas con resaltado y opción de crear.
private struct ArtistPopover: View {
    @Binding var query: String
    @Binding var selection: Int64?
    @Binding var open: Bool
    let model: AppModel
    @FocusState private var searching: Bool
    @State private var hovered: Int64?

    private var matches: [Artist] {
        let q = query.trimmed.normalizedForSearch
        return q.isEmpty ? model.library.artists : model.library.artists.filter { $0.name.normalizedForSearch.contains(q) }
    }

    private var canCreate: Bool {
        let name = query.trimmed.lowercased()
        return !name.isEmpty && !model.library.artists.contains { $0.name.trimmed.lowercased() == name }
    }

    var body: some View {
        let matches = matches
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.gray(0.5))
                TextField("Buscar artista", text: $query, prompt: Text("Buscar artista").foregroundStyle(Ink.gray(0.55)))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(Ink.gray(0.1))
                    .focused($searching)
                    .onSubmit { if let first = matches.first { choose(first.id) } else if canCreate { create() } }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            Rectangle().fill(Ink.gray(0.88)).frame(height: 1)

            // La lista tiene alto fijo: si el desplegable cambiara de tamaño al escribir,
            // su ventana tendría que recalcularse en cada tecla.
            if matches.isEmpty {
                Text("Ningún artista coincide").foregroundStyle(Ink.gray(0.5))
                    .frame(maxWidth: .infinity).frame(height: 300)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matches) { artist in row(artist) }
                    }
                    .padding(6)
                }
                .frame(height: 300)
            }

            if canCreate {
                Rectangle().fill(Ink.gray(0.88)).frame(height: 1)
                Button(action: create) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                        Text("Crear «\(query.trimmed)»").fontWeight(.semibold).lineLimit(1)
                        Spacer()
                    }
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .font(.gl(.body))
        .multilineTextAlignment(.leading)
        .frame(width: 340)
        .background(Ink.gray(1))
        .presentationBackground(Ink.gray(1))
        .environment(\.colorScheme, Ink.panelScheme)
        .tint(model.theme.primary)
        .onAppear { searching = true }
    }

    private func row(_ artist: Artist) -> some View {
        let isCurrent = artist.id == selection
        let isHovered = hovered == artist.id
        return Button { choose(artist.id) } label: {
            HStack(spacing: 8) {
                Text(artist.name).foregroundStyle(Ink.gray(0.1)).fontWeight(isCurrent ? .semibold : .regular).lineLimit(1)
                Spacer(minLength: 8)
                if artist.songCount > 0 { Text("\(artist.songCount)").foregroundStyle(Ink.gray(0.55)).monospacedDigit() }
                if isCurrent { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.tint) }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? AnyShapeStyle(model.theme.primary.opacity(0.14)) : AnyShapeStyle(isCurrent ? Ink.gray(0.95) : Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? artist.id : (hovered == artist.id ? nil : hovered) }
    }

    private func choose(_ id: Int64) {
        selection = id
        open = false
    }

    private func create() {
        do {
            let created = try model.db.createArtist(name: query)
            model.library.reload()
            choose(created.id)
        } catch {
            model.report(error)
        }
    }
}

/// Lista editable de artistas de una canción.
struct ArtistsEditor: View {
    @Binding var artists: [Int64?]
    var suggestions: [String] = []
    let model: AppModel

    /// Enlace por posición que no falla si la fila ya se quitó.
    private func slot(_ index: Int) -> Binding<Int64?> {
        Binding(get: { artists.indices.contains(index) ? artists[index] : nil },
                set: { if artists.indices.contains(index) { artists[index] = $0 } })
    }

    var body: some View {
        ForEach(artists.indices, id: \.self) { index in
            HStack(alignment: .center, spacing: 12) {
                Text("Artista \(index + 1)")
                Spacer(minLength: 8)
                HStack {
                    ArtistField(label: "Artista \(index + 1)", selection: slot(index),
                                suggestion: index < suggestions.count ? suggestions[index] : "", model: model)
                    if artists.count > 1 {
                        Button { if artists.indices.contains(index) { artists.remove(at: index) } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).accessibilityLabel("Quitar artista \(index + 1)")
                    }
                }
            }
        }
        Button("Agregar artista \(artists.count + 1)") { artists.append(nil) }
    }
}

/// Casillas de etiquetas asignables.
struct TagPicker: View {
    @Binding var selection: Set<Int64>
    let model: AppModel
    /// Etiquetas que se muestran; si es nil, todas las que se pueden asignar.
    var tags: [Tag]? = nil
    /// Para quitar: las elegidas van en rojo y con una X.
    var removing = false

    var body: some View {
        // Etiquetas como "chips": las elegidas se rellenan con el color del tema (rojo si se van a quitar).
        let fill = removing ? AnyShapeStyle(Ink.danger) : AnyShapeStyle(.tint)
        FlowLayout(spacing: 8) {
            ForEach(tags ?? model.library.assignableTags) { tag in
                let isOn = selection.contains(tag.id)
                Button {
                    if isOn { selection.remove(tag.id) } else { selection.insert(tag.id) }
                } label: {
                    HStack(spacing: 5) {
                        if isOn { Image(systemName: removing ? "xmark" : "checkmark").font(.system(size: 10, weight: .bold)) }
                        Text(tag.name).font(.gl(.body).weight(isOn ? .semibold : .regular)).lineLimit(1)
                    }
                    .foregroundStyle(isOn ? Ink.onAccent : Ink.gray(0.15))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(isOn ? fill : AnyShapeStyle(Ink.gray(1))))
                    .overlay(Capsule().strokeBorder(isOn ? fill : AnyShapeStyle(Ink.gray(0.70)), lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tag.name)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .animation(.easeOut(duration: 0.12), value: selection)
    }
}

// MARK: - Información de la canción

struct EditPanel: View {
    let songID: Int64
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var cantante = ""
    @State private var compositor = ""
    @State private var note = ""
    @State private var artists: [Int64?] = [nil]
    @State private var tags: Set<Int64> = []
    @State private var zoom = 0.0
    @State private var noCrossfade = false
    @State private var noCrossfadeIn = false
    /// Ambientes que no eligen esta canción.
    @State private var excludedIn: Set<String> = []
    @State private var coverURL = ""
    @State private var pendingCover: (data: Data, ext: String)?
    @State private var previewImage: NSImage?
    @State private var busy = false
    /// Valores con los que se abrió el formulario, para saber si hay cambios sin guardar.
    @State private var original: Snapshot?

    private struct Snapshot: Equatable {
        var name: String, cantante: String, compositor: String, note: String
        var artists: [Int64?], tags: Set<Int64>, zoom: Double, noCrossfade: Bool, noCrossfadeIn: Bool, excludedIn: Set<String>
    }

    private var snapshot: Snapshot {
        Snapshot(name: name, cantante: cantante, compositor: compositor, note: note, artists: artists, tags: tags,
                 zoom: zoom, noCrossfade: noCrossfade, noCrossfadeIn: noCrossfadeIn, excludedIn: excludedIn)
    }

    private var song: Song? { model.library.song(songID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Info de canción")
            if let song {
                Form {
                    Section {
                        ArtistsEditor(artists: $artists, model: model)
                        FormField(label: "Título", text: $name)
                        FormField(label: "Cantante", text: $cantante, placeholder: "Opcional")
                        FormField(label: "Compositor", text: $compositor, placeholder: "Opcional")
                        HStack(alignment: .top, spacing: 12) {
                        Text("Nota").padding(.top, 6)
                        Spacer(minLength: 8)
                        NoteEditor(text: $note, height: 64).frame(maxWidth: FormField.width)
                    }
                    }
                    Section("Portada") {
                        HStack(alignment: .top, spacing: 16) {
                            CDView(cover: previewImage, zoom: zoom, color: model.theme.waveA, spinning: false,
                                   showCover: previewImage.map { image in {
                                       // Se muestra la imagen elegida aunque todavía no se haya guardado.
                                       model.coverPreview = image
                                       model.coverSong = song
                                   } })
                                .frame(width: 140, height: 140)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    InputField(placeholder: "URL de imagen o de página", text: $coverURL, onSubmit: loadCoverFromURL)
                                    Button("Cargar", action: loadCoverFromURL).disabled(coverURL.trimmed.isEmpty || busy)
                                }
                                HStack {
                                    Button("Seleccionar imagen", action: pickCoverFile)
                                    Button("Buscar automáticamente") { autoCover(song) }.disabled(busy)
                                    if busy { ProgressView().controlSize(.small) }
                                }
                                LabeledContent("Zoom") { Slider(value: $zoom, in: 0...10, step: 1) }
                            }
                        }
                    }
                    Section("Etiquetas") { TagPicker(selection: $tags, model: model) }
                    Section("Mezcla") {
                        Toggle("Arrancar sin crossfade", isOn: $noCrossfadeIn)
                            .toggleStyle(CheckToggleStyle())
                            .helpTip("La canción anterior suena hasta su final y esta entra justo después, sin mezclarse con ella. «Mezclar ahora» sigue usando el crossfade.")
                        Toggle("Terminar sin crossfade", isOn: $noCrossfade)
                            .toggleStyle(CheckToggleStyle())
                            .helpTip("La canción suena hasta su final y la siguiente entra justo después, sin mezclarse con ella. «Mezclar ahora» sigue usando el crossfade.")
                    }
                    Section {
                        ForEach(model.continuous.ambiences) { ambience in
                            Toggle(ambience.name, isOn: Binding(
                                get: { excludedIn.contains(ambience.id) },
                                set: { if $0 { excludedIn.insert(ambience.id) } else { excludedIn.remove(ambience.id) } }))
                                .toggleStyle(CheckToggleStyle())
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text("No sonar en estos ambientes")
                            HelpIcon(text: "Los ambientes marcados no eligen esta canción en la música continua ni en la Autosesión. Puedes seguir poniéndola a mano.")
                        }
                    }
                    if let dates = model.calendar.rule(for: song.id) {
                        Section {
                            LabeledContent("Suena sola en estas fechas") {
                                HStack(spacing: 6) {
                                    Text(dates.label).multilineTextAlignment(.trailing)
                                    HelpIcon(text: "Fuera de estas fechas la música automática no la elige; a mano puedes ponerla siempre. Se cambian en Automatizaciones, en «Calendario».")
                                }
                            }
                        }
                    }
                    Section {
                        if let loudness = song.loudness {
                            LabeledContent("Volumen") {
                                HStack(spacing: 6) {
                                    InfoBadge(text: String(format: "%.1f LUFS", loudness))
                                    InfoBadge(text: String(format: "%+.1f dB", Loudness.gainDB(for: loudness)))
                                    HelpIcon(text: "Volumen promedio de la canción, medido por la app, y los decibelios que «Volumen parejo» le sube o le baja al sonar para nivelarla con las demás.")
                                }
                            }
                        }
                        LabeledContent("Tempo y tonalidad") {
                            HStack(spacing: 6) {
                                if let bpm = song.bpm {
                                    InfoBadge(text: String(format: "%.0f BPM", bpm))
                                }
                                if let key = song.musicalKey {
                                    InfoBadge(text: TrackAnalysis.camelot(for: key).map { "\($0) · \(key)" } ?? key)
                                }
                                if song.bpm == nil && song.musicalKey == nil {
                                    Text("Sin analizar").foregroundStyle(.secondary)
                                } else {
                                    HelpIcon(text: song.bpmManual
                                             ? "El tempo lo marcaste a mano: los análisis automáticos no lo cambian. La tonalidad la estima la app y lleva su código Camelot."
                                             : "Tempo y tonalidad estimados por la app. Si el tempo no cuadra con lo que oyes, márcalo a mano con «Marcar tempo». La tonalidad lleva su código Camelot.")
                                }
                                Button("Marcar tempo") { model.tapTempoSongID = song.id }
                                    .helpTip("Marca el pulso a golpecitos (en la carcasa del Mac, con la barra espaciadora o con clics) y guarda ese tempo")
                            }
                        }
                        LabeledContent("Reproducciones") { Text("\(song.playCount)") }
                        LabeledContent("Duración") { Text(song.durationText) }
                        if song.ytid.count == 11, let url = song.youtubeURL {
                            Button("Ver original en YouTube Music") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // El formulario agrupado trae 20 pt de margen lateral propio; se compensa para que las tarjetas
            // queden alineadas con el título y los botones del panel.
            .padding(.horizontal, -20)
                HStack {
                    Button("Editar marcas en la onda") { model.requestPanel(.wave(songID)) }
                    Spacer()
                    Button("Cancelar") { model.closeDetail() }
                    Button("Guardar") { save(song) }
                        .keyboardShortcut(.defaultAction).buttonStyle(PanelButtonStyle(primary: true))
                        .disabled(tags.isEmpty || name.trimmed.isEmpty)
                }
            } else {
                Text("La canción ya no existe.").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .onAppear(perform: load)
        .unsavedChanges(original != nil && (snapshot != original || pendingCover != nil),
                        "Los cambios en la información de la canción no se han guardado.")
    }

    private func load() {
        guard let song else { return }
        name = song.name
        cantante = song.cantante ?? ""
        compositor = song.compositor ?? ""
        note = song.note ?? ""
        artists = song.artists.isEmpty ? [nil] : song.artists.map { Optional($0.id) }
        tags = Set(song.tags.map(\.id)).subtracting([Tag.recentID])
        zoom = song.coverZoom
        noCrossfade = song.noCrossfade
        noCrossfadeIn = song.noCrossfadeIn
        excludedIn = Set(model.continuous.ambiences.filter { $0.excludes(song.id) }.map(\.id))
        previewImage = CoverStore.shared.image(ytid: song.ytid)
        original = snapshot
    }

    private func setPending(_ cover: (data: Data, ext: String)?) {
        guard let cover, let image = NSImage(data: cover.data) else {
            model.showToast("No se encontró una imagen válida", error: true)
            return
        }
        pendingCover = cover
        previewImage = image
    }

    private func loadCoverFromURL() {
        guard let url = URL(string: coverURL.trimmed), url.scheme?.hasPrefix("http") == true else { return }
        busy = true
        Task { @MainActor in
            setPending(await CoverResolver.fetch(url))
            busy = false
        }
    }

    private func autoCover(_ song: Song) {
        busy = true
        Task { @MainActor in
            setPending(await CoverResolver.automatic(for: song))
            busy = false
        }
    }

    private func pickCoverFile() {
        let panel = NSOpenPanel()
        panel.title = "Seleccionar portada"
        panel.allowedContentTypes = [.jpeg, .png, .webP, .gif, .heic]
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        setPending((data, url.pathExtension))
    }

    private func save(_ song: Song) {
        do {
            try model.db.updateSong(id: song.id, name: name, cantante: cantante, compositor: compositor, note: note,
                                    artistIDs: artists.compactMap { $0 }, tagIDs: Array(tags))
            try model.db.setCoverZoom(id: song.id, zoom: zoom)
            try model.db.setNoCrossfade(id: song.id, value: noCrossfade)
            try model.db.setNoCrossfadeIn(id: song.id, value: noCrossfadeIn)
            for ambience in model.continuous.ambiences {
                model.continuous.setExcluded(excludedIn.contains(ambience.id), song: song.id, in: ambience.id)
            }
            if let cover = pendingCover { CoverStore.shared.save(data: cover.data, ytid: song.ytid, ext: cover.ext) }
            model.songChanged(song.id)
            // Las etiquetas ID3 no se reescriben mientras la canción está cargada en un deck.
            let loaded = model.audio.decks.contains { $0.song?.id == song.id }
            if !loaded, let updated = model.library.song(song.id) { Task { await Tools.writeID3(updated) } }
            model.closeDetail()
        } catch {
            model.report(error)
        }
    }
}

// MARK: - Agregar MP3

struct AddMP3Panel: View {
    @Environment(AppModel.self) private var model
    @State private var file: URL?
    @State private var name = ""
    @State private var cantante = ""
    @State private var compositor = ""
    @State private var artists: [Int64?] = [nil]
    @State private var tags: Set<Int64> = []
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Agregar MP3")
            Form {
                Section {
                    if model.pendingImports.count > 1 {
                        Text("Quedan \(model.pendingImports.count) archivos por importar; se abren uno a uno.")
                            .font(.gl(.callout)).foregroundStyle(.secondary)
                    }
                    LabeledContent("Archivo") {
                        HStack {
                            Text(file?.lastPathComponent ?? "Ninguno").foregroundStyle(file == nil ? .secondary : .primary).lineLimit(1)
                            Button("Seleccionar", action: pick)
                        }
                    }
                    ArtistsEditor(artists: $artists, model: model)
                    FormField(label: "Título", text: $name)
                    FormField(label: "Cantante", text: $cantante, placeholder: "Opcional")
                    FormField(label: "Compositor", text: $compositor, placeholder: "Opcional")
                }
                Section("Etiquetas") { TagPicker(selection: $tags, model: model) }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // El formulario agrupado trae 20 pt de margen lateral propio; se compensa para que las tarjetas
            // queden alineadas con el título y los botones del panel.
            .padding(.horizontal, -20)
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if model.pendingImports.count > 1 {
                    Button("Omitir este archivo") { nextPending(skipCurrent: true) }.disabled(busy)
                }
                Button("Guardar", action: save).keyboardShortcut(.defaultAction).buttonStyle(PanelButtonStyle(primary: true))
                    .disabled(file == nil || name.trimmed.isEmpty || tags.isEmpty || busy)
            }
        }
        .padding(20)
        .onAppear { takePending() }
        .onChange(of: model.pendingImports) { _, _ in takePending() }
        .unsavedChanges(file != nil, model.pendingImports.count > 1
                        ? "Quedan \(model.pendingImports.count) archivos sin importar."
                        : "El archivo elegido no se ha importado todavía.")
        .onDisappear { model.pendingImports = [] }
    }

    /// Carga en el formulario el siguiente archivo soltado desde Finder.
    private func takePending() {
        guard file == nil, let next = model.pendingImports.first else { return }
        file = next
        name = next.deletingPathExtension().lastPathComponent
    }

    private func nextPending(skipCurrent: Bool) {
        if let file, model.pendingImports.first == file { model.pendingImports.removeFirst() }
        file = nil
        name = ""
        cantante = ""
        compositor = ""
        if model.pendingImports.isEmpty {
            if !skipCurrent { model.panel = .library }
        } else {
            takePending()
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.title = "Seleccionar archivo de audio"
        panel.allowedContentTypes = [.mp3, .mpeg4Audio, .wav, .aiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        if name.trimmed.isEmpty { name = url.deletingPathExtension().lastPathComponent }
    }

    private func save() {
        guard let file else { return }
        busy = true
        Task { @MainActor in
            do {
                _ = try await model.downloads.importMP3(file: file, name: name, cantante: cantante, compositor: compositor,
                                                        artistIDs: artists.compactMap { $0 }, tagIDs: Array(tags))
                model.showToast("Canción importada")
                nextPending(skipCurrent: false)
            } catch {
                model.report(error)
            }
            busy = false
        }
    }
}

// MARK: - Descargar

struct DownloadPanel: View {
    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var videoID: String?
    @State private var title = ""
    @State private var cantante = ""
    @State private var compositor = ""
    @State private var note = ""
    @State private var artists: [Int64?] = [nil]
    @State private var suggestions: [String] = []
    @State private var unmatched: [String] = []
    @State private var tags: Set<Int64> = []
    @State private var newTag = ""
    @State private var thumbnail: URL?
    @State private var loadingInfo = false
    @State private var message: String?
    @State private var playlistID: String?
    /// El enlace pegado es una playlist o un álbum de Spotify.
    @State private var spotifyLink = false
    /// Pestaña visible: "new" (descargar una canción), "list" (ver las descargas) o "follow" (playlist del teléfono).
    @State private var tab = "new"
    /// Marcas, velocidad y demás que llegaron con una canción compartida, y el vídeo al que pertenecen.
    @State private var sharedExtras: SongExtras?
    @State private var sharedVideo: String?
    /// Aviso de lo que trae la canción compartida que está en el formulario.
    @State private var sharedNote: String?
    /// Escucha en curso para identificar la canción que suena en el ambiente.
    @State private var listening: Task<Void, Never>?
    /// Resultado de la última identificación.
    @State private var heardNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Descargar") {
                // Solo mientras queden canciones de la lista por resolver (dudosas, sin resultado o sin marcar).
                if let session = model.listImport {
                    let left = session.unresolvedCount(requested: Set(model.downloads.tasks.map(\.videoID)))
                    if left > 0 {
                        Button("Volver a la lista (\(left))") { model.panel = .importList }
                            .tip("Quedan \(left) canciones de «\(session.list.name)» sin descargar: dudosas, sin resultado o que dejaste sin marcar")
                    }
                }
                Button("Importar lista") { model.openImportList() }
                    .helpTip("Importa una lista desde un enlace de Spotify o de YouTube Music (playlist o álbum), o desde un archivo JSON. La app marca las canciones que ya tienes, busca las que haga falta en YouTube Music y te deja revisarlas antes de descargar.")
            }
            HStack {
                ButtonGroup {
                    Button { tab = "new" } label: { TabLabel("Nueva descarga", selected: tab == "new") }
                    GroupDivider()
                    Button { tab = "list" } label: {
                        TabLabel(model.downloads.activeCount > 0 ? "Descargas \(model.downloads.activeCount)" : "Descargas", selected: tab == "list")
                    }
                    GroupDivider()
                    Button { tab = "follow" } label: { TabLabel("Desde el teléfono", selected: tab == "follow") }
                }
                Spacer()
            }
            if tab == "list" {
                DownloadsListView()
            } else if tab == "follow" {
                FollowPlaylistView()
            } else {
            Form {
                Section {
                    HStack(spacing: 8) {
                        InputField(placeholder: "Pega aquí el enlace de YouTube Music o YouTube", text: $url)
                            .onChange(of: url) { _, _ in urlChanged() }
                        Button(action: toggleListening) {
                            HStack(spacing: 6) {
                                Group {
                                    if listening != nil { ProgressView().controlSize(.small) } else { Image(systemName: "mic.fill") }
                                }
                                .frame(width: 16, height: 16)
                                Text(listening != nil ? "Escuchando…" : "Identificar")
                            }
                        }
                        .tip(listening != nil ? "Escuchando por el micrófono… (clic para cancelar)"
                             : "Identifica la canción que está sonando en el ambiente y la busca en YouTube Music. Escucha hasta 13 segundos por el micrófono.")
                        .accessibilityLabel(listening != nil ? "Cancelar la escucha" : "Identificar la canción que suena")
                    }
                    if let heardNote {
                        Text(heardNote).font(.gl(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let playlistID {
                        HStack(spacing: 8) {
                            Text("Este enlace pertenece a una playlist.").foregroundStyle(.secondary)
                            Spacer()
                            Button("Descargar la playlist entera") { model.panel = .downloadPlaylist(playlistID) }
                        }
                    }
                    if spotifyLink {
                        HStack(spacing: 8) {
                            Text("Este enlace es una lista de Spotify.").foregroundStyle(.secondary)
                            Spacer()
                            Button("Importar la lista") { model.importSpotifyList(url) }
                        }
                    }
                    if let sharedNote {
                        Text(sharedNote).font(.gl(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if loadingInfo { ProgressView().controlSize(.small) }
                    if let message { Text(message).font(.gl(.callout)).foregroundStyle(.red) }
                    if let thumbnail {
                        AsyncImage(url: thumbnail) { $0.resizable().scaledToFit() } placeholder: { Color.clear }
                            .frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    if let videoID {
                        ListenButton(videoID: videoID, title: title, model: model, labeled: true)
                    }
                }
                Section {
                    FormField(label: "Título", text: $title)
                    ArtistsEditor(artists: $artists, suggestions: suggestions, model: model)
                    ForEach(unmatched, id: \.self) { name in
                        HStack {
                            Text("No se encontró coincidencia exacta para (\(name)).").font(.gl(.callout)).foregroundStyle(.orange)
                            Button("Crear") { createArtist(name) }
                        }
                    }
                    FormField(label: "Cantante", text: $cantante, placeholder: "Opcional")
                    FormField(label: "Compositor", text: $compositor, placeholder: "Opcional")
                    HStack(alignment: .top, spacing: 12) {
                        Text("Nota").padding(.top, 6)
                        Spacer(minLength: 8)
                        NoteEditor(text: $note, height: 64).frame(maxWidth: FormField.width)
                    }
                }
                Section("Etiquetas") {
                    TagPicker(selection: $tags, model: model)
                    HStack {
                        InputField(placeholder: "Nueva etiqueta", text: $newTag, onSubmit: createTag)
                        Button("Crear", action: createTag).disabled(newTag.trimmed.isEmpty)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // El formulario agrupado trae 20 pt de margen lateral propio; se compensa para que las tarjetas
            // queden alineadas con el título y los botones del panel.
            .padding(.horizontal, -20)
            .onChange(of: artists.first ?? nil) { _, first in inferGenre(first) }

            HStack {
                Spacer()
                Button("Descargar", action: submit)
                    .keyboardShortcut(.defaultAction).buttonStyle(PanelButtonStyle(primary: true))
                    .disabled(videoID == nil || tags.isEmpty || title.trimmed.isEmpty || artists.compactMap { $0 }.isEmpty)
            }

            }
        }
        .padding(20)
        .onAppear {
            #if DEBUG
            // -testDownloadTab new|list|follow: pestaña con la que se abre (capturas).
            if let name = UserDefaults.standard.string(forKey: "testDownloadTab") { tab = name }
            #endif
            // Tras encolar una tanda (playlist o lista importada) se abre directamente la lista de descargas.
            if model.downloads.revealList {
                model.downloads.revealList = false
                tab = "list"
            }
            if model.pendingShared != nil { applyShared() } else { pasteFromClipboard() }
        }
        // Una canción compartida que llega con el panel ya abierto.
        .onChange(of: model.pendingShared) { _, value in if value != nil { applyShared() } }
        .onDisappear { listening?.cancel() }
    }

    /// Escucha por el micrófono, identifica la canción y pone en el formulario su versión de YouTube Music.
    private func toggleListening() {
        if let listening {
            listening.cancel()
            self.listening = nil
            return
        }
        heardNote = nil
        message = nil
        listening = Task { @MainActor in
            defer { if !Task.isCancelled { listening = nil } }
            do {
                guard let song = try await SongRecognizer.listen() else {
                    if !Task.isCancelled { message = "No se pudo identificar la canción. Acerca el micrófono a la música y vuelve a intentarlo." }
                    return
                }
                let name = song.artist.isEmpty ? song.title : "\(song.title) — \(song.artist)"
                let item = ImportList.Item(artists: song.artist.isEmpty ? [] : [song.artist], title: song.title)
                if let owned = ListImport.findInLibrary(item, songs: model.library.songs) {
                    heardNote = "Suena «\(name)». Ya la tienes en la biblioteca como «\(owned.name)»."
                    return
                }
                heardNote = "Suena «\(name)». Buscándola en YouTube Music…"
                let found = try await ListImport.search(item)
                guard !Task.isCancelled else { return }
                guard let found else {
                    heardNote = "Suena «\(name)», pero no se encontró en YouTube Music."
                    return
                }
                heardNote = "Suena «\(name)»." + (found.confident ? "" : " El resultado de YouTube Music es dudoso: escúchalo antes de descargar.")
                url = "https://music.youtube.com/watch?v=\(found.id)"
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { message = error.localizedDescription }
            }
        }
    }

    /// Último enlace enviado a descargar, para no volver a pegarlo al reabrir el panel.
    private static var lastSubmitted: String?

    private func pasteFromClipboard() {
        guard url.isEmpty, let text = NSPasteboard.general.string(forType: .string), let id = Metadata.videoID(from: text),
              id != Self.lastSubmitted else { return }
        url = text.trimmed
    }

    private func urlChanged() {
        message = nil
        let text = url.trimmed
        guard !text.isEmpty else {
            videoID = nil
            playlistID = nil
            spotifyLink = false
            heardNote = nil
            clearShared()
            return
        }
        playlistID = DownloadManager.playlistID(from: text)
        spotifyLink = SpotifyList.reference(from: text) != nil
        guard let id = Metadata.videoID(from: text) else {
            videoID = nil
            if playlistID == nil && !spotifyLink { message = "El enlace debe ser de YouTube Music o YouTube." }
            return
        }
        guard id != videoID else { return }
        videoID = id
        // Se pegó otro enlace: lo que traía la canción compartida ya no corresponde.
        clearShared()
        // El audio se va pidiendo ya: así «Escuchar» responde antes cuando se pulse.
        model.streamPreview.prepare(id)
        if (try? model.db.songExists(ytid: id)) == true { message = "Esa canción ya está en la biblioteca." }
        loadingInfo = true
        Task { @MainActor in
            let info = await Metadata.fetch(videoID: id)
            loadingInfo = false
            guard videoID == id, let info else { return }
            title = model.titleStyle.format(info.title)
            thumbnail = info.thumbnail
            suggestions = info.artists
            unmatched = []
            var matched: [Int64?] = []
            for name in info.artists {
                if let match = ArtistMatcher.match(name, in: model.library.artists) {
                    matched.append(match.artist.id)
                    if !match.exact { unmatched.append(name) }
                } else {
                    matched.append(nil)
                    unmatched.append(name)
                }
            }
            artists = matched.isEmpty ? [nil] : matched
        }
    }

    private func clearShared() {
        sharedExtras = nil
        sharedVideo = nil
        sharedNote = nil
    }

    /// Rellena el formulario con una canción compartida, como si se hubiera pegado su enlace,
    /// pero con los datos que eligió quien la envió en lugar de los de YouTube.
    private func applyShared() {
        guard let shared = model.pendingShared else { return }
        model.pendingShared = nil
        tab = "new"
        message = nil
        playlistID = nil
        spotifyLink = false
        // El vídeo se fija antes que el enlace: así el cambio de enlace no va a buscar los datos a YouTube.
        videoID = shared.videoID
        url = "https://music.youtube.com/watch?v=\(shared.videoID)"
        title = model.titleStyle.format(shared.title)
        cantante = shared.cantante ?? ""
        compositor = shared.compositor ?? ""
        note = shared.note ?? ""
        // Artistas: los que ya existen quedan elegidos; los demás se ofrecen para crearlos.
        suggestions = shared.artists
        unmatched = []
        var matched: [Int64?] = []
        for name in shared.artists {
            if let match = ArtistMatcher.match(name, in: model.library.artists) {
                matched.append(match.artist.id)
                if !match.exact { unmatched.append(name) }
            } else {
                matched.append(nil)
                unmatched.append(name)
            }
        }
        artists = matched.isEmpty ? [nil] : matched
        // Etiquetas: se marcan las que existen; las que no, se avisan para crearlas si se quiere.
        var chosen: Set<Int64> = []
        var missing: [String] = []
        for name in shared.tags {
            let slug = Database.slug(name)
            if let tag = model.library.assignableTags.first(where: { $0.name == slug }) { chosen.insert(tag.id) } else { missing.append(slug) }
        }
        tags = chosen
        newTag = missing.first ?? ""
        sharedExtras = SongExtras(start: shared.start, end: shared.end, speed: shared.speed, noCrossfade: shared.noCrossfade,
                                  noCrossfadeIn: shared.noCrossfadeIn)
        sharedVideo = shared.videoID
        model.streamPreview.prepare(shared.videoID)
        var parts = ["Canción compartida. Revisa los datos y pulsa «Descargar»."]
        var extras: [String] = []
        if shared.start != nil || shared.end != nil { extras.append("marcas de inicio y fin") }
        if shared.speed != 0 { extras.append("velocidad \(shared.speed > 0 ? "+" : "")\(shared.speed)") }
        if shared.noCrossfadeIn { extras.append("arrancar sin crossfade") }
        if shared.noCrossfade { extras.append("terminar sin crossfade") }
        if !extras.isEmpty { parts.append("Trae " + extras.joined(separator: ", ") + ", que se aplican al descargar.") }
        if !missing.isEmpty { parts.append("Etiquetas que no tienes: " + missing.joined(separator: ", ") + ".") }
        sharedNote = parts.joined(separator: " ")
        thumbnail = nil
        let id = shared.videoID
        Task { @MainActor in
            let cover = await CoverResolver.youtubeMusicCoverURL(videoID: id)
            if videoID == id { thumbnail = cover }
        }
    }

    private func createArtist(_ name: String) {
        do {
            let created = try model.db.createArtist(name: name)
            model.library.reload()
            if let index = suggestions.firstIndex(of: name), artists.indices.contains(index) {
                artists[index] = created.id
            } else if let empty = artists.firstIndex(where: { $0 == nil }) {
                artists[empty] = created.id
            } else {
                artists.append(created.id)
            }
            unmatched.removeAll { $0 == name }
        } catch {
            model.report(error)
        }
    }

    private func createTag() {
        do {
            let created = try model.db.createTag(name: newTag)
            model.library.reload()
            tags.insert(created.id)
            newTag = ""
        } catch {
            model.report(error)
        }
    }

    /// Al elegir el primer artista se propone su etiqueta más frecuente.
    private func inferGenre(_ artistID: Int64?) {
        guard let artistID, tags.isEmpty else { return }
        var counts: [Tag: Int] = [:]
        for song in model.library.songs where song.artists.contains(where: { $0.id == artistID }) {
            for tag in song.tags where tag.id != Tag.recentID && tag.name != "reciente" { counts[tag, default: 0] += 1 }
        }
        if let best = counts.max(by: { ($0.value, $1.key.name) < ($1.value, $0.key.name) }) { tags = [best.key.id] }
    }

    private func submit() {
        guard let videoID else { return }
        model.downloads.start(DownloadRequest(videoID: videoID, title: model.titleStyle.format(title), cantante: cantante.nilIfEmpty,
                                              compositor: compositor.nilIfEmpty, note: note.nilIfEmpty,
                                              artistIDs: artists.compactMap { $0 }, tagIDs: Array(tags), coverURL: thumbnail,
                                              // Marcas y velocidad de una canción compartida, si el formulario sigue siendo de ese vídeo.
                                              extras: sharedVideo == videoID ? sharedExtras : nil))
        clearShared()
        Self.lastSubmitted = videoID
        // El formulario se limpia de inmediato para permitir varias descargas a la vez.
        url = ""
        self.videoID = nil
        title = ""
        cantante = ""
        compositor = ""
        note = ""
        artists = [nil]
        suggestions = []
        unmatched = []
        tags = []
        thumbnail = nil
        message = nil
        // Se pasa a la pestaña de descargas para seguir el avance; «Nueva descarga» queda lista para la siguiente.
        tab = "list"
    }
}
