import SwiftUI

/// Pestaña «Hora Loca» de Automatizaciones: ajustes, inicio y fragmentos que vienen.
struct PartyHourView: View {
    let model: AppModel

    private var party: PartyHour { model.party }

    var body: some View {
        let ambience = party.ambience(in: model.continuous)
        let available = model.partySongs(of: ambience).count
        let upcoming = model.mixer.upcomingParty
        let active = model.mixer.isPartyActive
        VStack(alignment: .leading, spacing: 12) {
            Text("Encadena fragmentos cortos de canciones movidas, con mezclas rápidas y el tempo subiendo. Entra cuando termina lo que suena y, al acabar, sigue la cola que tenías.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Ambiente")
                    InputPicker(options: model.continuous.ambiences.map { ($0.id, $0.name) },
                                selection: Binding(get: { ambience.id }, set: { party.ambienceID = $0 }))
                    HelpIcon(text: "De este ambiente salen las canciones. Cuentan sus etiquetas y sus canciones excluidas, pero no las tandas: aquí el orden lo decide el tempo.")
                    Spacer()
                }
                stepper("Duración total", "\(party.options.minutes) min", \.minutes, step: 5, range: PartyMix.minutesRange,
                        help: "Es aproximada: cambia si saltas canciones o mueves la velocidad.")
                stepper("De cada canción", "\(party.options.clipSeconds) s", \.clipSeconds, step: 5, range: PartyMix.clipRange,
                        help: "La app propone el tramo con más fuerza según el volumen. Puede equivocarse: corrígelo con «Ajustar» en la lista, o desde el menú de la canción en la biblioteca.")
                stepper("Mezcla", "\(party.options.fade) s", \.fade, step: 1, range: PartyMix.fadeRange,
                        help: "Solo para la Hora Loca. La mezcla de Ajustes no cambia.")
                Text(available == 1 ? "1 canción disponible" : "\(available) canciones disponibles")
                    .foregroundStyle(available == 0 ? Ink.warning : Ink.gray(0.5))
            }
            .disabled(active || party.preparing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.925)))

            if upcoming.isEmpty {
                Spacer(minLength: 0)
            } else {
                Text("Fragmentos que vienen").font(.gl(.headline))
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(upcoming, id: \.song.id) { entry in row(entry) }
                    }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                if active {
                    Button("Terminar Hora Loca") { model.endParty() }
                        .helpTip("Quita los fragmentos que faltan. El que suena termina y sigue la cola")
                } else {
                    Button(party.preparing ? "Preparando…" : "Empezar Hora Loca") { model.startParty() }
                        .buttonStyle(PanelButtonStyle(primary: true)).disabled(party.preparing || available == 0)
                }
            }
        }
    }

    private func stepper(_ title: String, _ value: String, _ key: WritableKeyPath<PartyMix.Options, Int>, step: Int,
                         range: ClosedRange<Int>, help: String) -> some View {
        let current = party.options[keyPath: key]
        return HStack(spacing: 10) {
            Text(title).frame(width: 120, alignment: .leading)
            ButtonGroup {
                Button { party.options[keyPath: key] = max(range.lowerBound, current - step) } label: { GroupLabel("−") }
                    .disabled(current <= range.lowerBound).accessibilityLabel("Menos: \(title)")
                GroupDivider()
                Text(value).font(.gl(.body).weight(.medium)).monospacedDigit().foregroundStyle(Ink.gray(0.12)).frame(width: 70)
                GroupDivider()
                Button { party.options[keyPath: key] = min(range.upperBound, current + step) } label: { GroupLabel("+") }
                    .disabled(current >= range.upperBound).accessibilityLabel("Más: \(title)")
            }
            HelpIcon(text: help)
            Spacer()
        }
    }

    private func row(_ entry: QueueEntry) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let clip = entry.clip ?? SongClip(start: 0, end: 0)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.song.name).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
                Text(entry.song.artistsJoined).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Text("\(entry.song.bpmText) BPM").font(.gl(.callout)).monospacedDigit().foregroundStyle(Ink.gray(0.5)).fixedSize()
            Text("\(Song.format(seconds: clip.start)) – \(Song.format(seconds: clip.end))")
                .font(.gl(.callout)).monospacedDigit().foregroundStyle(Ink.gray(0.5)).fixedSize()
            Button("Ajustar") { model.panel = .partyClip(entry.song.id) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Editor del fragmento de una canción para la Hora Loca. Es el mismo de las marcas, pero no toca las marcas de la canción.
struct PartyClipPanel: View {
    let songID: Int64
    @Environment(AppModel.self) private var model
    @State private var editor = WaveEditor()
    /// El que propone la app, para volver a él.
    @State private var suggested: SongClip?
    @State private var failed = false

    private var song: Song? { model.library.song(songID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: song.map { "Hora Loca: \($0.name)" } ?? "Hora Loca") {
                if song?.partyStart != nil, let suggested {
                    Button("Usar el que propone la app") {
                        editor.pause()
                        model.savePartyClip(songID: songID, manual: nil, suggested: suggested)
                    }
                }
            }
            if let song {
                Text(song.artistsJoined).foregroundStyle(.secondary)
                if editor.source != nil {
                    WaveEditorView(editor: editor, color: model.theme.waveA,
                                   note: "Este fragmento solo se usa en la Hora Loca: las marcas de la canción no cambian. Si quitas las marcas, vuelve el que propone la app.",
                                   onCancel: { model.closeDetail() }, onSave: save)
                } else if failed {
                    Text("No se pudo leer el audio de esta canción.").foregroundStyle(.secondary)
                } else {
                    ProgressView("Buscando el fragmento…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Text("La canción ya no existe.").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .task { await open() }
        .onDisappear { editor.close() }
        .unsavedChanges(editor.canUndo, "El fragmento que has movido no se ha guardado.")
    }

    @MainActor
    private func open() async {
        guard let song, editor.source == nil else { return }
        let seconds = Double(model.party.options.clipSeconds)
        let found = await Task.detached(priority: .userInitiated) { () -> (suggested: SongClip?, clip: SongClip?) in
            let peaks = AudioAnalysis.peaks(for: song)
            var plain = song
            plain.partyStart = nil
            return (PartyMix.clip(for: plain, peaks: peaks, seconds: seconds), PartyMix.clip(for: song, peaks: peaks, seconds: seconds))
        }.value
        guard !Task.isCancelled else { return }
        guard let clip = found.clip else {
            failed = true
            return
        }
        suggested = found.suggested
        var source = WaveEditor.Source.song(song)
        source.start = clip.start
        source.end = clip.end
        source.fadesOut = true
        source.fade = Double(model.party.options.fade)
        editor.open(source: source, preview: model.audio.preview, settings: model.settings)
    }

    private func save() {
        editor.pause()
        guard editor.canUndo, let suggested else {
            model.closeDetail()
            return
        }
        let marks = editor.marks
        // Sin marcas, vuelve la propuesta de la app.
        let whole = marks.start <= 0.01 && !editor.hasEnd
        if !whole, marks.end - marks.start < PartyMix.minimumClip {
            model.showToast("El fragmento debe durar al menos \(Int(PartyMix.minimumClip)) segundos", error: true)
            return
        }
        model.savePartyClip(songID: songID, manual: whole ? nil : SongClip(start: marks.start, end: marks.end), suggested: suggested)
    }
}
