import SwiftUI

// MARK: - Artistas y etiquetas

/// Elemento de las listas de gestión (artista o etiqueta).
private struct ManagedItem: Identifiable, Equatable {
    let id: Int64
    let name: String
    let songs: Int
}

/// Lista de gestión común: buscar, crear, renombrar en línea, ver canciones y eliminar.
private struct ManageList: View {
    let title: String
    let singular: String
    let items: [ManagedItem]
    var hint: String = ""
    let onCreate: (String) -> Void
    let onRename: (ManagedItem, String) -> Void
    let onShow: (ManagedItem) -> Void
    var onDelete: ((ManagedItem) -> Void)?

    @State private var query = ""
    @State private var byCount = false
    @State private var editing: Int64?
    @State private var draft = ""
    @State private var hovered: Int64?
    @FocusState private var searching: Bool

    private var visible: [ManagedItem] {
        let q = query.trimmed.normalizedForSearch
        let filtered = q.isEmpty ? items : items.filter { $0.name.normalizedForSearch.contains(q) }
        return byCount ? filtered.sorted { ($1.songs, $0.name) < ($0.songs, $1.name) } : filtered
    }

    private var canCreate: Bool {
        let name = query.trimmed.normalizedForSearch
        return !name.isEmpty && !items.contains { $0.name.normalizedForSearch == name }
    }

    var body: some View {
        let rows = visible
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: title)
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.gray(0.5))
                    TextField("Buscar o crear \(singular)", text: $query, prompt: Text("Buscar o crear \(singular)").foregroundStyle(Ink.gray(0.55)))
                        .textFieldStyle(.plain)
                        .foregroundStyle(Ink.gray(0.1))
                        .focused($searching)
                        .onSubmit { if canCreate { create() } }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.gray(0.6)) }
                            .buttonStyle(.plain).accessibilityLabel("Borrar búsqueda")
                    }
                }
                .modifier(InputBox(focused: searching))
                ButtonGroup {
                    Button { byCount = false } label: { TabLabel("A–Z", selected: !byCount) }
                        .tip("Ordenar por nombre")
                    GroupDivider()
                    Button { byCount = true } label: { TabLabel("Más canciones", selected: byCount) }
                        .tip("Ordenar por número de canciones")
                }
            }

            VStack(spacing: 0) {
                if canCreate {
                    Button(action: create) {
                        HStack(spacing: 8) {
                            Image(systemName: "plus.circle.fill")
                            Text("Crear «\(query.trimmed)»").fontWeight(.semibold).lineLimit(1)
                            Spacer()
                            Text("Enter").foregroundStyle(Ink.gray(0.55))
                        }
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Rectangle().fill(Ink.gray(0.90)).frame(height: 1)
                }
                if rows.isEmpty {
                    Text(items.isEmpty ? "Todavía no hay nada aquí" : "Nada coincide con la búsqueda")
                        .foregroundStyle(Ink.gray(0.5)).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { item in
                                row(item)
                                Rectangle().fill(Ink.gray(0.93)).frame(height: 1).padding(.leading, 14)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(1)))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.gray(0.82), lineWidth: 1))

            HStack {
                Text(items.count == 1 ? "1 \(singular)" : "\(items.count) en total").foregroundStyle(.secondary)
                if !hint.isEmpty { Text("· \(hint)").foregroundStyle(.secondary) }
            }
        }
        .padding(20)
    }

    @ViewBuilder private func row(_ item: ManagedItem) -> some View {
        if editing == item.id {
            HStack(spacing: 8) {
                InputField(placeholder: "Nombre", text: $draft, onSubmit: { commit(item) })
                Button("Guardar") { commit(item) }.buttonStyle(PanelButtonStyle(primary: true)).disabled(draft.trimmed.isEmpty)
                Button("Cancelar") { editing = nil }
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .background(Ink.gray(0.97))
        } else {
            let isHovered = hovered == item.id
            HStack(spacing: 10) {
                Text(item.name).foregroundStyle(Ink.gray(0.1)).lineLimit(1)
                Spacer(minLength: 8)
                if isHovered {
                    if item.songs > 0 {
                        Button("Ver canciones") { onShow(item) }.tip("Abre la biblioteca filtrada")
                    }
                    Button("Renombrar") {
                        draft = item.name
                        editing = item.id
                    }
                    if let onDelete, item.songs == 0 {
                        Button("Eliminar", role: .destructive) { onDelete(item) }
                    }
                }
                Text(item.songs == 1 ? "1 canción" : "\(item.songs) canciones")
                    .foregroundStyle(item.songs == 0 ? Ink.warning : Ink.gray(0.45)).monospacedDigit()
                    .frame(minWidth: 96, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(isHovered ? Ink.gray(0.965) : .clear)
            .contentShape(Rectangle())
            .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
            .onTapGesture(count: 2) {
                draft = item.name
                editing = item.id
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func create() {
        onCreate(query.trimmed)
        query = ""
    }

    private func commit(_ item: ManagedItem) {
        let name = draft.trimmed
        editing = nil
        guard !name.isEmpty, name != item.name else { return }
        onRename(item, name)
    }
}

struct ArtistsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ManageList(title: "Artistas", singular: "artista",
                   items: model.library.artists.map { ManagedItem(id: $0.id, name: $0.name, songs: $0.songCount) },
                   hint: "Doble clic para renombrar",
                   onCreate: { name in run { _ = try model.db.createArtist(name: name) } },
                   onRename: { item, name in run("Artista actualizado") { try model.db.renameArtist(id: item.id, name: name) } },
                   onShow: { item in
                       model.library.showOnly(artistID: item.id)
                       model.panel = .library
                   },
                   onDelete: { item in run { try model.db.deleteArtist(id: item.id) } })
    }

    private func run(_ message: String? = nil, _ work: () throws -> Void) {
        do {
            try work()
            model.library.reload()
            if let message { model.showToast(message) }
        } catch {
            model.report(error)
        }
    }
}

struct TagsPanel: View {
    @Environment(AppModel.self) private var model

    private var items: [ManagedItem] {
        var counts: [Int64: Int] = [:]
        for song in model.library.songs { for tag in song.tags { counts[tag.id, default: 0] += 1 } }
        return model.library.assignableTags.map { ManagedItem(id: $0.id, name: $0.name, songs: counts[$0.id] ?? 0) }
    }

    var body: some View {
        ManageList(title: "Etiquetas", singular: "etiqueta", items: items,
                   hint: "Los nombres se guardan en minúsculas, sin acentos y con guiones",
                   onCreate: { name in run { _ = try model.db.createTag(name: name) } },
                   onRename: { item, name in run("Etiqueta actualizada") { try model.db.renameTag(id: item.id, name: name) } },
                   onShow: { item in
                       model.library.deselectedArtists = []
                       model.library.search = ""
                       model.library.selectOnlyTag(item.id)
                       model.panel = .library
                   },
                   onDelete: { item in
                       run("Etiqueta eliminada") {
                           try model.db.deleteTag(id: item.id)
                           // Que no quede como excluida una etiqueta que ya no existe.
                           model.settings.excludedTagIDs.remove(item.id)
                       }
                   })
    }

    private func run(_ message: String? = nil, _ work: () throws -> Void) {
        do {
            try work()
            model.library.reload()
            if let message { model.showToast(message) }
        } catch {
            model.report(error)
        }
    }
}

// MARK: - Ajustes

struct SettingsPanel: View {
    @Environment(AppModel.self) private var model
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Ajustes")
            Form {
                Section("Reproducción") {
                    LabeledContent("Tiempo de crossfader") {
                        Stepper("\(Int(settings.crossfaderTime)) s", value: $settings.crossfaderTime, in: 0...10, step: 1)
                    }
                    LabeledContent("Velocidad base") {
                        Stepper("\(settings.baseSpeed > 0 ? "+" : "")\(settings.baseSpeed)", value: $settings.baseSpeed, in: -20...20)
                    }
                    Toggle("Igualar el tempo durante la mezcla", isOn: $settings.matchTempo)
                        .helpTip("La canción que entra se acerca al tempo de la que sale (hasta un 10 %) y vuelve al suyo en 10 segundos")
                    if settings.matchTempo {
                        Toggle("Mostrar el ajuste de tempo en cada deck", isOn: $settings.showMixAdjustment)
                            .helpTip("Junto a la velocidad del deck aparece «Mix −2» o «Mix +3»: los puntos de velocidad que el tempo igualado aplica, o va a aplicar, a esa canción al mezclarla")
                    }
                    Toggle("Volumen parejo entre canciones", isOn: $settings.evenVolume)
                        .helpTip("Cada canción se sube o se baja según su volumen medido, para que todas suenen a un nivel parecido. No cambia la canción por dentro: las partes suaves siguen suaves. Una canción aún sin medir suena tal cual")
                    Toggle("Limitador en la salida", isOn: $settings.outputLimiter)
                        .helpTip("Evita la saturación cuando suenan a la vez dos decks y un efecto, o cuando el volumen parejo sube una canción grabada muy bajo")
                    LabeledContent("Canciones automáticas en la cola") {
                        Stepper(settings.continuousAhead == 1 ? "1 canción" : "\(settings.continuousAhead) canciones",
                                value: $settings.continuousAhead, in: ContinuousMix.aheadRange)
                    }
                    .helpTip("Con la música continua activa, la cola lleva siempre al final este número de canciones elegidas por el ambiente, para que veas qué viene. Lo que añadas a mano queda delante de ellas")
                    Toggle("Mini reproductor en el notch", isOn: $settings.showNotch)
                        .helpTip("En pantallas con notch: al pasar el ratón por el notch se despliega con la canción que suena, la siguiente y los controles")
                }
                Section("Salidas de audio") {
                    LabeledContent("Salida principal (decks)") { InputPicker(options: deviceOptions, selection: deviceSelection($settings.deckDeviceUID)) }
                    LabeledContent("Salida secundaria (pre-escucha)") { InputPicker(options: deviceOptions, selection: deviceSelection($settings.previewDeviceUID)) }
                    if !model.audio.bluetooth.enabled {
                        Button("Mostrar los dispositivos Bluetooth emparejados") { model.audio.bluetooth.enable() }
                            .helpTip("Añade a las dos listas los altavoces y audífonos emparejados con este Mac aunque estén desconectados. Al elegir uno, se conecta y suena solo Salsamanía; el resto del Mac sigue por su salida")
                    }
                    if let message = model.audio.bluetooth.message {
                        HStack(spacing: 8) {
                            if model.audio.bluetooth.connecting != nil { ProgressView().controlSize(.small) }
                            Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                RemoteSection(remote: model.remote)
                Section("Biblioteca") {
                    LabeledContent("Agregados recientes") {
                        Stepper("\(settings.recentHours) h", value: $settings.recentHours, in: 1...500)
                    }
                    LabeledContent("Historial reciente") {
                        Stepper("\(settings.historyLimit) canciones", value: $settings.historyLimit, in: 1...200)
                    }
                    // Etiquetas excluidas: pastillas que se activan con un clic, en vez de una lista larga de casillas.
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Etiquetas excluidas")
                            Spacer()
                            Text(settings.excludedTagIDs.isEmpty ? "Ninguna" : "\(settings.excludedTagIDs.count)")
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                        Text("Las etiquetas excluidas quedan desmarcadas en el filtro de la biblioteca hasta que las marques ahí. Clic en una para excluirla o volver a incluirla.")
                            .font(.gl(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        FlowLayout(spacing: 6) {
                            ForEach(model.library.tags) { tag in
                                let excluded = settings.excludedTagIDs.contains(tag.id)
                                Button {
                                    if excluded { settings.excludedTagIDs.remove(tag.id) } else { settings.excludedTagIDs.insert(tag.id) }
                                } label: {
                                    HStack(spacing: 5) {
                                        if excluded { Image(systemName: "eye.slash.fill").font(.system(size: 10, weight: .semibold)) }
                                        Text(tag.name).lineLimit(1)
                                    }
                                    .font(.gl(.callout).weight(.medium))
                                    .foregroundStyle(excluded ? Ink.onAccent : Ink.gray(0.2))
                                    .padding(.horizontal, 11).frame(height: 28)
                                    .background(Capsule().fill(excluded ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(0.94))))
                                    .overlay(Capsule().strokeBorder(excluded ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Ink.gray(0.82)), lineWidth: 1))
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(tag.name)
                                .accessibilityValue(excluded ? "Excluida" : "Incluida")
                            }
                        }
                    }
                    Toggle("Filtros avanzados en la biblioteca", isOn: $settings.showAdvanced)
                        .helpTip("Añade a las listas de artistas y etiquetas un buscador y el modo Unión o Intersección")
                    Toggle("Actualizar portadas automáticamente", isOn: $settings.autoUpdateCovers)
                }
                Section("Apariencia") {
                    LabeledContent("Esquema de color") {
                        InputPicker(options: [("dark", "Oscuro"), ("light", "Claro")], selection: $settings.modernScheme)
                    }
                    LabeledContent("Temporada") {
                        InputPicker(options: [(Season.automatic, "Automática")] + Season.allCases.map { ($0.rawValue, $0.label) } + [(Season.off, "Desactivada")],
                                    selection: $settings.seasonMode)
                    }
                    .helpTip("Adorna los decks según la época del año")
                    if settings.seasonMode != Season.off {
                        Toggle("Animaciones de temporada", isOn: $settings.seasonAnimations)
                            .helpTip("Nieve, estrellas con fuegos artificiales o niebla en el fondo de los decks. No se muestran con «Reducir movimiento» activado en macOS")
                    }
                }
                Section("Tempo, tonalidad y volumen") {
                    LabeledContent("Canciones analizadas") {
                        Text("\(model.analyzer.analyzedCount) de \(model.library.songs.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    if model.analyzer.running {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Analizando… quedan \(model.analyzer.pending)").foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                            Button("Detener") { model.analyzer.stop() }
                        }
                    } else {
                        Button("Analizar las que faltan") { model.analyzer.analyzeMissing() }
                            .disabled(model.analyzer.analyzedCount >= model.library.songs.count - model.library.missingFiles.count)
                    }
                }
                Section("Letras") {
                    Toggle("Buscar la letra de las canciones", isOn: $settings.lyricsEnabled)
                        .helpTip("Al cargar una canción en un deck se busca su letra en LRCLIB y se guarda. Se ve en el panel Letra (⌘7)")
                    if settings.lyricsEnabled {
                        Toggle("Corregir los tiempos con el audio", isOn: $settings.lyricsAutoCorrect)
                            .helpTip("Las letras descargadas suelen venir de otra versión de la canción. Con esto se transcribe el audio en este Mac y se ajustan los tiempos de cada línea. La primera vez descarga un modelo de 632 MB; cada canción tarda unos segundos y se hace una sola vez")
                        Toggle("Mostrar la letra en los decks", isOn: $settings.lyricsInDeck)
                            .helpTip("Bajo la onda de cada deck aparece la línea que suena, y se va coloreando a medida que se canta")
                        Toggle("Guardar un archivo .lrc junto a cada canción", isOn: $settings.lyricsExportLRC)
                        if model.lyrics.batchRemaining > 0 {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Preparando letras… quedan \(model.lyrics.batchRemaining)").foregroundStyle(.secondary).monospacedDigit()
                                Spacer()
                                Button("Detener") { model.lyrics.stopBatch() }
                            }
                        } else {
                            Button("Preparar las letras de toda la biblioteca") { model.lyrics.prepareLibrary() }
                                .helpTip("Avanza solo con el Mac enchufado y mientras no suena música")
                        }
                    }
                }
                Section("Actualizaciones") {
                    LabeledContent("Versión instalada") { Text(updater.version).foregroundStyle(.secondary) }
                    if Updater.isConfigured {
                        Toggle("Buscar actualizaciones al abrir la app", isOn: Binding(get: { updater.checksOnLaunch }, set: { updater.checksOnLaunch = $0 }))
                            .helpTip("Solo se busca al abrir; nunca mientras la app está en uso. Si hay una versión nueva, se ofrece instalarla.")
                        Button("Buscar actualizaciones ahora") { updater.checkForUpdates() }.disabled(!updater.canCheck)
                    } else {
                        Text("Esta compilación no tiene configuradas las actualizaciones.").foregroundStyle(.secondary)
                    }
                }
                Section("Datos") {
                    LabeledContent("Carpeta de música") { Text(Paths.musicDir.path).textSelection(.enabled).foregroundStyle(.secondary) }
                    LabeledContent("Canciones") { Text("\(model.library.songs.count)") }
                    Button("Nombres propios en los títulos") { model.panel = .problems }
                        .helpTip("Abre Solución de problemas, donde se ven y se cambian las palabras que conservan la mayúscula en los títulos")
                    Button("Mostrar carpeta de datos en Finder") { NSWorkspace.shared.open(Paths.appSupport) }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // El formulario agrupado trae 20 pt de margen lateral propio; se compensa para que las tarjetas
            // queden alineadas con el título y los botones del panel.
            .padding(.horizontal, -20)
            Text("Los cambios se aplican al momento.").font(.gl(.caption)).foregroundStyle(.secondary)
        }
        .padding(20)
        .onAppear {
            model.audio.refreshDevices()
            model.audio.bluetooth.refresh()
        }
    }

    private var deviceOptions: [(value: String, label: String)] {
        [("", "Predeterminada del sistema")] + model.audio.devices.map { ($0.uid, $0.name) }
            + disconnectedDevices.map { (Self.bluetoothPrefix + $0.address, "\($0.name) (desconectado)") }
    }

    private static let bluetoothPrefix = "bluetooth:"

    private var disconnectedDevices: [PairedAudioDevice] {
        BluetoothOutputs.disconnected(model.audio.bluetooth.paired, outputs: model.audio.devices)
    }

    /// Un dispositivo desconectado no se guarda como salida hasta que se conecta. Si el recordado está
    /// desconectado, la lista lo muestra así en vez de quedarse en «Seleccionar».
    private func deviceSelection(_ saved: Binding<String>) -> Binding<String> {
        Binding {
            guard let device = disconnectedDevices.first(where: { BluetoothOutputs.matches(uid: saved.wrappedValue, address: $0.address) })
            else { return saved.wrappedValue }
            return Self.bluetoothPrefix + device.address
        } set: { value in
            guard let device = disconnectedDevices.first(where: { Self.bluetoothPrefix + $0.address == value }) else {
                saved.wrappedValue = value
                return
            }
            model.audio.bluetooth.connect(device) { uid in
                saved.wrappedValue = uid
                // Si ya era la salida recordada, guardarla otra vez no basta para que los decks pasen a ella.
                model.audio.applyDevices()
            }
        }
    }
}

/// Ajustes del control remoto: activarlo y el código QR para abrirlo en el teléfono.
private struct RemoteSection: View {
    @Bindable var remote: RemoteControl

    var body: some View {
        Section("Control remoto") {
            Toggle("Controlar desde el teléfono", isOn: $remote.enabled)
                .helpTip("Abre en el teléfono una página para ver lo que suena, pausar, pasar de canción, buscar en la biblioteca y manejar la cola. El teléfono debe estar en la misma red Wi-Fi que este Mac.")
            switch remote.status {
            case .off:
                EmptyView()
            case .failed(let message):
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            case .running:
                if let link = remote.link {
                    HStack(alignment: .top, spacing: 14) {
                        if let code = SongCard.qr(link) {
                            Image(decorative: code, scale: 1).interpolation(.none).resizable().frame(width: 132, height: 132)
                                .padding(6).background(RoundedRectangle(cornerRadius: 8).fill(.white))
                                .accessibilityLabel("Código QR del control remoto")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Escanea el código con la cámara del teléfono. Para tenerlo como una app, en Safari toca Compartir y «Añadir a pantalla de inicio».")
                                .font(.gl(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Text(link).font(.gl(.callout)).textSelection(.enabled).lineLimit(2)
                            ForEach(remote.addressLinks.filter { $0 != link }, id: \.self) { other in
                                Text(other).font(.gl(.caption)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1)
                            }
                            HStack {
                                Button("Copiar enlace") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(link, forType: .string)
                                }
                                Button("Cambiar enlace") { remote.renewToken() }
                                    .helpTip("Crea un enlace nuevo. Los teléfonos que tenían el anterior dejan de entrar hasta que escaneen el código otra vez.")
                            }
                        }
                    }
                    Text("Cualquiera que tenga el enlace y esté en la misma red puede manejar la música.")
                        .font(.gl(.caption)).foregroundStyle(.secondary)
                } else {
                    Text("Este Mac no está conectado a ninguna red.").foregroundStyle(.secondary)
                }
            }
        }
    }
}
