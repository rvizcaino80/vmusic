import SwiftUI

struct LibraryPanel: View {
    /// ⌘A con la biblioteca abierta (lo envía el monitor de teclado).
    static let selectAll = Notification.Name("salsamania.library.selectAll")
    /// Tecla V con la biblioteca abierta: portada de la canción seleccionada.
    static let showCover = Notification.Name("salsamania.library.showCover")

    @Environment(AppModel.self) private var model
    @Environment(\.isCompact) private var compact
    @State private var selection: Set<Song.ID> = []
    /// Última fila pulsada: origen del tramo al hacer ⇧ clic.
    @State private var anchor: Int64?
    @State private var artistFilter = ""
    @State private var tagFilter = ""
    @FocusState private var searchFocused: Bool

    private var library: Library { model.library }

    var body: some View {
        let songs = library.filtered
        let missing = library.missingFiles
        VStack(alignment: .leading, spacing: 14) {
            actions(songs)
            if compact {
                // Ventana estrecha: artistas y etiquetas lado a lado encima de la tabla.
                HStack(alignment: .top, spacing: 16) {
                    artistFilterList
                    tagFilterList
                }
                .frame(height: 210)
                Divider()
                table(songs, missing: missing)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    // Filtros en una columna lateral, sin recuadros.
                    VStack(alignment: .leading, spacing: 18) {
                        artistFilterList
                        tagFilterList
                    }
                    .frame(width: 300)
                    .padding(.trailing, 16)

                    Divider()

                    table(songs, missing: missing)
                        .padding(.leading, 8)
                }
            }
        }
        .padding(20)
        .onAppear {
            model.reloadPlaylists()
            focusSearchIfPending()
        }
        .onChange(of: model.pendingLibrarySearchFocus) { _, _ in focusSearchIfPending() }
        .onReceive(NotificationCenter.default.publisher(for: LibraryPanel.selectAll)) { _ in selection = Set(songs.map(\.id)) }
        .onReceive(NotificationCenter.default.publisher(for: LibraryPanel.showCover)) { _ in
            // La primera seleccionada en el orden de la lista; si no hay ninguna, la que suena.
            if let song = songs.first(where: { selection.contains($0.id) }) { model.coverSong = song } else { model.showPlayingCover() }
        }
        .onChange(of: songs.count) { _, _ in selection.formIntersection(songs.map(\.id)) }
    }

    private var artistFilterList: some View {
        FilterList(title: "Artistas", noun: "este artista", items: library.artists.map { ($0.id, $0.name) },
                   deselected: Bindable(library).deselectedArtists, rejected: library.rejectedArtists, onReject: { library.toggleRejected(artist: $0) },
                   mode: Bindable(library).artistMode, filter: $artistFilter,
                   onAll: { _ in library.selectAllArtists() }, onNone: library.selectNoArtists, onSolo: library.selectOnlyArtist, model: model)
    }

    private var tagFilterList: some View {
        FilterList(title: "Etiquetas", noun: "esta etiqueta", items: library.tags.map { ($0.id, $0.name) },
                   deselected: Bindable(library).deselectedTags, rejected: library.rejectedTags, onReject: { library.toggleRejected(tag: $0) },
                   mode: Bindable(library).tagMode, filter: $tagFilter,
                   onAll: { library.selectAllTags(includeExcluded: $0) }, onNone: library.selectNoTags, onSolo: library.selectOnlyTag, model: model,
                   accessory: model.continuous.ambiences.isEmpty ? nil : AnyView(ambienceMenu))
    }

    /// Filtra por un ambiente: sus etiquetas, todos los artistas y sin búsqueda.
    private var ambienceMenu: some View {
        Menu {
            ForEach(model.continuous.ambiences) { ambience in
                Button(ambience.name) { library.apply(ambience: ambience) }
            }
        } label: {
            Text("Ambiente")
        }
        .menuStyle(.button).fixedSize()
        .tip("Marca solo las etiquetas de un ambiente (las que puede poner la Autosesión), todos los artistas y limpia la búsqueda")
    }

    // MARK: - Acciones

    private func summary(_ songs: [Song]) -> String {
        let counted = selection.isEmpty ? songs : songs.filter { selection.contains($0.id) }
        let time = SetBuilder.describe(seconds: counted.reduce(0.0) { $0 + SetBuilder.playSeconds($1) })
        if selection.isEmpty { return "\(songs.count == 1 ? "1 canción" : "\(songs.count) canciones") · \(time)" }
        return "\(selection.count) seleccionadas de \(songs.count) · \(time)"
    }

    private func confirmDelete(_ song: Song) {
        model.confirm(title: "¿Eliminar «\(song.name)»?",
                      message: "Se quita de la biblioteca y su archivo de audio va a la Papelera.",
                      confirm: "Eliminar canción", destructive: true) { model.deleteSong(song) }
    }

    /// Canciones seleccionadas, en el orden en que se ven en la tabla.
    private func selected(_ songs: [Song]) -> [Song] { songs.filter { selection.contains($0.id) } }

    private func add(_ songs: [Song], mode: AddMode) {
        let chosen = selected(songs)
        guard !chosen.isEmpty else { return }
        // ⌥ clic: ignora las marcas y la canción suena completa.
        model.mixer.add(chosen, mode: mode, ignoreMarks: NSEvent.modifierFlags.contains(.option))
        selection = []
        // Tras agregar a la cola, el panel se cierra para volver a la mezcla (salvo con la biblioteca fijada).
        model.closePanelAfterAdding()
    }

    private func actions(_ songs: [Song]) -> some View {
        Group {
            if compact {
                // Ventana estrecha: la barra se reparte en dos filas.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        searchField.frame(maxWidth: .infinity)
                        summaryText(songs)
                    }
                    HStack(spacing: 8) {
                        queueButtons(songs)
                        newSessionButton(songs)
                        editButtons(songs)
                        Spacer(minLength: 0)
                        selectButtons(songs)
                        PinButton(pinned: Bindable(model).libraryPinned)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    searchField.frame(width: 300).padding(.trailing, 8)
                    queueButtons(songs)
                    newSessionButton(songs)
                    editButtons(songs)
                    Spacer()
                    summaryText(songs)
                    selectButtons(songs)
                    PinButton(pinned: Bindable(model).libraryPinned)
                }
            }
        }
        .helpTip("⌥ clic en Agregar, Al comienzo o Al final: la canción suena completa, sin sus marcas de inicio y fin. Aleatorio baraja y pone primero las menos reproducidas. Para seleccionar varias sueltas: ⌘ clic; para un tramo: ⇧ clic.")
    }

    /// Atajo B: limpia los filtros de las listas y pone el foco en el buscador.
    private func focusSearchIfPending() {
        guard model.pendingLibrarySearchFocus else { return }
        model.pendingLibrarySearchFocus = false
        artistFilter = ""
        tagFilter = ""
        // Tras abrir el panel se suelta el foco; se pide en el siguiente ciclo para que no se pierda.
        DispatchQueue.main.async { searchFocused = true }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Buscar por título o artista", text: Bindable(library).search).textFieldStyle(.plain)
                .focused($searchFocused)
            if !library.search.isEmpty {
                Button { library.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.horizontal, 10)
        .modifier(InputBox(focused: searchFocused))
    }

    private func queueButtons(_ songs: [Song]) -> some View {
        let none = selection.isEmpty
        let busy = model.mixer.isCrossfading
        return ButtonGroup {
            if model.mixer.queue.isEmpty {
                Button { add(songs, mode: .prepend) } label: { GroupLabel("Agregar") }.disabled(none || busy)
                GroupDivider()
                Button {
                    // Sin selección, entran todas las canciones filtradas.
                    let chosen = none ? songs : selected(songs)
                    model.mixer.add(chosen, mode: .random)
                    selection = []
                    model.closePanelAfterAdding()
                } label: { GroupLabel("Aleatorio") }
                .disabled(busy || (none ? songs.count : selection.count) < 2)
                .tip("Baraja y pone primero las menos reproducidas")
            } else {
                Button { add(songs, mode: .prepend) } label: { GroupLabel("Al comienzo") }.disabled(none || busy)
                GroupDivider()
                Button { add(songs, mode: .append) } label: { GroupLabel("Al final") }.disabled(none || busy)
            }
        }
    }

    /// Con algo ya cargado en la mezcla: empezar de cero solo con las canciones seleccionadas.
    @ViewBuilder private func newSessionButton(_ songs: [Song]) -> some View {
        if !model.mixer.queue.isEmpty || model.audio.decks.contains(where: { $0.song != nil }) {
            Button("Nueva sesión") { model.newSession(with: selected(songs)) }
                .disabled(selection.isEmpty)
                .helpTip("Vacía los decks y la cola y empieza una sesión nueva solo con las canciones seleccionadas, en este orden (pide confirmación)")
        }
    }

    @ViewBuilder private func editButtons(_ songs: [Song]) -> some View {
        if selection.count > 1 {
            Button("Editar \(selection.count)") { model.panel = .batch(selected(songs).map(\.id)) }
                .helpTip("Cambiar etiquetas o artistas de todas las canciones seleccionadas")
        } else {
            Button("Info") { if let id = selection.first { model.panel = .edit(id) } }.disabled(selection.count != 1)
        }
        Button("Eliminar", role: .destructive) { if let song = selected(songs).first { confirmDelete(song) } }.disabled(selection.count != 1)
    }

    /// Conteo y duración total: de la selección si la hay, o de toda la lista filtrada.
    private func summaryText(_ songs: [Song]) -> some View {
        Text(summary(songs)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
    }

    /// Selección rápida. En la tabla también valen ⌘ clic, ⇧ clic y ⌘A.
    private func selectButtons(_ songs: [Song]) -> some View {
        ButtonGroup {
            Button { selection = Set(songs.map(\.id)) } label: { GroupLabel("Seleccionar todas") }
                .disabled(songs.isEmpty || selection.count == songs.count)
                .tip("Selecciona todas las canciones de la lista (⌘A). Para varias sueltas: ⌘ clic; para un tramo: ⇧ clic")
            GroupDivider()
            Button { selection = [] } label: { GroupLabel("Ninguna") }
                .disabled(selection.isEmpty)
        }
    }

    // MARK: - Tabla

    /// Lo que viaja al arrastrar una fila: toda la selección si la fila pertenece a ella.
    private func dragPayload(for song: Song) -> String {
        LibraryDrag.payload(selection.contains(song.id) ? Array(selection) : [song.id])
    }

    // Anchos de columna compartidos por el encabezado y las filas.
    fileprivate enum Column {
        static let actions: CGFloat = 138, duration: CGFloat = 76, plays: CGFloat = 48, decks: CGFloat = 118
    }

    /// Lista propia en vez de `Table`: solo construye las filas visibles, así que filtrar, ordenar o abrir
    /// el panel no obliga a medir cientos de filas.
    private func table(_ songs: [Song], missing: Set<Int64>) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: Column.actions, height: 1)
                header("Título", .name).frame(maxWidth: .infinity, alignment: .leading)
                header("Artista", .artist).frame(maxWidth: .infinity, alignment: .leading)
                header("Duración", .duration, trailing: true).frame(width: Column.duration, alignment: .trailing)
                // En modo compacto no caben las reproducciones ni los botones de deck.
                if !compact {
                    header("R", .playCount, trailing: true).frame(width: Column.plays, alignment: .trailing)
                        .tip("Veces reproducida")
                    Text("Decks").fontWeight(.medium).foregroundStyle(.secondary).frame(width: Column.decks, alignment: .center)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            Rectangle().fill(Ink.gray(0.86)).frame(height: 1)
            if songs.isEmpty {
                Text("Ninguna canción coincide con los filtros").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(songs) { song in
                                LibraryRow(song: song, selected: selection.contains(song.id), missing: missing.contains(song.id), compact: compact, model: model,
                                           onClick: { click(song.id, in: songs) }, onOpen: { model.panel = .edit(song.id) })
                                    .draggable(dragPayload(for: song))
                                    .nativeContextMenu { menuEntries(ids: selection.contains(song.id) ? selection : [song.id], songs: songs) }
                            }
                        }
                    }
                    // «Mostrar en la biblioteca» desde la cola: selecciona la canción y la deja a la vista.
                    .onAppear { reveal(with: proxy) }
                    .onChange(of: model.libraryReveal) { _, _ in reveal(with: proxy) }
                }
            }
        }
    }

    private func reveal(with proxy: ScrollViewProxy) {
        guard let id = model.libraryReveal else { return }
        model.libraryReveal = nil
        selection = [id]
        anchor = id
        // Un instante después: la lista tiene que haberse dibujado con los filtros ya aplicados.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { proxy.scrollTo(id, anchor: .center) }
    }

    private func header(_ title: String, _ sort: SongSort, trailing: Bool = false) -> some View {
        let active = library.sort == sort
        return Button {
            if active { library.ascending.toggle() } else {
                library.sort = sort
                library.ascending = true
            }
        } label: {
            HStack(spacing: 4) {
                if trailing, active { Image(systemName: library.ascending ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold)) }
                Text(title).fontWeight(active ? .bold : .medium)
                if !trailing, active { Image(systemName: library.ascending ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold)) }
            }
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ordenar por \(title)")
    }

    /// Clic: solo esa fila. ⌘ clic: la añade o la quita. ⇧ clic: el tramo desde la última pulsada.
    private func click(_ id: Int64, in songs: [Song]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor, let from = songs.firstIndex(where: { $0.id == anchor }), let to = songs.firstIndex(where: { $0.id == id }) {
            let range = songs[min(from, to)...max(from, to)].map(\.id)
            if flags.contains(.command) { selection.formUnion(range) } else { selection = Set(range) }
            return
        }
        if flags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        anchor = id
    }

    /// Entradas del menú contextual de una fila (o de la selección, si la fila pertenece a ella).
    private func menuEntries(ids: Set<Song.ID>, songs: [Song]) -> [MenuEntry] {
        let chosen = songs.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return [] }
        var entries: [MenuEntry] = [
            .action("Agregar al comienzo de la cola") {
                model.mixer.add(chosen, mode: .prepend)
                model.closePanelAfterAdding()
            },
            .action("Agregar al final de la cola") {
                model.mixer.add(chosen, mode: .append)
                model.closePanelAfterAdding()
            },
            model.playlistMenu(songIDs: chosen.map(\.id)),
        ]
        if chosen.count > 1 {
            entries += [.divider, .action("Editar \(chosen.count) canciones") { model.panel = .batch(chosen.map(\.id)) }]
        }
        if chosen.count == 1, let song = chosen.first {
            entries += [
                .divider,
                .action("Cargar en deck A", enabled: model.mixer.canLoad(into: model.audio.deckA)) { model.mixer.load(song, into: model.audio.deckA); model.closePanelAfterAdding() },
                .action("Cargar en deck B", enabled: model.mixer.canLoad(into: model.audio.deckB)) { model.mixer.load(song, into: model.audio.deckB); model.closePanelAfterAdding() },
                .divider,
                .action("Ver portada") { model.coverSong = song },
                .action("Info") { model.panel = .edit(song.id) },
                .action("Editar marcas en la onda") { model.panel = .wave(song.id) },
                .action("Fragmento de Hora Loca") { model.panel = .partyClip(song.id) },
                .action("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([song.fileURL]) },
                .action("Compartir", enabled: SharedSong(song: song) != nil) { model.shareSongCard(song) },
                .divider,
                .action("Eliminar") { confirmDelete(song) },
            ]
        }
        return entries
    }
}

/// Fila de la lista de canciones.
private struct LibraryRow: View {
    let song: Song
    let selected: Bool
    let missing: Bool
    /// Modo compacto: sin las columnas de reproducciones y decks.
    let compact: Bool
    let model: AppModel
    let onClick: () -> Void
    let onOpen: () -> Void
    @State private var hovering = false

    private typealias Column = LibraryPanel.Column

    var body: some View {
        HStack(spacing: 0) {
            PreviewCell(song: song, model: model).frame(width: Column.actions, alignment: .leading)
            HStack(spacing: 6) {
                Text(song.name).lineLimit(1)
                if missing {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        .tip("Falta el archivo de audio").accessibilityLabel("Falta el archivo de audio")
                }
                if song.hasNote {
                    Image(systemName: "doc.text").foregroundStyle(.secondary).tip(song.note ?? "")
                }
                if song.isRecent {
                    // Amarillo limón sólido con texto oscuro: resalta igual en el esquema oscuro y en el claro.
                    Text("Reciente").fontWeight(.semibold).foregroundStyle(Color(hex: 0x1c1d05))
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(Color(hex: 0xe8f53b), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                ForEach(Array(song.artists.enumerated()), id: \.element.id) { index, artist in
                    Button(artist.name + (index < song.artists.count - 1 ? "," : "")) { model.library.showOnly(artistID: artist.id) }
                        .buttonStyle(.plain)
                }
                if let cantante = song.cantante { Text("con \(cantante)").foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(song.durationText).monospacedDigit().frame(width: Column.duration, alignment: .trailing)
            if !compact {
                Text("\(song.playCount)").monospacedDigit().frame(width: Column.plays, alignment: .trailing)
                DeckLoadButtons(song: song, model: model).frame(width: Column.decks, alignment: .center)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(selected ? model.theme.primary.opacity(0.20) : hovering ? Color.primary.opacity(0.05) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.gray(0.92)).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onOpen)
        .simultaneousGesture(TapGesture().onEnded(onClick))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(song.name), \(song.artistsJoined)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Botón de pre-escucha (mantener pulsado) y acceso al editor de onda.
struct PreviewCell: View {
    let song: Song
    // El modelo se pasa a mano: las celdas pueden quedarse sin entorno al refrescarse.
    let model: AppModel

    var body: some View {
        let active = model.audio.preview.source == "library-\(song.id)"
        HStack(spacing: 4) {
            // La posición horizontal del clic dentro del botón decide desde dónde suena.
            HoldButton(onPress: { ratio in
                model.audio.preview.start(song: song, source: "library-\(song.id)", ratio: ratio)
            }, onRelease: { model.audio.preview.stop() }) {
                Image(systemName: "headphones").foregroundStyle(Color.primary)
            }
            .frame(width: 90, height: 22)
            .background {
                ZStack(alignment: .leading) {
                    Color.primary.opacity(0.08)
                    if active { PreviewProgressFill(preview: model.audio.preview) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .accessibilityLabel("Pre-escucha de \(song.name)")

            Button { model.panel = .wave(song.id) } label: {
                Image(systemName: "waveform").foregroundStyle(Color.primary)
                    .frame(width: 30, height: 22)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Editar marcas de \(song.name)")
        }
        .tip("Pre-escucha: mantén pulsado para escuchar en la salida secundaria (el punto donde pulses define desde dónde). Onda: editar marcas de inicio y fin.")
    }
}

/// Relleno azul del botón de pre-escucha: va desde el punto donde se pulsó hasta el que está sonando.
/// Vista aparte porque la posición cambia 30 veces por segundo.
private struct PreviewProgressFill: View {
    let preview: PreviewPlayer

    var body: some View {
        GeometryReader { geo in
            let total = max(preview.duration, 0.001)
            let from = min(max(preview.startPosition / total, 0), 1)
            let to = min(max(preview.position / total, from), 1)
            Rectangle().fill(.tint)
                .frame(width: max(2, (to - from) * geo.size.width))
                .offset(x: from * geo.size.width)
        }
        .allowsHitTesting(false)
    }
}

/// Lista de filtros con casillas (artistas o etiquetas).
struct FilterList: View {
    let title: String
    /// Cómo se nombra un elemento en el menú: «este artista», «esta etiqueta».
    let noun: String
    let items: [(id: Int64, name: String)]
    @Binding var deselected: Set<Int64>
    /// Elementos en estado «sin»: las canciones que los tengan quedan fuera.
    let rejected: Set<Int64>
    let onReject: (Int64) -> Void
    @Binding var mode: MatchMode
    @Binding var filter: String
    let onAll: (Bool) -> Void
    let onNone: () -> Void
    let onSolo: (Int64) -> Void
    let model: AppModel
    /// Control extra en la cabecera, antes de «Todos / Ninguno» (el menú de ambientes en Etiquetas).
    var accessory: AnyView? = nil

    var body: some View {
        let query = filter.trimmed.normalizedForSearch
        let visible = query.isEmpty ? items : items.filter { $0.name.normalizedForSearch.contains(query) }
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.gl(.headline))
                Text("\(items.count - items.filter { deselected.contains($0.id) || rejected.contains($0.id) }.count)/\(items.count)").foregroundStyle(.secondary).monospacedDigit().fixedSize()
                if !rejected.isEmpty {
                    Text("\(rejected.count) sin").foregroundStyle(Ink.warning).monospacedDigit().fixedSize()
                        .tip("Elementos en «sin»: las canciones que los tengan no aparecen. Clic derecho en uno para cambiarlo.")
                }
                Spacer(minLength: 4)
                if let accessory { accessory }
                // ⌥ clic en "Todos" incluye también las etiquetas excluidas en Ajustes.
                ButtonGroup {
                    Button { onAll(NSEvent.modifierFlags.contains(.option)) } label: { GroupLabel("Todos") }
                        .tip("Marcar todos")
                    GroupDivider()
                    Button(action: onNone) { GroupLabel("Ninguno") }
                        .tip("Desmarcar todos")
                }
            }
            .lineLimit(1)
            if model.settings.showAdvanced {
                HStack(spacing: 8) {
                    InputField(placeholder: "Filtrar", text: $filter)
                    Picker("", selection: $mode) {
                        Text("Unión").tag(MatchMode.any)
                        Text("Inter").tag(MatchMode.all)
                    }
                    .pickerStyle(.segmented).fixedSize().labelsHidden()
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visible, id: \.id) { item in
                        let isRejected = rejected.contains(item.id)
                        FilterRow(name: item.name, isOn: !deselected.contains(item.id) && !isRejected, rejected: isRejected, solo: model.isOptionDown) {
                            if NSEvent.modifierFlags.contains(.option) {
                                onSolo(item.id)
                            } else if isRejected {
                                // Un clic normal sobre un «sin» lo devuelve a marcado.
                                onReject(item.id)
                            } else if deselected.contains(item.id) {
                                deselected.remove(item.id)
                            } else {
                                deselected.insert(item.id)
                            }
                        }
                        // Clic derecho: el tercer estado, además de marcado y desmarcado.
                        .nativeContextMenu {
                            [.action(isRejected ? "Volver a incluir" : "Sin \(noun)") { onReject(item.id) }]
                        }
                    }
                }
            }
        }
    }
}

private struct FilterRow: View {
    let name: String
    let isOn: Bool
    /// Estado «sin»: se dibuja tachado y con una casilla roja con un guion.
    var rejected = false
    let solo: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            if rejected {
                let shape = RoundedRectangle(cornerRadius: 17 * 0.33, style: .continuous)
                ZStack {
                    shape.fill(Color(hex: 0xdc2626))
                    Image(systemName: "minus").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                }
                .frame(width: 17, height: 17)
            } else {
                CheckMark(isOn: isOn, size: 17)
            }
            Text(name).lineLimit(1).strikethrough(rejected).foregroundStyle(rejected ? AnyShapeStyle(Color(hex: 0xdc2626)) : AnyShapeStyle(.primary))
            Spacer(minLength: 0)
            if solo && hovering { Text("SOLO").fontWeight(.bold).foregroundStyle(.tint) }
        }
        .padding(.horizontal, 4)
        .frame(height: 27)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(rejected ? "sin: las canciones que lo tengan no aparecen" : isOn ? "activado" : "desactivado")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }
}

/// Formato de lo que se arrastra desde la biblioteca hacia la cola.
enum LibraryDrag {
    private static let prefix = "salsamania-songs:"

    static func payload(_ ids: [Int64]) -> String { prefix + ids.map(String.init).joined(separator: ",") }

    static func songIDs(from text: String) -> [Int64] {
        guard text.hasPrefix(prefix) else { return [] }
        return text.dropFirst(prefix.count).split(separator: ",").compactMap { Int64($0) }
    }
}

struct HistoryPanel: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<HistoryEntry.ID> = []

    private var chosen: [Song] { model.history.filter { selection.contains($0.id) }.map(\.song) }

    private func add(_ mode: AddMode) {
        guard !chosen.isEmpty else { return }
        model.mixer.add(chosen, mode: mode, ignoreMarks: mode != .random && NSEvent.modifierFlags.contains(.option))
        selection = []
        model.panel = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Historial")
            HStack(spacing: 8) {
                ButtonGroup {
                    if model.mixer.queue.isEmpty {
                        Button { add(.prepend) } label: { GroupLabel("Agregar") }.disabled(selection.isEmpty)
                        GroupDivider()
                        Button { add(.random) } label: { GroupLabel("Aleatorio") }.disabled(selection.count < 2)
                    } else {
                        Button { add(.prepend) } label: { GroupLabel("Al comienzo") }.disabled(selection.isEmpty)
                        GroupDivider()
                        Button { add(.append) } label: { GroupLabel("Al final") }.disabled(selection.isEmpty)
                    }
                }
                Spacer()
                Text("\(model.history.count) canciones recientes").foregroundStyle(.secondary)
            }
            Table(model.history, selection: $selection) {
                TableColumn("Hora") { entry in
                    Text(entry.playedAt, format: .dateTime.day().month(.abbreviated).hour().minute()).foregroundStyle(.secondary)
                }
                .width(130)
                TableColumn("Título") { entry in Text(entry.song.name) }
                TableColumn("Artista") { entry in Text(entry.song.artistsJoined) }
                TableColumn("Decks") { entry in
                    DeckLoadButtons(song: entry.song, model: model)
                }
                .width(112)
            }
            .overlay {
                if model.history.isEmpty { Text("No hay canciones en historial.").foregroundStyle(.secondary) }
            }
        }
        .padding(20)
    }
}

/// Grupo "cargar en deck A | B" de las listas de biblioteca e historial.
/// Es deliberadamente ligero (sin estados propios por botón): hay uno por cada fila visible.
struct DeckLoadButtons: View {
    let song: Song
    let model: AppModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        HStack(spacing: 0) {
            button(model.audio.deckA)
            Rectangle().fill(Ink.gray(0.70)).frame(width: 1, height: 16)
            button(model.audio.deckB)
        }
        .buttonStyle(.plain)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.68), lineWidth: 1))
        .tip("Cargar la canción en un deck")
    }

    private func button(_ deck: Deck) -> some View {
        let enabled = model.mixer.canLoad(into: deck)
        return Button {
            model.mixer.load(song, into: deck)
            // Al cargar en un deck se cierra el panel para ver el deck (salvo con la biblioteca fijada).
            model.closePanelAfterAdding()
        } label: {
            HStack(spacing: 4) {
                Image("IconLoad").resizable().frame(width: 16, height: 16)
                Text(deck.name).fontWeight(.semibold)
            }
            .foregroundStyle(Ink.gray(0.12))
            .opacity(enabled ? 1 : 0.4)
            .padding(.horizontal, 9).frame(height: 24).contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel("Cargar \(song.name) en el deck \(deck.name)")
    }
}

/// Chincheta para fijar la biblioteca. Suelta queda de lado; al fijarla gira a vertical y se clava.
struct PinButton: View {
    @Binding var pinned: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.55)) { pinned.toggle() }
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 15, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                // De lado (45°) cuando está suelta; vertical y un poco hundida cuando está fijada.
                .rotationEffect(.degrees(pinned ? 0 : 45))
                .offset(y: pinned ? 1 : -1)
                .scaleEffect(pinned ? 1 : 0.92)
                .foregroundStyle(pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(hovering ? 0.25 : 0.45)))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(pinned ? "Desfijar biblioteca" : "Fijar biblioteca")
        .tip(pinned ? "Biblioteca fijada: no se cierra al agregar canciones. Clic para soltarla"
                    : "Fijar la biblioteca para que no se cierre al agregar canciones")
    }
}
