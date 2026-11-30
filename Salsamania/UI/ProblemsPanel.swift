import SwiftUI
import UniformTypeIdentifiers

/// Solución de problemas: canciones de la biblioteca cuyo archivo de audio no existe.
struct ProblemsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var links: [Int64: String] = [:]
    @State private var busy: Set<Int64> = []

    private var missing: [Song] {
        model.library.songs.filter { model.library.missingFiles.contains($0.id) }
    }

    var body: some View {
        let songs = missing
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Solución de problemas") {
                Button("Comprobar de nuevo") { model.library.checkFiles() }
            }
            if songs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                    Text("Todo está en orden").font(.gl(.title3).weight(.semibold))
                    Text("Todas las canciones tienen su archivo de audio.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(songs.count == 1 ? "1 canción no tiene su archivo de audio" : "\(songs.count) canciones no tienen su archivo de audio")
                    .font(.gl(.title3).weight(.semibold))
                Text("Siguen en la biblioteca, pero no se pueden reproducir. Para cada una puedes volver a descargar el audio desde un enlace de YouTube, elegir un archivo que tengas en el equipo, o quitarla de la biblioteca.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(songs) { song in card(song) }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .padding(20)
        .onAppear { for song in missing where song.ytid.count == 11 && links[song.id] == nil { links[song.id] = song.youtubeURL?.absoluteString ?? "" } }
    }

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
