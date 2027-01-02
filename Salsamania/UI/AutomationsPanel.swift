import SwiftUI

/// Automatizaciones: funciones que arman o deciden cosas por el usuario.
/// Cuatro grupos: Secuencias (antes «Sets»), Ambientes, Calendario y Con IA. La música continua y Autosesión se manejan desde la ventana principal.
struct AutomationsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var group = UserDefaults.standard.string(forKey: "automations.group") ?? "sets"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Automatizaciones") {
                ButtonGroup {
                    Button { group = "sets" } label: { TabLabel("Secuencias", selected: group == "sets") }
                    GroupDivider()
                    Button { group = "continuous" } label: { TabLabel("Ambientes", selected: group == "continuous") }
                    GroupDivider()
                    Button { group = "calendar" } label: { TabLabel("Calendario", selected: group == "calendar") }
                    GroupDivider()
                    Button { group = "research" } label: { TabLabel("Con IA", selected: group == "research") }
                }
            }
            // Con la ventana estrecha, el título se encoge en vez de partirse en dos líneas.
            .lineLimit(1).minimumScaleFactor(0.5)
            if group == "continuous" {
                ContinuousView(model: model)
            } else if group == "calendar" {
                CalendarView(model: model)
            } else if group == "research" {
                ResearchView(model: model)
            } else {
                SetBuilderView(model: model)
            }
        }
        .padding(20)
        // «Elegir fechas» desde la biblioteca o la cola abre directamente el calendario.
        .onAppear { if model.calendarSongs != nil { group = "calendar" } }
        .onChange(of: model.calendarSongs) { _, songs in if songs != nil { group = "calendar" } }
        .onChange(of: group) { _, value in UserDefaults.standard.set(value, forKey: "automations.group") }
    }
}

// MARK: - Ambientes

/// Editor de ambientes: elegir uno (el elegido es el que usan la música continua y la Autosesión), crear,
/// renombrar o eliminar, y definir las canciones por tanda de cada género.
private struct ContinuousView: View {
    let model: AppModel

    private var continuous: ContinuousPlay { model.continuous }

    var body: some View {
        let ambience = continuous.active
        let counts = Dictionary(model.library.songs.flatMap { $0.tags.map { ($0.id, 1) } }, uniquingKeysWith: +)
        let tags = model.library.assignableTags
        let weights = model.weights(of: ambience)
        let total = weights.values.reduce(0, +)
        VStack(alignment: .leading, spacing: 12) {
            Text("Un ambiente decide qué géneros suenan y cuántas canciones seguidas de cada uno. Lo usan la música continua y la Autosesión, que se activan desde la ventana principal.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Ambiente")
                    InputPicker(options: continuous.ambiences.map { ($0.id, $0.name) }, selection: Bindable(continuous).activeID)
                    HelpIcon(text: "El ambiente elegido aquí es el que está en uso. Si lo cambias a mitad de sesión, las siguientes tandas de la música continua ya salen del nuevo.")
                    Spacer()
                }
                HStack(spacing: 8) {
                    Button("Nuevo") { create(from: ambience, weights: weights) }
                        .helpTip("Crea un ambiente copiando las tandas de «\(ambience.name)» y lo deja elegido")
                    Button("Renombrar") { rename(ambience) }
                    Button("Eliminar") { remove(ambience) }.disabled(continuous.ambiences.count < 2)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.925)))

            HStack(spacing: 6) {
                Text("Canciones por tanda de cada género").font(.gl(.headline))
                HelpIcon(text: ambience.includesNewTags
                         ? "Cuántas canciones seguidas le tocan a cada género en el ambiente «\(ambience.name)». En cada vuelta suena una tanda de cada uno, en orden barajado, y vuelve a empezar. Con 0 no suena. En este ambiente las etiquetas nuevas entran con 1, y con 0 las excluidas en Ajustes."
                         : "Cuántas canciones seguidas le tocan a cada género en el ambiente «\(ambience.name)». En cada vuelta suena una tanda de cada uno, en orden barajado, y vuelve a empezar. Con 0 no suena. En este ambiente las etiquetas nuevas entran con 0.")
                Spacer()
            }
            HStack(spacing: 6) {
                Toggle("Modo exclusivo", isOn: Binding(get: { ambience.exclusive },
                                                                          set: { continuous.setExclusive($0, in: ambience.id) }))
                    .toggleStyle(CheckToggleStyle())
                HelpIcon(text: "Modo exclusivo: una canción solo entra si todas sus etiquetas suenan en este ambiente. Por ejemplo, si «salsa» tiene canciones por tanda y «salsa romántica» está en 0, no sonarán las que tengan las dos. Sin él, basta con que tenga una de las etiquetas del ambiente.")
                Spacer()
            }
            let excludedCount = model.library.songs.filter { ambience.excludes($0.id) }.count
            if excludedCount > 0 {
                HStack(spacing: 6) {
                    Text(excludedCount == 1 ? "1 canción excluida de este ambiente" : "\(excludedCount) canciones excluidas de este ambiente")
                        .foregroundStyle(.secondary)
                    HelpIcon(text: "Se excluyen desde la Info de cada canción, en «No sonar en estos ambientes».")
                    Button("Volver a incluirlas") { includeAll(ambience) }
                    Spacer()
                }
            }
            if tags.isEmpty {
                Text("Todavía no hay etiquetas.").foregroundStyle(.secondary)
            } else if total == 0 {
                Text("Todos los géneros están en 0: este ambiente no tiene de dónde elegir.").foregroundStyle(Ink.warning)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(tags) { tag in
                        row(tag, weight: weights[tag.id] ?? 0, songs: counts[tag.id] ?? 0, total: total, ambience: ambience)
                    }
                }
            }
        }
    }

    private func row(_ tag: Tag, weight: Int, songs: Int, total: Int, ambience: Ambience) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(tag.name).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(weight == 0 ? 0.5 : 0.12))
                Text(songs == 1 ? "1 canción" : "\(songs) canciones").font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            // Parte de la música que le toca a este género en cada vuelta.
            Text(weight == 0 ? "No suena" : "\(Int((Double(weight) / Double(max(1, total)) * 100).rounded())) %")
                .font(.gl(.callout)).monospacedDigit().foregroundStyle(Ink.gray(0.5))
            ButtonGroup {
                Button { continuous.setWeight(weight - 1, for: tag.id, in: ambience.id) } label: { GroupLabel("−") }
                    .disabled(weight <= 0).accessibilityLabel("Una canción menos por tanda de \(tag.name)")
                GroupDivider()
                Text("\(weight)").font(.gl(.body).weight(.medium)).monospacedDigit().foregroundStyle(Ink.gray(0.12)).frame(width: 40)
                GroupDivider()
                Button { continuous.setWeight(weight + 1, for: tag.id, in: ambience.id) } label: { GroupLabel("+") }
                    .disabled(weight >= Ambience.maxWeight).accessibilityLabel("Una canción más por tanda de \(tag.name)")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private func create(from ambience: Ambience, weights: [Int64: Int]) {
        model.prompt(title: "Nuevo ambiente", message: "Empieza con las tandas de «\(ambience.name)»; después las ajustas.",
                     placeholder: "Nombre", initial: "", confirm: "Crear") { name in
            guard !name.trimmed.isEmpty else { return }
            continuous.activeID = continuous.duplicate(ambience.id, name: name, fixed: weights)
        }
    }

    private func rename(_ ambience: Ambience) {
        model.prompt(title: "Renombrar ambiente", placeholder: "Nombre", initial: ambience.name, confirm: "Renombrar") { name in
            continuous.rename(ambience.id, to: name)
        }
    }

    private func includeAll(_ ambience: Ambience) {
        model.confirm(title: "¿Volver a incluir las canciones excluidas de «\(ambience.name)»?",
                      message: "El ambiente podrá elegirlas otra vez.", confirm: "Volver a incluirlas") {
            continuous.clearExcluded(in: ambience.id)
        }
    }

    private func remove(_ ambience: Ambience) {
        model.confirm(title: "¿Eliminar el ambiente «\(ambience.name)»?", message: "Se pierden sus tandas. No se puede deshacer.",
                      confirm: "Eliminar", destructive: true) {
            continuous.remove(ambience.id)
        }
    }
}

// MARK: - Secuencias

private struct SetBuilderView: View {
    let model: AppModel
    @State private var blocks: [SetBuilder.Block] = []
    @State private var options = SetBuilder.Options()
    @State private var loaded = false

    private var tags: [Tag] { model.library.assignableTags }
    /// Con archivo y dentro de sus fechas del calendario.
    private var available: [Song] { model.library.songs.filter { !model.library.missingFiles.contains($0.id) && model.calendar.allows($0.id) } }
    private var byCount: Bool { options.measure == .songs }
    private var totalText: String {
        if byCount {
            let count = blocks.reduce(0) { $0 + $1.songs }
            return count == 1 ? "1 canción" : "\(count) canciones"
        }
        return SetBuilder.describe(seconds: Double(blocks.reduce(0) { $0 + $1.minutes }) * 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Una secuencia es una lista que armas tú por bloques, en el orden que elijas y con final. La app elige canciones para cada bloque, sin repetir ninguna. Para música automática sin fin, usa un ambiente.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text("Medir los bloques por")
                Picker("Medir los bloques por", selection: $options.measure) {
                    Text("Cantidad de canciones").tag(SetBuilder.Measure.songs)
                    Text("Tiempo").tag(SetBuilder.Measure.minutes)
                }
                .pickerStyle(.segmented).fixedSize().labelsHidden()
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in row(index: index, block: block) }
                    HStack {
                        Button("Añadir bloque") { addBlock() }.disabled(tags.isEmpty)
                        Spacer()
                        Text("\(options.repeatBlocks ? "Total por vuelta" : "Total"): \(totalText)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Repetir", isOn: $options.repeatBlocks)
                            .helpTip("Repite la secuencia de bloques hasta que a uno le falten canciones")
                        Toggle("Evitar el mismo artista dos veces seguidas", isOn: $options.avoidArtistRepeat)
                        Toggle("Preferir las menos reproducidas", isOn: $options.leastPlayedFirst)
                        Toggle("Ordenar cada bloque de menor a mayor tempo", isOn: $options.sortByTempo)
                    }
                    .toggleStyle(CheckToggleStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.925)))
                    .padding(.top, 6)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Nueva sesión") { startSession() }.disabled(blocks.isEmpty)
                    .helpTip("Arma la secuencia y empieza de cero con ella: corta la música, vacía los decks y la cola y reinicia el resumen de la sesión. Pide confirmación.")
                Button("Agregar al final de la cola") { generate(replace: false) }.disabled(blocks.isEmpty)
                Button("Reemplazar la cola") { generate(replace: true) }
                    .buttonStyle(PanelButtonStyle(primary: true)).disabled(blocks.isEmpty)
            }
        }
        .onAppear(perform: restore)
        .onChange(of: blocks) { _, _ in persist() }
        .onChange(of: options) { _, _ in persist() }
    }

    private func row(index: Int, block: SetBuilder.Block) -> some View {
        let pool = SetBuilder.candidates(available, tagID: block.tagID, excluding: [])
        let poolSeconds = pool.reduce(0.0) { $0 + SetBuilder.playSeconds($1) }
        let short = byCount ? pool.count < block.songs : poolSeconds < Double(block.minutes) * 60
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(index + 1)").font(.gl(.body).weight(.bold)).foregroundStyle(Ink.onAccent)
                    .frame(width: 24, height: 24).background(Circle().fill(.tint))
                InputPicker(options: tags.map { ($0.id, $0.name) }, selection: Binding(
                    get: { block.tagID }, set: { value in update(block.id) { $0.tagID = value } }))
                Spacer(minLength: 4)
                ButtonGroup {
                    Button {
                        update(block.id) { if byCount { $0.songs = max(1, $0.songs - 1) } else { $0.minutes = max(5, $0.minutes - 5) } }
                    } label: { GroupLabel("−") }
                        .accessibilityLabel(byCount ? "Una canción menos" : "Cinco minutos menos")
                    GroupDivider()
                    Text(byCount ? (block.songs == 1 ? "1 canción" : "\(block.songs) canciones") : "\(block.minutes) min")
                        .font(.gl(.body).weight(.medium)).monospacedDigit().foregroundStyle(Ink.gray(0.12))
                        .frame(width: byCount ? 104 : 70)
                    GroupDivider()
                    Button {
                        update(block.id) { if byCount { $0.songs = min(100, $0.songs + 1) } else { $0.minutes = min(240, $0.minutes + 5) } }
                    } label: { GroupLabel("+") }
                        .accessibilityLabel(byCount ? "Una canción más" : "Cinco minutos más")
                }
                Button { blocks.removeAll { $0.id == block.id } } label: {
                    Image(systemName: "trash").foregroundStyle(Color(hex: 0xb91c1c)).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).tip("Quitar bloque").accessibilityLabel("Quitar bloque \(index + 1)")
            }
            Text(short
                 ? "Solo hay \(pool.count == 1 ? "1 canción" : "\(pool.count) canciones") (\(SetBuilder.describe(seconds: poolSeconds))) con esta etiqueta: el bloque quedará más corto."
                 : "\(pool.count) canciones disponibles (\(SetBuilder.describe(seconds: poolSeconds)))")
                .foregroundStyle(short ? Ink.warning : Ink.gray(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
    }

    private func update(_ id: UUID, _ change: (inout SetBuilder.Block) -> Void) {
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        change(&blocks[index])
    }

    private func addBlock() {
        // Propone la primera etiqueta que aún no esté en ningún bloque.
        let used = Set(blocks.map(\.tagID))
        guard let tag = tags.first(where: { !used.contains($0.id) }) ?? tags.first else { return }
        blocks.append(.init(tagID: tag.id, minutes: 30))
    }

    /// Arma la secuencia sin excluir nada (los decks y la cola se van a vaciar) y lo entrega a una sesión nueva.
    private func startSession() {
        let songs = SetBuilder.build(songs: available.shuffled(), blocks: blocks, options: options).flatMap { $0 }
        guard !songs.isEmpty else {
            model.showToast("No hay canciones disponibles para esos bloques", error: true)
            return
        }
        model.newSession(with: songs)
    }

    private func generate(replace: Bool) {
        // No se repite lo que ya está en los decks ni, al agregar, lo que ya está en la cola.
        var excluded = Set(model.audio.decks.compactMap { $0.song?.id })
        if !replace { excluded.formUnion(model.mixer.queue.map(\.song.id)) }
        let groups = SetBuilder.build(songs: available.shuffled(), blocks: blocks, options: options, excluding: excluded)
        let songs = groups.flatMap { $0 }
        guard !songs.isEmpty else {
            model.showToast("No hay canciones disponibles para esos bloques", error: true)
            return
        }
        if replace { model.mixer.replaceQueue(with: songs) } else { model.mixer.add(songs, mode: .append) }
        let seconds = songs.reduce(0.0) { $0 + SetBuilder.playSeconds($1) }
        model.showToast("Secuencia armada: \(songs.count) canciones, \(SetBuilder.describe(seconds: seconds))")
        model.panel = nil
    }

    // MARK: Persistencia

    private func restore() {
        guard !loaded else { return }
        loaded = true
        let defaults = UserDefaults.standard
        let valid = Set(tags.map(\.id))
        if let saved = defaults.array(forKey: "setBuilder.blocks") as? [[Int]] {
            // Los bloques guardados antes de existir la medida por canciones traen solo etiqueta y minutos.
            blocks = saved.compactMap { item in
                guard item.count >= 2, valid.contains(Int64(item[0])) else { return nil }
                return .init(tagID: Int64(item[0]), minutes: item[1], songs: item.count > 2 ? max(1, item[2]) : 5)
            }
        }
        if let saved = defaults.array(forKey: "setBuilder.options") as? [Bool], saved.count == 3 {
            options = .init(avoidArtistRepeat: saved[0], leastPlayedFirst: saved[1], sortByTempo: saved[2])
        }
        // Por cantidad de canciones salvo que se haya elegido medir por tiempo.
        options.measure = defaults.string(forKey: "setBuilder.measure") == "minutes" ? .minutes : .songs
        options.repeatBlocks = defaults.bool(forKey: "setBuilder.repeat")
    }

    private func persist() {
        guard loaded else { return }
        let defaults = UserDefaults.standard
        defaults.set(blocks.map { [Int($0.tagID), $0.minutes, $0.songs] }, forKey: "setBuilder.blocks")
        defaults.set(options.measure == .minutes ? "minutes" : "songs", forKey: "setBuilder.measure")
        defaults.set(options.repeatBlocks, forKey: "setBuilder.repeat")
        defaults.set([options.avoidArtistRepeat, options.leastPlayedFirst, options.sortByTempo], forKey: "setBuilder.options")
    }
}
