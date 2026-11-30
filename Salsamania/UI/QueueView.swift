import SwiftUI
import UniformTypeIdentifiers

struct QueueView: View {
    @Environment(AppModel.self) private var model
    @State private var dropIndex: Int?
    @FocusState private var searchFocused: Bool

    private var mixer: Mixer { model.mixer }

    var body: some View {
        VStack(spacing: 12) {
            transport
            list
            if !mixer.queue.isEmpty || mixer.canUndo { footer }
        }
    }

    // MARK: - Transporte

    private var transport: some View {
        HStack(spacing: 12) {
            if Ink.modern {
                // En el tema Moderno el transporte está en la barra de mezcla; aquí va el título de la cola.
                Text("Cola").font(.gl(.title3).weight(.semibold)).foregroundStyle(Ink.fg)
            } else {
            // Transporte: misma pieza agrupada que la barra inferior.
            HStack(spacing: 0) {
                if mixer.isAnySounding {
                    iconButton("pause.fill", size: 20, width: 60, help: "Pausar") { mixer.pause() }.disabled(!mixer.canPause)
                } else {
                    iconButton("play.fill", size: 20, width: 60, help: "Reproducir") { mixer.play() }.disabled(!mixer.canPlay)
                }
                groupDivider
                iconButton("forward.end.fill", size: 15, width: 50, help: "Siguiente") { mixer.next() }.disabled(!mixer.canNext)
            }
            .modifier(BarGroup(height: 44))
            if mixer.isAnySounding {
                Toggle("Autopausa", isOn: Bindable(mixer).autopause)
                    .toggleStyle(CheckToggleStyle())
                    .foregroundStyle(Ink.fg.opacity(0.85))
                    .tip("Al terminar la canción actual no arranca la siguiente")
            }
            Toggle("Música continua", isOn: Bindable(model.continuous).enabled)
                .toggleStyle(CheckToggleStyle())
                .foregroundStyle(Ink.fg.opacity(0.85))
                .tip("Si la cola se vacía mientras suena música, se rellena sola según los pesos de Automatizaciones")
            }
            Spacer()
            if !mixer.queue.isEmpty {
                let toEnd = model.isOptionDown
                HStack(spacing: 0) {
                    iconButton(toEnd ? "arrow.down.to.line" : "arrow.up.to.line", help: toEnd ? "Mover al final" : "Mover al inicio (⌥: al final)") {
                        mixer.moveSelected(toEnd: toEnd)
                    }
                    groupDivider
                    iconButton("chevron.up", help: "Subir") { mixer.moveSelected(by: -1) }
                    groupDivider
                    iconButton("chevron.down", help: "Bajar") { mixer.moveSelected(by: 1) }
                    groupDivider
                    iconButton("trash", help: "Quitar de la cola (Supr)") { mixer.removeSelected() }
                }
                .modifier(BarGroup())
                .disabled(!mixer.hasSelection)
                HStack(spacing: 0) {
                    deckButton(mixer.deckA, color: model.theme.waveA)
                    groupDivider
                    deckButton(mixer.deckB, color: model.theme.waveB)
                }
                .modifier(BarGroup())
            }
        }
    }

    private var groupDivider: some View { Rectangle().fill(Ink.fg.opacity(0.22)).frame(width: 1, height: 20) }

    private func iconButton(_ icon: String, size: CGFloat = 14, width: CGFloat = 42, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Ink.fg)
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(BarButtonStyle())
        .tip(help)
        .accessibilityLabel(help)
    }

    private func deckButton(_ deck: Deck, color: Color) -> some View {
        Button {
            mixer.loadSelected(into: deck)
        } label: {
            HStack(spacing: 6) {
                Image("IconLoad").resizable().scaledToFit().frame(width: 18, height: 18).foregroundStyle(Ink.fg)
                Text(deck.name).font(.gl(.body).weight(.bold)).foregroundStyle(Ink.onDeck)
                    .frame(width: 20, height: 20).background(color, in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(BarButtonStyle())
        .disabled(!mixer.hasSelection || !mixer.canLoad(into: deck))
        .tip("Cargar la canción seleccionada en el deck \(deck.name)")
        .accessibilityLabel("Cargar en el deck \(deck.name)")
    }

    // MARK: - Lista

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                    ForEach(Array(mixer.queue.enumerated()), id: \.element.id) { index, entry in
                        QueueRow(index: index, entry: entry, selected: mixer.selection.contains(entry.id),
                                 repeatsArtist: mixer.repeatsArtist(at: index), color: model.theme.waveA,
                                 lineAbove: dropIndex == index, lineBelow: dropIndex == mixer.queue.count && index == mixer.queue.count - 1,
                                 model: model, dropIndex: $dropIndex)
                    }
                    } header: {
                        if Ink.modern && !mixer.queue.isEmpty { QueueColumns() }
                    }
                }
            }
            .scrollIndicators(.never)
            // Soltar canciones arrastradas desde la biblioteca: se agregan al final.
            .dropDestination(for: String.self) { items, _ in
                let songs = items.flatMap { LibraryDrag.songIDs(from: $0) }.compactMap { model.library.song($0) }
                guard !songs.isEmpty else { return false }
                mixer.add(songs, mode: .append)
                return true
            }
            .onChange(of: mixer.selection) { _, selection in
                if selection.count == 1, let id = selection.first { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
            .overlay {
                if mixer.queue.isEmpty {
                    Text("La cola está vacía.\nAgrega canciones desde la biblioteca.")
                        .multilineTextAlignment(.center).foregroundStyle(Ink.fg.opacity(0.4))
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Pie

    private var footer: some View {
        VStack(spacing: 12) {
            // División sutil entre la lista y la barra inferior.
            Rectangle().fill(Ink.fg.opacity(0.14)).frame(height: 1)
            HStack(spacing: 12) {
                QueueSummary(mixer: mixer)
                Spacer()
                if mixer.queue.count > 3 { searchField }
                // Acciones de la cola agrupadas en una sola pieza con divisores.
                HStack(spacing: 0) {
                    if let label = mixer.undoLabel {
                        barButton("Deshacer", icon: "arrow.uturn.backward", help: "Deshacer: \(label)") { mixer.undo() }
                        barDivider
                    }
                    if !mixer.queue.isEmpty {
                        barButton("Revolver", icon: "shuffle", help: "Baraja la cola (⌥ clic: solo lo que está después de la fila seleccionada)") {
                            mixer.shuffle(afterSelection: NSEvent.modifierFlags.contains(.option))
                        }
                        barDivider
                        barButton("Guardar", icon: "asset:IconSave", help: "Guardar la cola como playlist") {
                            model.prompt(title: "Guardar playlist", message: "Si ya existe una playlist con ese nombre, se reemplaza su contenido.",
                                         placeholder: "Nombre", initial: AppModel.defaultPlaylistName(), confirm: "Guardar") { name in
                                _ = model.savePlaylist(name: name, songIDs: mixer.queue.map(\.song.id), message: "Playlist guardada")
                            }
                        }
                        barDivider
                        barButton("Vaciar", icon: "trash", help: "Vaciar la cola", color: Ink.windowDark ? Color(hex: 0xfca5a5) : Color(hex: 0xb91c1c)) {
                            model.confirm(title: "¿Vaciar la cola de reproducción?", message: "Se quitan todas las canciones de la cola. Puedes deshacerlo justo después.",
                                          confirm: "Vaciar", destructive: true) { mixer.clear() }
                        }
                    }
                }
                .modifier(BarGroup())
            }
        }
    }

    private var barDivider: some View { Rectangle().fill(Ink.fg.opacity(0.22)).frame(width: 1, height: 20) }

    private func barButton(_ title: String, icon: String, help: String, color: Color = Ink.fg, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if icon.hasPrefix("asset:") {
                    Image(String(icon.dropFirst(6))).resizable().scaledToFit().frame(width: 14, height: 14)
                } else {
                    Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                }
                Text(title).font(.gl(.body).weight(.medium)).lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(color)
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(BarButtonStyle())
        .tip(help)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.fg.opacity(0.55))
            TextField("Buscar en lista", text: Bindable(mixer).queueSearch, prompt: Text("Buscar en lista").foregroundStyle(Ink.fg.opacity(0.45)))
                .textFieldStyle(.plain)
                .foregroundStyle(Ink.fg)
                .focused($searchFocused)
                .onChange(of: mixer.queueSearch) { _, _ in mixer.selectFirstMatch() }
                .onSubmit { mixer.stepSearch(1) }
            let matches = mixer.searchMatches
            if !matches.isEmpty {
                Text("\(mixer.searchIndex + 1)/\(matches.count)").monospacedDigit().foregroundStyle(Ink.fg.opacity(0.7))
                Button { mixer.stepSearch(-1) } label: { Image(systemName: "chevron.up") }.accessibilityLabel("Coincidencia anterior")
                Button { mixer.stepSearch(1) } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Coincidencia siguiente")
            }
            if !mixer.queueSearch.isEmpty {
                Button { mixer.queueSearch = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Borrar búsqueda")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Ink.fg.opacity(0.7))
        .padding(.horizontal, 10)
        .frame(minWidth: 150, maxWidth: 230, minHeight: 34, maxHeight: 34)
        .background(RoundedRectangle(cornerRadius: Ink.radius(9, modern: 17), style: .continuous).fill(Ink.modern ? Ink.fg.opacity(0.06) : .black.opacity(0.28)))
        .overlay(RoundedRectangle(cornerRadius: Ink.radius(9, modern: 17), style: .continuous)
            .strokeBorder(searchFocused ? AnyShapeStyle(model.theme.waveA) : AnyShapeStyle(Ink.fg.opacity(0.28)), lineWidth: searchFocused ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_CO")
        f.dateFormat = "h:mm a"
        return f
    }()

    static func describe(_ date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        let time = timeFormatter.string(from: date)
        switch days {
        case 0: return "Termina hoy a las \(time)"
        case 1: return "Termina mañana a las \(time)"
        case 2: return "Termina pasado mañana a las \(time)"
        default: return "Termina aproximadamente en \(days) días"
        }
    }
}

/// Conteo y hora estimada de fin. Vista aparte: la hora depende de la posición de los decks,
/// que cambia 30 veces por segundo, y así no arrastra al resto de la cola.
private struct QueueSummary: View {
    let mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(mixer.queue.count == 1 ? "1 canción restante" : "\(mixer.queue.count) canciones")
            if let end = mixer.estimatedEnd { Text(QueueView.describe(end)) }
        }
        .font(.gl(.callout)).foregroundStyle(Ink.fg.opacity(0.7))
        .lineLimit(1)
        .fixedSize()
    }
}

private struct QueueRow: View {
    static var height: CGFloat { Ink.modern ? 38 : 28 }

    let index: Int
    let entry: QueueEntry
    let selected: Bool
    let repeatsArtist: Bool
    let color: Color
    let lineAbove: Bool
    let lineBelow: Bool
    let model: AppModel
    @Binding var dropIndex: Int?
    @State private var hovering = false
    @State private var holdTimer: DispatchWorkItem?
    @State private var pressed = false
    @State private var dragging = false
    @State private var collapseOnRelease = false

    private var previewing: Bool { model.audio.preview.source == "queue-\(entry.id)" }

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index + 1)").foregroundStyle(Ink.fg.opacity(0.4)).frame(width: 40, alignment: .trailing).monospacedDigit()
            if Ink.modern { SmallCover(ytid: entry.song.ytid).frame(width: 28, height: 28) }
            if Ink.modern {
                // Tres columnas: canción, artista y duración.
                Text(entry.song.name).foregroundStyle(Ink.fg).frame(maxWidth: .infinity, alignment: .leading)
                Text(entry.song.artistsJoined).foregroundStyle(Ink.fg.opacity(0.6)).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(entry.song.name).foregroundStyle(Ink.fg)
                Text(entry.song.artistsJoined).foregroundStyle(Ink.fg.opacity(0.5))
                Spacer(minLength: 0)
            }
            // Los avisos van en un hueco de ancho fijo en Moderno: así no mueven las columnas de una fila a otra.
            HStack(spacing: 6) {
                if entry.auto {
                    Image(systemName: "infinity").foregroundStyle(Ink.fg.opacity(0.45)).tip("Añadida por la música continua")
                }
                if entry.ignoreMarks {
                    Image(systemName: "scissors.badge.ellipsis").foregroundStyle(Ink.fg.opacity(0.5)).tip("Suena completa, sin marcas")
                }
                if previewing {
                    Image(systemName: "headphones").foregroundStyle(color)
                } else if repeatsArtist {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).tip("Artista se reprodujo recientemente")
                }
            }
            .frame(width: Ink.modern ? QueueColumns.icons : nil, alignment: .trailing)
            if Ink.modern {
                // Lo que va a sonar: con marcas de inicio y fin, salvo que la fila las ignore.
                Text(entry.ignoreMarks ? entry.song.durationText : Song.format(seconds: SetBuilder.playSeconds(entry.song)))
                    .foregroundStyle(Ink.fg.opacity(0.6)).monospacedDigit()
                    .frame(width: QueueColumns.time, alignment: .trailing)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(Ink.modern
                    // Filas alternas con un velo muy leve, para seguir la línea de cada canción.
                    ? (selected ? color.opacity(0.24) : hovering ? Ink.fg.opacity(0.07) : index % 2 == 1 ? Ink.fg.opacity(0.028) : .clear)
                    : (selected ? color.opacity(0.58) : hovering ? color.opacity(0.29) : .clear),
                    in: RoundedRectangle(cornerRadius: Ink.modern ? 9 : 0, style: .continuous))
        .overlay(alignment: .leading) { if selected && !Ink.modern { Rectangle().fill(color).frame(width: 3) } }
        .overlay(alignment: .top) { if lineAbove { Rectangle().fill(Ink.fg).frame(height: 2) } }
        .overlay(alignment: .bottom) { if lineBelow { Rectangle().fill(Ink.fg).frame(height: 2) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Clic: selecciona (⌘ alterna, ⇧ extiende). Mantener pulsado 500 ms: pre-escucha.
        // Arrastrar en vertical: reordena las filas seleccionadas.
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !pressed {
                    pressed = true
                    press()
                }
                guard !previewing else { return }
                if !dragging, abs(value.translation.height) > 8 {
                    dragging = true
                    holdTimer?.cancel()
                    collapseOnRelease = false
                }
                if dragging {
                    let steps = Int((value.translation.height / Self.height).rounded())
                    let target = value.translation.height > 0 ? index + steps + 1 : index + steps
                    dropIndex = min(max(0, target), model.mixer.queue.count)
                }
            }
            .onEnded { _ in
                holdTimer?.cancel()
                holdTimer = nil
                if previewing { model.audio.preview.stop() }
                if dragging, let target = dropIndex {
                    model.mixer.moveSelected(to: target)
                } else if collapseOnRelease {
                    model.mixer.select(entry.id)
                }
                dropIndex = nil
                pressed = false
                dragging = false
                collapseOnRelease = false
            })
        .contextMenu {
            Button("Información de la canción") { model.panel = .edit(entry.song.id) }
            Button("Mostrar en la biblioteca") { model.revealInLibrary(entry.song) }
        }
        .id(entry.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(index + 1). \(entry.song.name), \(entry.song.artistsJoined)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.mixer.select(entry.id) }
    }

    private func press() {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            model.mixer.select(entry.id, toggle: true)
        } else if flags.contains(.shift) {
            model.mixer.select(entry.id, extend: true)
        } else if selected {
            // Ya estaba seleccionada (quizá con otras): la selección se reduce a esta solo si no se arrastra.
            collapseOnRelease = true
        } else {
            model.mixer.select(entry.id)
        }
        let work = DispatchWorkItem { model.audio.preview.start(song: entry.song, source: "queue-\(entry.id)") }
        holdTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
}

/// Encabezado de columnas de la cola en el tema Moderno. Mismas medidas que las filas.
private struct QueueColumns: View {
    static let time: CGFloat = 56
    /// Hueco para los avisos de la fila (sin marcas, pre-escucha, artista repetido).
    static let icons: CGFloat = 60

    var body: some View {
        HStack(spacing: 10) {
            Text("#").frame(width: 40, alignment: .trailing)
            Color.clear.frame(width: 28, height: 1)
            Text("Canción").frame(maxWidth: .infinity, alignment: .leading)
            Text("Artista").frame(maxWidth: .infinity, alignment: .leading)
            Text("Duración").frame(width: Self.icons + 10 + Self.time, alignment: .trailing)
        }
        .font(.gl(.callout).weight(.medium)).foregroundStyle(Ink.fg.opacity(0.45))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Ink.card)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.cardLine).frame(height: 1) }
        .accessibilityHidden(true)
    }
}

/// Contenedor de un grupo de botones sobre el fondo oscuro: una sola pieza translúcida con borde.
private struct BarGroup: ViewModifier {
    var height: CGFloat = 34

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Ink.radius(9, modern: height / 2), style: .continuous)
        content
            .frame(height: height)
            .background(DarkButtonBackground(shape: shape))
            .clipShape(shape)
    }
}

/// Botón de la barra inferior de la cola: se aclara al pasar el cursor y al pulsar.
private struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .opacity(enabled ? 1 : 0.4)
                .background(Ink.fg.opacity(!enabled ? 0 : configuration.isPressed ? 0.22 : hovering ? 0.12 : 0))
                .onHover { hovering = $0 }
        }
    }
}
