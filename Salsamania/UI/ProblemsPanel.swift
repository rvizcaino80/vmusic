import SwiftUI
import UniformTypeIdentifiers

/// Solución de problemas: canciones cuyo archivo de audio no existe, canciones repetidas,
/// canciones que vienen de Apple Music, canciones sin ninguna etiqueta y títulos que no siguen el estilo de mayúsculas.
struct ProblemsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var links: [Int64: String] = [:]
    @State private var busy: Set<Int64> = []
    /// El apartado de nombres propios está desplegado.
    @State private var showNames = false
    @State private var newName = ""

    private var missing: [Song] {
        model.library.songs.filter { model.library.missingFiles.contains($0.id) }
    }

    var body: some View {
        let songs = missing
        let untagged = model.library.untagged
        let titles = model.titleStyle.issues
        let apple = model.library.appleMusic
        let repeated = model.duplicateGroups
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Solución de problemas") {
                Button("Comprobar de nuevo") {
                    model.library.checkFiles()
                    model.duplicates.refresh(songs: model.library.songs)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                        if songs.isEmpty && apple.isEmpty && repeated.isEmpty && untagged.isEmpty && titles.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                                Text("Todo está en orden").font(.gl(.title3).weight(.semibold))
                                Text("Todas las canciones tienen su archivo de audio de YouTube Music, al menos una etiqueta y el título bien escrito, y no hay repetidas.")
                                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                        }
                        if !songs.isEmpty {
                            Text(songs.count == 1 ? "1 canción no tiene su archivo de audio" : "\(songs.count) canciones no tienen su archivo de audio")
                                .font(.gl(.title3).weight(.semibold))
                            Text("Siguen en la biblioteca, pero no se pueden reproducir. Para cada una puedes volver a descargar el audio desde un enlace de YouTube, elegir un archivo que tengas en el equipo, o quitarla de la biblioteca.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            ForEach(songs) { song in card(song) }
                        }
                        if !repeated.isEmpty {
                            repeatedSection(repeated).padding(.top, songs.isEmpty ? 0 : 12)
                        }
                        if !apple.isEmpty {
                            appleSection(apple).padding(.top, songs.isEmpty && repeated.isEmpty ? 0 : 12)
                        }
                        if !untagged.isEmpty {
                            untaggedSection(untagged).padding(.top, songs.isEmpty && apple.isEmpty && repeated.isEmpty ? 0 : 12)
                        }
                        if !titles.isEmpty {
                            titlesSection(titles).padding(.top, songs.isEmpty && apple.isEmpty && repeated.isEmpty && untagged.isEmpty ? 0 : 12)
                        }
                        // Siempre disponible, aunque no queden títulos por corregir.
                        namesSection.padding(.top, 12)
                }
                .padding(.bottom, 8)
            }
        }
        .padding(20)
        .onAppear { for song in missing where song.ytid.count == 11 && links[song.id] == nil { links[song.id] = song.youtubeURL?.absoluteString ?? "" } }
    }

    // MARK: - Apple Music

    @ViewBuilder private func appleSection(_ songs: [Song]) -> some View {
        let replacer = model.appleMusic
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let ready = replacer.confidentIDs
        let pending = replacer.pendingCount
        HStack(alignment: .firstTextBaseline) {
            Text(songs.count == 1 ? "1 canción viene de Apple Music" : "\(songs.count) canciones vienen de Apple Music")
                .font(.gl(.title3).weight(.semibold))
            Spacer()
            if replacer.searching {
                Button("Detener búsqueda") { replacer.stopSearch() }
            } else if pending > 0 {
                Button(pending == songs.count ? "Buscar todas en YouTube Music" : "Buscar las \(pending) restantes") { replacer.startSearch() }
                    .helpTip("Busca cada canción en YouTube Music en segundo plano, de tres en tres. Puedes cerrar el panel y seguir usando la app.")
            }
            if replacer.busyCount > 0 {
                Button("Cancelar cola") { replacer.cancelQueued() }
            }
            if !ready.isEmpty {
                Button(ready.count == 1 ? "Reemplazar 1 encontrada" : "Reemplazar \(ready.count) encontradas") {
                    model.confirm(title: "¿Reemplazar \(ready.count) canciones?",
                                  message: "Se descarga la versión de YouTube Music de las que coinciden en título y artista. Conservan nombre, artistas, etiquetas, reproducciones, playlists y portada. El audio anterior va a la Papelera.",
                                  confirm: "Reemplazar") { replacer.replace(ready) }
                }
                .buttonStyle(PanelButtonStyle(primary: true))
            }
        }
        Text("Se descargaron de Apple Music con la versión anterior de la app. Busca su versión en YouTube Music y reemplázala: la canción conserva toda su información y solo cambia el audio. Revisa las dudosas antes: puedes escucharlas, pegar otro enlace o volver a buscar.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        LazyVStack(spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                appleRow(song, replacer: replacer)
                if index < songs.count - 1 { Rectangle().fill(Ink.gray(0.88)).frame(height: 1) }
            }
        }
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.80), lineWidth: 1))
        .onAppear { replacer.prepare(songs) }
        .onChange(of: songs.map(\.id)) { _, _ in replacer.prepare(songs) }
    }

    private func appleRow(_ song: Song, replacer: AppleMusicReplacer) -> some View {
        let status = replacer.status(song.id)
        let found = AppleMusicReplacer.candidate(status)
        let busy: Bool = { if case .queued = status { return true }; if case .replacing = status { return true }; return status == .searching }()
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(song.name).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                Text(song.artistsJoined.isEmpty ? "Sin artista" : song.artistsJoined).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            appleStatus(status).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if let found {
                    ListenButton(videoID: found.id, title: found.title, model: model)
                }
                if !busy {
                    Button("Enlace") { askAppleLink(song, replacer: replacer) }
                        .tip("Pegar el enlace del vídeo correcto de YouTube Music o YouTube")
                    Button { replacer.retry(song) } label: { Image(systemName: "arrow.clockwise") }
                        .tip("Buscar de nuevo en YouTube Music").accessibilityLabel("Buscar de nuevo \(song.name)")
                }
                if found != nil, !busy {
                    Button("Reemplazar") { replacer.replace([song.id]) }
                        .tip("Descarga esta versión de YouTube Music y la usa como audio de la canción")
                }
            }
            .frame(width: 290, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    @ViewBuilder private func appleStatus(_ status: AppleMusicReplacer.Status) -> some View {
        switch status {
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
            Text("Sin resultado: pega un enlace").foregroundStyle(Ink.warning)
        case .failed(let message):
            Text("Falló la búsqueda: \(message)").foregroundStyle(.red).lineLimit(1).help(message)
        case .queued:
            Text("En cola…").foregroundStyle(Ink.gray(0.5))
        case .replacing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Descargando…").foregroundStyle(Ink.gray(0.5))
            }
        case .replaceFailed(_, let message):
            Text("No se pudo reemplazar: \(message)").foregroundStyle(.red).lineLimit(2).help(message)
        }
    }

    private func askAppleLink(_ song: Song, replacer: AppleMusicReplacer) {
        model.prompt(title: "Enlace de «\(song.name)»", message: "Pega el enlace del vídeo correcto de YouTube Music o YouTube.",
                     placeholder: "https://music.youtube.com/watch?v=…", initial: "", confirm: "Usar este") { text in
            guard let id = Metadata.videoID(from: text) else {
                model.showToast("Ese enlace no es de un vídeo de YouTube", error: true)
                return
            }
            replacer.setVideo(id, for: song)
        }
    }

    // MARK: - Repetidas

    @ViewBuilder private func repeatedSection(_ groups: [[Song]]) -> some View {
        Text(groups.count == 1 ? "1 canción parece repetida" : "\(groups.count) canciones parecen repetidas")
            .font(.gl(.title3).weight(.semibold))
        Text("Coinciden en título y artista. Escúchalas y elige cuál conservar: las demás se quitan de la biblioteca. Si son versiones distintas, márcalas y no volverán a salir.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        ForEach(groups, id: \.first?.id) { group in repeatedCard(group) }
    }

    private func repeatedCard(_ group: [Song]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(group) { song in
                let missing = model.library.missingFiles.contains(song.id)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.name).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                        Text(song.artistsJoined.isEmpty ? "Sin artista" : song.artistsJoined).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                        Text(repeatedDetails(song)).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if missing {
                        Text("Sin archivo de audio").foregroundStyle(Ink.warning)
                    } else {
                        PreviewCell(song: song, model: model)
                        Button("Conservar esta") { confirmKeep(song, in: group) }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Rectangle().fill(Ink.gray(0.88)).frame(height: 1)
            }
            HStack {
                Spacer()
                Button("No son la misma") { model.duplicates.ignore(group.map(\.id), songs: model.library.songs) }
                    .tip("Conserva todas y no vuelve a proponerlas como repetidas")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.80), lineWidth: 1))
    }

    /// «05:04 · 3 reproducciones · Salsa, Clásicos»
    private func repeatedDetails(_ song: Song) -> String {
        let tags = song.tags.filter { $0.id != Tag.recentID }.map(\.name).joined(separator: ", ")
        return [song.durationText, song.playCount == 1 ? "1 reproducción" : "\(song.playCount) reproducciones", tags.isEmpty ? "sin etiquetas" : tags]
            .joined(separator: " · ")
    }

    private func confirmKeep(_ song: Song, in group: [Song]) {
        let others = group.filter { $0.id != song.id }
        let list = others.map { "«\($0.name)» (\($0.artistsJoined.isEmpty ? "sin artista" : $0.artistsJoined), \($0.durationText))" }.joined(separator: ", ")
        model.confirm(title: "¿Conservar «\(song.name)» de \(song.artistsJoined.isEmpty ? "artista desconocido" : song.artistsJoined)?",
                      message: "Se quita de la biblioteca: \(list). Su audio va a la Papelera, y sus playlists, etiquetas y reproducciones pasan a la que conservas.",
                      confirm: others.count == 1 ? "Eliminar la otra" : "Eliminar las otras \(others.count)", destructive: true) {
            model.keepSong(song, removing: others)
        }
    }

    // MARK: - Sin etiquetas

    @ViewBuilder private func untaggedSection(_ songs: [Song]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .firstTextBaseline) {
            Text(songs.count == 1 ? "1 canción no tiene etiquetas" : "\(songs.count) canciones no tienen etiquetas")
                .font(.gl(.title3).weight(.semibold))
            Spacer()
            if songs.count > 1 {
                Button("Etiquetar todas") { model.panel = .batch(songs.map(\.id)) }
                    .helpTip("Abre la edición en lote para poner las mismas etiquetas a todas estas canciones")
            }
        }
        Text("Sin etiqueta quedan perdidas: no aparecen al filtrar la biblioteca por etiquetas y no las eligen las secuencias, la Autosesión ni la música continua.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        VStack(spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.name).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                        Text(song.artistsJoined.isEmpty ? "Sin artista" : song.artistsJoined).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Etiquetar") { model.panel = .edit(song.id) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                if index < songs.count - 1 { Rectangle().fill(Ink.gray(0.88)).frame(height: 1) }
            }
        }
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.80), lineWidth: 1))
    }

    // MARK: - Títulos

    /// Palabra de un título que se puede marcar o desmarcar como nombre propio.
    private struct Word: Identifiable {
        enum Kind {
            /// Pierde la mayúscula con la corrección. `previous` es la palabra que la precede.
            case lowered(previous: String)
            /// Conserva la mayúscula por ser nombre propio en cualquier título.
            case proper
            /// Conserva la mayúscula solo por ir junto a `previous`.
            case phrase(previous: String)
        }

        let id: Int
        let text: String
        let kind: Kind
    }

    private func words(_ issue: TitleStyle.Issue) -> [Word] {
        let before = issue.current.split(separator: " ").map(String.init), after = issue.proposed.split(separator: " ").map(String.init)
        guard before.count == after.count else { return [] }
        var result: [Word] = []
        for (index, word) in after.enumerated() where index > 0 {
            let middle = String(TitleCase.core(word))
            guard middle.contains(where: \.isLetter) else { continue }
            let previous = String(TitleCase.core(after[index - 1]))
            if model.titleStyle.hasPhrase(previous, word) {
                result.append(Word(id: index, text: middle, kind: .phrase(previous: previous)))
            } else if model.titleStyle.isProper(word) {
                result.append(Word(id: index, text: middle, kind: .proper))
            } else if before[index] != word, middle == middle.lowercased() {
                result.append(Word(id: index, text: String(TitleCase.core(before[index])), kind: .lowered(previous: String(TitleCase.core(before[index - 1])))))
            }
        }
        return result
    }

    @ViewBuilder private func titlesSection(_ issues: [TitleStyle.Issue]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .firstTextBaseline) {
            Text(issues.count == 1 ? "1 título con las mayúsculas por corregir" : "\(issues.count) títulos con las mayúsculas por corregir")
                .font(.gl(.title3).weight(.semibold))
            Spacer()
            Button("Corregir todos") {
                model.confirm(title: "¿Corregir \(issues.count) títulos?", message: "Cada título queda como se ve en la lista. Revisa antes que los nombres propios estén marcados.",
                              confirm: "Corregir todos") { model.fixTitles() }
            }
            .buttonStyle(PanelButtonStyle(primary: true))
        }
        Text("Los títulos llevan mayúscula solo al principio, salvo los nombres propios. Si una palabra es un nombre propio, márcala: la app lo recuerda para todos los títulos y para las próximas descargas. Si solo lo es junto a otra palabra («Pablo Pueblo», pero «Calma pueblo»), elige esa opción en su menú. Los que ya tienes bien escritos le sirven de ejemplo.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        LazyVStack(spacing: 0) {
            ForEach(Array(issues.enumerated()), id: \.element.id) { index, issue in
                let parts = words(issue)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(issue.proposed).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                        Text("Ahora: \(issue.current)").font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                        if !parts.isEmpty {
                            FlowLayout(spacing: 6) {
                                ForEach(parts) { word in chip(word) }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Dejar así") { model.titleStyle.ignore(issue, songs: model.library.songs) }
                        .tip("Conserva este título tal como está y no vuelve a proponerlo")
                    Button("Corregir") { model.fixTitles([issue.id]) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                if index < issues.count - 1 { Rectangle().fill(Ink.gray(0.88)).frame(height: 1) }
            }
        }
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.80), lineWidth: 1))
    }

    private func chipLabel(_ text: String, marked: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: marked ? "checkmark" : "plus").font(.system(size: 9, weight: .bold))
            Text(text).lineLimit(1)
        }
        .font(.gl(.callout).weight(.medium))
        .foregroundStyle(marked ? Ink.onAccent : Ink.gray(0.25))
        .padding(.horizontal, 9).frame(height: 24)
        .background(Capsule().fill(marked ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(0.94))))
        .overlay(Capsule().strokeBorder(marked ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Ink.gray(0.82)), lineWidth: 1))
        .contentShape(Capsule())
    }

    /// Pastilla de una palabra. Sin marcar, abre un menú para elegir si es nombre propio siempre o solo
    /// junto a la palabra anterior; marcada, un clic la desmarca.
    @ViewBuilder private func chip(_ word: Word) -> some View {
        let style = model.titleStyle
        let songs = model.library.songs
        switch word.kind {
        case .lowered(let previous):
            Menu {
                Button("«\(word.text)» es nombre propio siempre") { style.setProper(word.text, true, songs: songs) }
                Button("Solo en «\(previous) \(word.text)»") { style.setPhrase(previous, word.text, true, songs: songs) }
            } label: {
                chipLabel(word.text, marked: false)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .tip("Marcar «\(word.text)» como nombre propio: siempre, o solo cuando va junto a «\(previous)»")
            .accessibilityLabel("Marcar \(word.text) como nombre propio")
        case .proper:
            Button { style.setProper(word.text, false, songs: songs) } label: { chipLabel(word.text, marked: true) }
                .buttonStyle(.plain)
                .tip("«\(word.text)» se trata como nombre propio en todos los títulos. Clic para dejar de hacerlo.")
                .accessibilityLabel("\(word.text), nombre propio")
        case .phrase(let previous):
            Button { style.setPhrase(previous, word.text, false, songs: songs) } label: { chipLabel("\(previous) \(word.text)", marked: true) }
                .buttonStyle(.plain)
                .tip("«\(word.text)» lleva mayúscula solo junto a «\(previous)». Clic para dejar de hacerlo.")
                .accessibilityLabel("\(previous) \(word.text), nombre propio")
        }
    }

    // MARK: - Nombres propios

    /// Lista de lo que la app trata como nombre propio en los títulos, para verlo y cambiarlo sin
    /// depender de que haya un título por corregir que lo use.
    @ViewBuilder private var namesSection: some View {
        let style = model.titleStyle
        let songs = model.library.songs
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let total = style.manualWords.count + style.phrases.count + style.learnedWords.count
        VStack(alignment: .leading, spacing: 12) {
            Button { showNames.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: showNames ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Ink.gray(0.5))
                    Text("Nombres propios en los títulos").font(.gl(.title3).weight(.semibold)).foregroundStyle(Ink.gray(0.12))
                    Text("\(total)").foregroundStyle(Ink.gray(0.5)).monospacedDigit()
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Nombres propios en los títulos, \(total)")
            .accessibilityValue(showNames ? "Desplegado" : "Plegado")
            if showNames {
                Text("Estas palabras conservan la mayúscula en los títulos, al corregirlos y al descargar canciones nuevas. Clic en una para quitarla.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    InputField(placeholder: "Añadir: una palabra, o dos para un nombre compuesto", text: $newName, onSubmit: addName)
                    Button("Añadir", action: addName).disabled(newName.trimmed.isEmpty)
                    HelpIcon(text: "Una palabra («Kalalú») lleva mayúscula en cualquier título. Dos palabras («Pablo Pueblo») la llevan solo cuando van juntas, para apellidos que también son palabras corrientes.")
                }
                nameGroup("Marcados por ti", style.manualWords, empty: "Todavía no has marcado ninguno.") { style.setProper($0, false, songs: songs) }
                nameGroup("De dos palabras", style.phrases, empty: "Ninguno.") { style.removePhrase($0, songs: songs) }
                nameGroup("Aprendidos de tu biblioteca", style.learnedWords,
                          empty: "Ninguno. La app los deduce de los títulos que ya están bien escritos.",
                          help: "Palabras que aparecen con mayúscula en mitad de títulos que ya siguen el estilo. Si una no es nombre propio, quítala: pasa a «Nunca nombre propio».") {
                    style.setProper($0, false, songs: songs)
                }
                if !style.commonWords.isEmpty {
                    nameGroup("Nunca nombre propio", style.commonWords, empty: "",
                              help: "Palabras que rechazaste como nombre propio. Si quitas una de aquí, vuelve a decidir la app según tu biblioteca.") {
                        style.forgetCommon($0, songs: songs)
                    }
                }
                if !style.ignored.isEmpty {
                    Text("Títulos que dejaste así · \(style.ignored.count)").font(.gl(.callout).weight(.semibold)).foregroundStyle(Ink.gray(0.45))
                    VStack(spacing: 0) {
                        let entries = style.ignored.sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }
                        ForEach(Array(entries.enumerated()), id: \.element.key) { index, entry in
                            HStack(spacing: 10) {
                                Text(entry.value).foregroundStyle(Ink.gray(0.12)).lineLimit(1)
                                Spacer(minLength: 8)
                                Button("Volver a revisar") { style.unignore(entry.key, songs: songs) }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            if index < entries.count - 1 { Rectangle().fill(Ink.gray(0.88)).frame(height: 1) }
                        }
                    }
                    .background(shape.fill(Ink.gray(1)))
                    .overlay(shape.strokeBorder(Ink.gray(0.80), lineWidth: 1))
                }
            }
        }
    }

    @ViewBuilder private func nameGroup(_ title: String, _ words: [String], empty: String, help: String? = nil, remove: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(title) · \(words.count)").font(.gl(.callout).weight(.semibold)).foregroundStyle(Ink.gray(0.45)).monospacedDigit()
                if let help { HelpIcon(text: help) }
            }
            if words.isEmpty {
                Text(empty).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(words, id: \.self) { word in
                        Button { remove(word) } label: {
                            HStack(spacing: 5) {
                                Text(word).lineLimit(1)
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.gray(0.5))
                            }
                            .font(.gl(.callout).weight(.medium))
                            .foregroundStyle(Ink.gray(0.2))
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(Capsule().fill(Ink.gray(0.94)))
                            .overlay(Capsule().strokeBorder(Ink.gray(0.82), lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Quitar \(word)")
                    }
                }
            }
        }
    }

    private func addName() {
        guard !newName.trimmed.isEmpty else { return }
        if model.titleStyle.add(newName, songs: model.library.songs) {
            newName = ""
        } else {
            model.showToast("Escribe una palabra, o dos para un nombre compuesto", error: true)
        }
    }

    // MARK: - Sin archivo

    private func link(_ song: Song) -> Binding<String> {
        Binding(get: { links[song.id] ?? "" }, set: { links[song.id] = $0 })
    }

    private func card(_ song: Song) -> some View {
        let working = busy.contains(song.id)
        let videoID = Metadata.videoID(from: links[song.id] ?? "")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.name).font(.gl(.title3).weight(.semibold))
                    Text(song.artistsJoined.isEmpty ? "Sin artista" : song.artistsJoined).foregroundStyle(.secondary)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
            }
            Text("Falta: \(song.folder)/\(song.ytid).mp3").foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 8) {
                InputField(placeholder: "Enlace de YouTube Music o YouTube", text: link(song))
                Button("Descargar") { download(song, videoID: videoID) }
                    .disabled(videoID == nil || working)
                    .tip("Descarga el audio de ese enlace y lo guarda como el archivo de esta canción")
            }
            HStack(spacing: 8) {
                Button("Elegir archivo") { pick(song) }.disabled(working)
                    .tip("Usa un archivo de audio que tengas en el equipo")
                Button("Buscar en YouTube Music") { search(song) }
                    .tip("Abre la búsqueda en el navegador para copiar el enlace")
                Spacer()
                Button("Quitar de la biblioteca", role: .destructive) {
                    model.confirm(title: "¿Quitar «\(song.name)» de la biblioteca?",
                                  message: "Se pierde su información (artistas, etiquetas, marcas y reproducciones). No se puede deshacer.",
                                  confirm: "Quitar de la biblioteca", destructive: true) {
                        model.deleteSong(song)
                        model.library.checkFiles()
                    }
                }.disabled(working)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(1)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.gray(0.80), lineWidth: 1))
    }

    private func run(_ song: Song, _ work: @escaping () async throws -> Void) {
        busy.insert(song.id)
        Task { @MainActor in
            do {
                try await work()
                model.showToast("\"\(song.name)\" vuelve a tener su audio")
            } catch {
                model.report(error)
            }
            busy.remove(song.id)
        }
    }

    private func download(_ song: Song, videoID: String?) {
        guard let videoID else { return }
        run(song) { try await model.downloads.restoreAudio(for: song, fromVideo: videoID) }
    }

    private func pick(_ song: Song) {
        let panel = NSOpenPanel()
        panel.title = "Elegir el audio de \"\(song.name)\""
        panel.allowedContentTypes = [.mp3, .mpeg4Audio, .wav, .aiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run(song) { try await model.downloads.restoreAudio(for: song, fromFile: url) }
    }

    private func search(_ song: Song) {
        var components = URLComponents(string: "https://music.youtube.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: "\(song.name) \(song.artistNames)")]
        if let url = components?.url { NSWorkspace.shared.open(url) }
    }
}
