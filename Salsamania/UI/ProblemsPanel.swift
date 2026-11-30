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

    /// Palabras de un título que cambian con la corrección y las que se conservan por ser nombre propio.
    private func words(_ issue: TitleStyle.Issue) -> (lowered: [String], kept: [String]) {
        let before = issue.current.split(separator: " ").map(String.init), after = issue.proposed.split(separator: " ").map(String.init)
        guard before.count == after.count else { return ([], []) }
        var lowered: [String] = [], kept: [String] = []
        for (index, word) in after.enumerated() where index > 0 {
            let middle = String(TitleCase.core(word))
            guard middle.contains(where: \.isLetter) else { continue }
            if model.titleStyle.isProper(word) {
                kept.append(middle)
            } else if before[index] != word, middle == middle.lowercased() {
                lowered.append(String(TitleCase.core(before[index])))
            }
        }
        return (lowered, kept)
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
        Text("Los títulos llevan mayúscula solo al principio, salvo los nombres propios. Si una palabra es un nombre propio, márcala: la app lo recuerda para todos los títulos y para las próximas descargas. Los que ya tienes bien escritos le sirven de ejemplo.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        LazyVStack(spacing: 0) {
            ForEach(Array(issues.enumerated()), id: \.element.id) { index, issue in
                let parts = words(issue)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(issue.proposed).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                        Text("Ahora: \(issue.current)").font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                        if !parts.lowered.isEmpty || !parts.kept.isEmpty {
                            FlowLayout(spacing: 6) {
                                ForEach(parts.lowered, id: \.self) { word in
                                    chip(word, proper: false) { model.titleStyle.setProper(word, true, songs: model.library.songs) }
                                }
                                ForEach(parts.kept, id: \.self) { word in
                                    chip(word, proper: true) { model.titleStyle.setProper(word, false, songs: model.library.songs) }
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Corregir") { model.fixTitles([issue.id]) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                if index < issues.count - 1 { Rectangle().fill(Ink.gray(0.88)).frame(height: 1) }
            }
        }
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.80), lineWidth: 1))
    }

    /// Palabra que se puede marcar o desmarcar como nombre propio.
    private func chip(_ word: String, proper: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: proper ? "checkmark" : "plus").font(.system(size: 9, weight: .bold))
                Text(word).lineLimit(1)
            }
            .font(.gl(.callout).weight(.medium))
            .foregroundStyle(proper ? Ink.onAccent : Ink.gray(0.25))
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(proper ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(0.94))))
            .overlay(Capsule().strokeBorder(proper ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Ink.gray(0.82)), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tip(proper ? "«\(word)» se trata como nombre propio. Clic para dejar de hacerlo." : "Marcar «\(word)» como nombre propio: conserva la mayúscula en todos los títulos")
        .accessibilityLabel(proper ? "\(word), nombre propio" : "Marcar \(word) como nombre propio")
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
