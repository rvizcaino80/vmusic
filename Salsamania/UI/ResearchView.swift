import SwiftUI

/// «Con IA»: el usuario escribe qué música quiere y la app arma la lista con lo que coincide entre varias fuentes.
struct ResearchView: View {
    let model: AppModel
    @State private var text = UserDefaults.standard.string(forKey: "research.request") ?? ""
    @State private var key = ""
    @State private var minimum = 2
    @State private var showSources = false

    private var research: SongResearch { model.research }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if research.hasKey {
                request
                progress
                if let result = research.result, !research.isWorking { list(result) } else { Spacer() }
            } else {
                connect
                Spacer()
            }
        }
    }

    // MARK: - Conectar

    private var connect: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Conecta tu cuenta de Claude").font(.gl(.headline))
            Text("Cada lista se cobra a tu cuenta de la API de Claude. La clave se queda en este Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                // Oculta mientras se pega, por si se está grabando la pantalla.
                SecureField("Clave", text: $key, prompt: Text("sk-ant-…").foregroundStyle(Ink.gray(0.55)))
                    .textFieldStyle(.plain).labelsHidden().foregroundStyle(Ink.gray(0.1))
                    .onSubmit(saveKey)
                    .modifier(InputBox())
                Button(research.checkingKey ? "Comprobando…" : "Conectar", action: saveKey)
                    .buttonStyle(PanelButtonStyle(primary: true)).disabled(key.trimmed.isEmpty || research.checkingKey)
            }
            Button("Crear una clave") { open("https://platform.claude.com/settings/keys") }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.925)))
    }

    private func saveKey() {
        guard !key.trimmed.isEmpty, !research.checkingKey else { return }
        Task { @MainActor in
            do {
                try await research.connect(key: key)
                key = ""
            } catch {
                model.showToast(SongResearch.explain(error), error: true)
            }
        }
    }

    // MARK: - Pedir

    private var request: some View {
        HStack(spacing: 8) {
            InputField(placeholder: "Música de carnaval de Barranquilla", text: $text, onSubmit: start)
            if research.isWorking {
                Button("Cancelar") { research.cancel() }
            } else {
                Button("Armar lista", action: start).buttonStyle(PanelButtonStyle(primary: true)).disabled(text.trimmed.isEmpty)
            }
            HelpIcon(text: "Busca listas de usuarios en YouTube y páginas web, y junta las canciones que se repiten. Tarda unos minutos; puedes cerrar el panel. A Claude solo se le envía lo que escribes y los títulos encontrados, nada de tu biblioteca.")
            Button { confirmDisconnect() } label: { Image(systemName: "key") }
                .tip("Quitar la clave de Claude").accessibilityLabel("Quitar la clave de Claude")
        }
    }

    @ViewBuilder private var progress: some View {
        switch research.phase {
        case .working(let step):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(step).foregroundStyle(.secondary).lineLimit(1)
            }
        case .failed(let message):
            Text(message).foregroundStyle(Ink.warning).fixedSize(horizontal: false, vertical: true)
        case .idle:
            EmptyView()
        }
    }

    private func start() {
        guard !text.trimmed.isEmpty else { return }
        UserDefaults.standard.set(text.trimmed, forKey: "research.request")
        research.start(text)
    }

    private func confirmDisconnect() {
        model.confirm(title: "¿Quitar la clave de Claude?", message: "Se borra de este Mac. Para volver a usarla tendrás que pegarla otra vez.",
                      confirm: "Quitar", destructive: true) { research.disconnect() }
    }

    // MARK: - Resultado

    @ViewBuilder private func list(_ result: ResearchResult) -> some View {
        let most = result.songs.first?.sources.count ?? 1
        let needed = min(minimum, most)
        let songs = result.songs(inAtLeast: needed)
        let library = model.library.songs
        HStack(spacing: 10) {
            Text(result.name).font(.gl(.headline)).lineLimit(1)
            Text(songs.count == 1 ? "1 canción" : "\(songs.count) canciones").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Text("En al menos").foregroundStyle(.secondary)
            ButtonGroup {
                Button { minimum = needed - 1 } label: { GroupLabel("−") }.disabled(needed <= 1).accessibilityLabel("Una fuente menos")
                GroupDivider()
                Text(needed == 1 ? "1 fuente" : "\(needed) fuentes").font(.gl(.body).weight(.medium)).monospacedDigit()
                    .foregroundStyle(Ink.gray(0.12)).frame(width: 84)
                GroupDivider()
                Button { minimum = needed + 1 } label: { GroupLabel("+") }.disabled(needed >= most).accessibilityLabel("Una fuente más")
            }
        }
        ScrollView {
            LazyVStack(spacing: 0) {
                if showSources {
                    ForEach(Array(result.sources.enumerated()), id: \.offset) { _, source in sourceRow(source) }
                } else {
                    ForEach(Array(songs.enumerated()), id: \.offset) { index, song in songRow(song, number: index + 1, result: result, library: library) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.975)))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.gray(0.82), lineWidth: 1))
        HStack(spacing: 8) {
            Button(showSources ? "Ver canciones" : "Ver \(result.sources.count) fuentes") { showSources.toggle() }
            Text(String(format: "Costó %.2f USD", locale: Locale(identifier: "es_CO"), result.dollars)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Descartar") { research.clear() }
            Button("Continuar") { openList(result.importList(inAtLeast: needed)) }
                .buttonStyle(PanelButtonStyle(primary: true))
                .helpTip("Busca las que te faltan y te deja elegir cuáles descargar y guardar como playlist")
        }
    }

    private func songRow(_ song: ResearchResult.Item, number: Int, result: ResearchResult, library: [Song]) -> some View {
        let owned = ListImport.findInLibrary(.init(artists: song.artists, title: song.title, link: nil), songs: library) != nil
        return row {
            Text("\(number)").foregroundStyle(Ink.gray(0.5)).monospacedDigit().frame(width: 30, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                Text(song.artists.joined(separator: ", ")).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if owned { Label("La tienes", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.success) }
            Text(song.sources.count == 1 ? "1 fuente" : "\(song.sources.count) fuentes").foregroundStyle(Ink.gray(0.5)).monospacedDigit()
                .frame(width: 76, alignment: .trailing)
                .tip(song.sources.map { result.sources[$0].title }.joined(separator: "\n"))
        }
    }

    private func sourceRow(_ source: ResearchResult.Source) -> some View {
        row {
            Image(systemName: source.isPlaylist ? "music.note.list" : "globe").foregroundStyle(Ink.gray(0.5)).frame(width: 30)
            Text(source.title).foregroundStyle(Ink.gray(0.12)).lineLimit(1)
            Spacer(minLength: 8)
            Button("Ver") { open(source.url) }
        }
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) { content() }.padding(.horizontal, 12).padding(.vertical, 6)
            Rectangle().fill(Ink.gray(0.93)).frame(height: 1)
        }
    }

    /// Sigue en el panel de importar listas, que ya sabe buscar las que faltan, descargarlas y crear la playlist.
    private func openList(_ list: ImportList) {
        model.listImport?.stopSearch()
        let session = ListImportSession(list: list, model: model)
        model.listImport = session
        model.panel = .importList
        session.startSearch()
    }

    private func open(_ address: String) {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }
}
