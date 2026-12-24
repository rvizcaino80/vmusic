import SwiftUI

/// Pestaña «Desde el teléfono» del panel Descargar: conecta una playlist de YouTube Music y muestra su estado.
struct FollowPlaylistView: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""
    @State private var tags: Set<Int64> = []
    @State private var connecting = false
    @State private var message: String?

    private var follower: PlaylistFollower { model.follower }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let followed = follower.followed { status(followed) } else { setup }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Sin conectar

    @ViewBuilder private var setup: some View {
        card {
            Text("Guarda canciones desde el teléfono").font(.gl(.title3).weight(.semibold))
            secondary("Las que guardes en una playlist de YouTube Music se descargan aquí solas. No hace falta iniciar sesión.")
            VStack(alignment: .leading, spacing: 8) {
                step(1, "En YouTube Music, crea una playlist (por ejemplo, «Para Salsamanía»).")
                step(2, "Edítala y pon la privacidad en «No listada». Si es privada, Salsamanía no puede leerla.")
                step(3, "Toca Compartir, copia el enlace y pégalo aquí.")
            }
        }
        card {
            Text("Enlace de la playlist").font(.gl(.headline))
            InputField(placeholder: "https://music.youtube.com/playlist?list=…", text: $link, onSubmit: connect)
            Text("Etiquetas para las canciones que lleguen").font(.gl(.headline))
            TagPicker(selection: $tags, model: model)
            if let message { Text(message).font(.gl(.callout)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 10) {
                Button("Conectar playlist", action: connect).buttonStyle(PanelButtonStyle(primary: true)).disabled(!canConnect)
                    .helpTip(tags.isEmpty ? "Elige al menos una etiqueta" : "Lee la playlist y empieza a seguirla")
                if connecting {
                    ProgressView().controlSize(.small)
                    Text("Leyendo la playlist…").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var canConnect: Bool { !link.trimmed.isEmpty && !tags.isEmpty && !connecting }

    private func connect() {
        guard canConnect else { return }
        connecting = true
        message = nil
        let chosen = tags
        Task { @MainActor in
            defer { connecting = false }
            do {
                let preview = try await follower.preview(link: link)
                // Una playlist que ya venía llena: se pregunta antes de bajarla entera.
                if preview.missing.count > 20 {
                    model.choose(title: "«\(preview.title)» ya tiene canciones", message: "\(preview.missing.count) no están en tu biblioteca.",
                                 options: [("Descargar las \(preview.missing.count) y las que agregue después", { follower.follow(preview, tagIDs: chosen, includeCurrent: true) }),
                                           ("Solo las que agregue desde ahora", { follower.follow(preview, tagIDs: chosen, includeCurrent: false) })])
                } else {
                    follower.follow(preview, tagIDs: chosen, includeCurrent: true)
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    // MARK: - Conectada

    @ViewBuilder private func status(_ followed: FollowedPlaylist) -> some View {
        card {
            Text("Siguiendo «\(followed.title)»").font(.gl(.title3).weight(.semibold))
            secondary("Guarda canciones en esa playlist desde YouTube Music y se descargan aquí. Se revisa cada 5 minutos mientras Salsamanía está abierta.")
            if let problem = follower.problem {
                Text(problem).font(.gl(.callout)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if follower.checking {
                    ProgressView().controlSize(.small)
                    Text("Revisando…").foregroundStyle(.secondary)
                } else if let last = follower.lastCheck {
                    Text("Última revisión: \(last.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .frame(minHeight: 20)
            HStack(spacing: 8) {
                Button("Revisar ahora") { follower.check() }.buttonStyle(PanelButtonStyle(primary: true)).disabled(follower.checking)
                Button("Dejar de seguir") {
                    model.confirm(title: "¿Dejar de seguir «\(followed.title)»?", message: "Las canciones ya descargadas se quedan en la biblioteca. La playlist de YouTube Music no cambia.",
                                  confirm: "Dejar de seguir") { follower.stop() }
                }
            }
        }
        card {
            Text("Etiquetas para las canciones que lleguen").font(.gl(.headline))
            TagPicker(selection: Binding(get: { Set(followed.tagIDs) }, set: { if !$0.isEmpty { follower.setTags($0) } }), model: model)
        }
        secondary("Puedes quitar canciones de la playlist cuando quieras: las que ya se descargaron no se borran. El título y el artista vienen de YouTube; si alguno llega mal, edita la canción en la biblioteca.")
            .font(.gl(.callout))
    }

    // MARK: - Piezas

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").font(.gl(.body).weight(.semibold)).monospacedDigit()
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 12, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Ink.gray(1))).overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
    }
}
