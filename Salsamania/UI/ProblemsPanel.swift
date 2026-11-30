import SwiftUI
import UniformTypeIdentifiers

/// Solución de problemas: canciones cuyo archivo de audio no existe, canciones sin ninguna etiqueta
/// y títulos que no siguen el estilo de mayúsculas.
struct ProblemsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var links: [Int64: String] = [:]
    @State private var busy: Set<Int64> = []

    private var missing: [Song] {
        model.library.songs.filter { model.library.missingFiles.contains($0.id) }
    }

    var body: some View {
        let songs = missing
        let untagged = model.library.untagged
        let titles = model.titleStyle.issues
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Solución de problemas") {
                Button("Comprobar de nuevo") { model.library.checkFiles() }
            }
            if songs.isEmpty && untagged.isEmpty && titles.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                    Text("Todo está en orden").font(.gl(.title3).weight(.semibold))
                    Text("Todas las canciones tienen su archivo de audio, al menos una etiqueta y el título bien escrito.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !songs.isEmpty {
                            Text(songs.count == 1 ? "1 canción no tiene su archivo de audio" : "\(songs.count) canciones no tienen su archivo de audio")
                                .font(.gl(.title3).weight(.semibold))
                            Text("Siguen en la biblioteca, pero no se pueden reproducir. Para cada una puedes volver a descargar el audio desde un enlace de YouTube, elegir un archivo que tengas en el equipo, o quitarla de la biblioteca.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            ForEach(songs) { song in card(song) }
                        }
                        if !untagged.isEmpty {
                            untaggedSection(untagged).padding(.top, songs.isEmpty ? 0 : 12)
                        }
                        if !titles.isEmpty {
                            titlesSection(titles).padding(.top, songs.isEmpty && untagged.isEmpty ? 0 : 12)
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .padding(20)
        .onAppear { for song in missing where song.ytid.count == 11 && links[song.id] == nil { links[song.id] = song.youtubeURL?.absoluteString ?? "" } }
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
