import SwiftUI
import UniformTypeIdentifiers

/// Solución de problemas: canciones cuyo archivo de audio no existe y canciones sin ninguna etiqueta.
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
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Solución de problemas") {
                Button("Comprobar de nuevo") { model.library.checkFiles() }
            }
            if songs.isEmpty && untagged.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                    Text("Todo está en orden").font(.gl(.title3).weight(.semibold))
                    Text("Todas las canciones tienen su archivo de audio y al menos una etiqueta.").foregroundStyle(.secondary)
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
