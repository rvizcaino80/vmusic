import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// Efectos de ambiente: tarjetas que se lanzan con un clic o con las teclas numéricas.
struct EffectsPanel: View {
    @Environment(AppModel.self) private var model

    /// Formulario abierto: efecto nuevo ("") o el identificador del que se edita.
    @State private var editing: String?
    @State private var name = ""
    @State private var emoji = "🎉"
    @State private var file: URL?
    @State private var volume = 1.0
    @FocusState private var typingEmoji: Bool
    @State private var hovered: String?
    /// Enlace de YouTube del que sacar el sonido, en vez de un archivo.
    @State private var link = ""
    /// Se está bajando el sonido de YouTube.
    @State private var downloading = false
    /// Efecto cuyo sonido se está recortando (nil = se ve la rejilla).
    @State private var trimming: String?

    private var board: SoundBoard { model.audio.effects }

    private static let frequent = Array("🎉🎊🥳🔥💥⚡️✨🌟🎶🎵🎤🎧🥁🎺🎷🎸🪘📣📯🔔🚨🚀🛸💣🔫👏🙌💃🕺🍾🥂🍻😂🤣😱😎🤩😈👻🤖🐔🐄🦁🐶⏰⏳🏆⚽️❤️💔👑💰🎁🧨🪩").map(String.init)

    var body: some View {
        if let id = trimming, let pad = board.pads.first(where: { $0.id == id }) {
            EffectTrimView(pad: pad) { trimming = nil }.id(id)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Efectos de ambiente") {
                Button("Agregar efecto") { startAdding() }
                    .buttonStyle(PanelButtonStyle(primary: true))
                    .disabled(editing != nil)
            }
            Text("Clic en una tarjeta para lanzarla; otro clic la corta. Las diez primeras también se lanzan con las teclas 1 a 9 y 0, desde cualquier pantalla mientras no estés escribiendo.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(Ink.gray(0.4))
                Text("Volumen de los efectos")
                Slider(value: Bindable(board).masterVolume, in: 0...1).frame(maxWidth: 260)
                    .accessibilityLabel("Volumen general de los efectos")
                Text("\(Int((board.masterVolume * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                HelpIcon(text: "Volumen general: se aplica a todos los efectos. Cada uno tiene además el suyo, al editarlo.")
                Spacer()
            }

            HStack(spacing: 10) {
                Toggle("Atenuar la música al reproducir", isOn: Bindable(board).duckMusic)
                    .toggleStyle(CheckToggleStyle())
                    .fixedSize()
                if board.duckMusic {
                    Slider(value: Bindable(board).duckAmount, in: 0.1...0.9, step: 0.05).frame(maxWidth: 200)
                        .accessibilityLabel("Cuánto se atenúa la música")
                    Text("\(Int((board.duckAmount * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                }
                HelpIcon(text: "Mientras suena un efecto, la música baja ese porcentaje y vuelve a su volumen al terminar.")
                Spacer()
            }

            if editing != nil { form }

            if board.pads.isEmpty {
                VStack(spacing: 8) {
                    Text("Todavía no hay efectos").font(.gl(.title3).weight(.semibold))
                    Text("Agrega uno con un nombre, un emoji o una letra y un archivo MP3 o WAV, o un enlace de YouTube.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(Array(board.pads.enumerated()), id: \.element.id) { index, pad in card(pad, index: index) }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .padding(20)
    }

    // MARK: - Tarjeta

    private func card(_ pad: SoundBoard.Pad, index: Int) -> some View {
        let playback = board.playing[pad.id]
        let isPlaying = playback != nil
        let isHovered = hovered == pad.id
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button { board.trigger(pad) } label: {
            VStack(spacing: 6) {
                PadCover(text: pad.emoji, size: 42)
                Text(pad.name).font(.gl(.body).weight(.semibold)).foregroundStyle(Ink.gray(0.12))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 118)
            // Mientras suena, la tarjeta se va llenando de izquierda a derecha.
            .background {
                ZStack(alignment: .leading) {
                    shape.fill(Ink.gray(1))
                    if let playback { PadFill(playback: playback) }
                }
                .clipShape(shape)
            }
            .overlay(shape.strokeBorder(isPlaying ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(isHovered ? 0.6 : 0.80)), lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if let key = SoundBoard.keyLabel(at: index) {
                    Text(key).font(.gl(.body).weight(.bold)).monospacedDigit()
                        .foregroundStyle(Ink.gray(0.35))
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Ink.gray(0.92)))
                        .padding(8)
                        .accessibilityLabel("Tecla \(key)")
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if isHovered {
                Menu {
                    Button("Editar") { startEditing(pad) }
                    Button("Recortar sonido") { startTrimming(pad.id) }
                    Button("Compartir") { model.shareEffect(pad) }
                    Button("Mover antes") { board.move(pad.id, by: -1) }.disabled(index == 0)
                    Button("Mover después") { board.move(pad.id, by: 1) }.disabled(index == board.pads.count - 1)
                    Divider()
                    Button("Quitar", role: .destructive) { confirmRemove(pad) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(Ink.gray(0.3))
                        .frame(width: 26, height: 24).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .padding(6)
                .accessibilityLabel("Opciones de \(pad.name)")
            }
        }
        .onHover { hovered = $0 ? pad.id : (hovered == pad.id ? nil : hovered) }
        .contextMenu {
            Button("Editar") { startEditing(pad) }
            Button("Recortar sonido") { startTrimming(pad.id) }
            Button("Compartir") { model.shareEffect(pad) }
            Button("Mover antes") { board.move(pad.id, by: -1) }.disabled(index == 0)
            Button("Mover después") { board.move(pad.id, by: 1) }.disabled(index == board.pads.count - 1)
            Divider()
            Button("Quitar", role: .destructive) { confirmRemove(pad) }
        }
        .accessibilityLabel("Efecto \(pad.name)")
    }

    /// Portada de un efecto: el emoji tal cual, o la letra en grande y en el color de acento.
    private struct PadCover: View {
        let text: String
        let size: CGFloat

        /// Es una letra o un número suelto, no un emoji.
        static func isLetter(_ text: String) -> Bool {
            text.count == 1 && text.allSatisfy { $0.isLetter || $0.isNumber }
        }

        var body: some View {
            if Self.isLetter(text) {
                Text(text.uppercased()).font(.system(size: size, weight: .heavy, design: .rounded)).foregroundStyle(.tint)
            } else {
                Text(text).font(.system(size: size))
            }
        }
    }

    /// Relleno de avance de una tarjeta. Vista aparte: se redibuja en cada fotograma solo mientras el efecto suena.
    private struct PadFill: View {
        let playback: SoundBoard.Playback

        var body: some View {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let fraction = playback.duration > 0 ? min(1, max(0, context.date.timeIntervalSince(playback.startedAt) / playback.duration)) : 1
                GeometryReader { geo in
                    Rectangle().fill(.tint.opacity(0.32)).frame(width: geo.size.width * fraction)
                }
            }
            .accessibilityHidden(true)
        }
    }

    // MARK: - Formulario

    private var isNew: Bool { editing == "" }
    /// Vídeo del enlace escrito (nil si no hay enlace o no es de YouTube).
    private var videoID: String? { Metadata.videoID(from: link) }
    private var linkIsBad: Bool { !link.trimmed.isEmpty && videoID == nil }
    private var canSave: Bool { !downloading && !linkIsBad && !name.trimmed.isEmpty && (!isNew || file != nil || videoID != nil) }

    private var form: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Nuevo efecto" : "Editar efecto").font(.gl(.headline))
            HStack(spacing: 12) {
                PadCover(text: emoji, size: 34).frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Ink.gray(0.93)))
                    .accessibilityLabel("Portada elegida: \(emoji)")
                InputField(placeholder: "Nombre del efecto", text: $name, onSubmit: save)
            }
            emojiPicker
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.1.fill").foregroundStyle(Ink.gray(0.4))
                Text("Volumen de este efecto")
                Slider(value: $volume, in: 0...1).frame(maxWidth: 260)
                    .accessibilityLabel("Volumen de este efecto")
                Text("\(Int((volume * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                Spacer()
            }
            HStack(spacing: 10) {
                Button(file == nil ? "Cargar sonido" : "Cambiar sonido", action: pick)
                Text(file?.lastPathComponent ?? (isNew ? "MP3 o WAV" : "Se conserva el sonido actual"))
                    .foregroundStyle(file == nil ? Ink.gray(0.5) : Ink.gray(0.15)).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            .disabled(downloading)
            HStack(spacing: 10) {
                InputField(placeholder: "O pega un enlace de YouTube", text: $link, onSubmit: save)
                    .frame(maxWidth: 420)
                    .disabled(downloading)
                    .accessibilityLabel("Enlace de YouTube con el sonido")
                if linkIsBad {
                    Text("Ese enlace no es de un video de YouTube").foregroundStyle(.red)
                } else if downloading {
                    ProgressView().controlSize(.small)
                    Text("Bajando el sonido…").foregroundStyle(.secondary)
                } else if videoID != nil {
                    Text("Se bajará el audio del video y podrás recortarlo.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancelar") { editing = nil }.disabled(downloading)
                Button(isNew ? "Agregar" : "Guardar", action: save)
                    .buttonStyle(PanelButtonStyle(primary: true))
                    .disabled(!canSave)
            }
        }
        .padding(14)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.80), lineWidth: 1))
    }

    /// Selector con todos los emojis: los frecuentes, todos en una rejilla con desplazamiento y las banderas.
    /// También se puede escribir una letra, pegar un emoji o abrir el selector de macOS, que tiene buscador.
    private var emojiPicker: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("", text: Binding(get: { "" }, set: { typed in
                    // Se queda con el último carácter escrito o pegado: un emoji, o una letra o número en mayúscula.
                    if let last = typed.last(where: { !$0.isWhitespace }) { emoji = PadCover.isLetter(String(last)) ? String(last).uppercased() : String(last) }
                }), prompt: Text("Escribe una letra o pega un emoji").foregroundStyle(Ink.gray(0.55)))
                    .textFieldStyle(.plain)
                    .foregroundStyle(Ink.gray(0.1))
                    .focused($typingEmoji)
                    .modifier(InputBox(focused: typingEmoji))
                    .frame(width: 220)
                    .accessibilityLabel("Escribir una letra o pegar un emoji")
                Button("Selector de macOS") {
                    typingEmoji = true
                    // El selector del sistema escribe en el campo que tiene el foco.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { NSApp.orderFrontCharacterPalette(nil) }
                }
                .helpTip("Abre el selector de emojis del sistema, con buscador y tonos de piel. Lo que elijas queda como portada del efecto.")
                Spacer()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    emojiSection("Frecuentes", Self.frequent)
                    emojiSection("Todos", EmojiCatalog.all)
                    emojiSection("Banderas", EmojiCatalog.flags)
                }
                .padding(8)
            }
            .frame(height: 210)
            .background(shape.fill(Ink.gray(0.965)))
            .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
        }
    }

    private func emojiSection(_ title: String, _ items: [String]) -> some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 32), spacing: 2)], spacing: 2) {
                ForEach(items, id: \.self) { option in
                    Button { emoji = option } label: {
                        Text(option).font(.system(size: 20)).frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: 7).fill(emoji == option ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(Color.clear)))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(emoji == option ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 1.5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Emoji \(option)")
                }
            }
        } header: {
            Text(title).font(.gl(.body).weight(.semibold)).foregroundStyle(Ink.gray(0.4))
        }
    }

    private func startAdding() {
        name = ""
        emoji = "🎉"
        file = nil
        link = ""
        volume = 1
        editing = ""
    }

    private func startEditing(_ pad: SoundBoard.Pad) {
        name = pad.name
        emoji = pad.emoji
        file = nil
        link = ""
        volume = pad.volume
        editing = pad.id
    }

    /// Abre el editor de onda para recortar el sonido de un efecto.
    private func startTrimming(_ id: String) {
        guard !downloading else { return }
        editing = nil
        board.stop(id)
        // Sin foco en un campo de texto, para que las teclas del editor funcionen.
        NSApp.keyWindow?.makeFirstResponder(nil)
        trimming = id
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.title = "Sonido del efecto"
        panel.allowedContentTypes = [.mp3, .wav]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        link = ""
        if name.trimmed.isEmpty { name = url.deletingPathExtension().lastPathComponent }
    }

    private func save() {
        guard canSave, let editing else { return }
        if let videoID {
            saveFromYouTube(videoID, editing: editing)
            return
        }
        do {
            if editing.isEmpty, let file {
                try board.add(name: name, emoji: emoji, file: file, volume: volume)
            } else {
                try board.update(editing, name: name, emoji: emoji, file: file, volume: volume)
            }
            self.editing = nil
        } catch {
            model.report(error)
        }
    }

    /// Baja el audio del video, lo guarda como sonido del efecto y abre el recorte, que casi siempre hace falta.
    private func saveFromYouTube(_ videoID: String, editing: String) {
        let name = name, emoji = emoji, volume = volume
        downloading = true
        Task { @MainActor in
            do {
                let audio = try await DownloadManager.downloadEffectAudio(videoID: videoID)
                defer { try? FileManager.default.removeItem(at: audio) }
                let id: String
                if editing.isEmpty {
                    id = try board.add(name: name, emoji: emoji, file: audio, volume: volume, video: videoID)
                } else {
                    try board.update(editing, name: name, emoji: emoji, file: audio, volume: volume, video: videoID)
                    id = editing
                }
                downloading = false
                // Si mientras tanto se cerró el formulario o se abrió otro, no se toca lo que haya en pantalla.
                if self.editing == editing {
                    self.editing = nil
                    startTrimming(id)
                }
            } catch {
                downloading = false
                model.report(error)
            }
        }
    }

    private func confirmRemove(_ pad: SoundBoard.Pad) {
        model.confirm(title: "¿Quitar el efecto «\(pad.name)»?", message: "Se borra también su copia del sonido dentro de la app. El archivo original que elegiste no se toca.",
                      confirm: "Quitar", destructive: true) { board.remove(pad.id) }
    }
}

/// Recorte del sonido de un efecto: el mismo editor de onda de las canciones, con marcas de inicio y fin.
private struct EffectTrimView: View {
    let pad: SoundBoard.Pad
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var editor = WaveEditor()

    private var board: SoundBoard { model.audio.effects }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Recortar: \(pad.name)")
            WaveEditorView(editor: editor, color: model.theme.waveA,
                           note: "Un efecto suena como máximo \(Int(SoundBoard.maxSeconds)) segundos a partir del inicio.",
                           onCancel: onDone, onSave: save)
        }
        .padding(20)
        .onAppear {
            let url = board.fileURL(for: pad)
            let duration = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
            editor.open(source: WaveEditor.Source(url: url, duration: duration, start: pad.start, end: pad.end),
                        preview: model.audio.preview, settings: model.settings)
            // El editor de onda necesita espacio: el panel se ensancha mientras dura el recorte.
            model.panelExpanded = true
        }
        .onDisappear {
            editor.close()
            model.panelExpanded = false
        }
        .unsavedChanges(editor.canUndo, "El recorte del efecto no se ha guardado.")
    }

    private func save() {
        editor.pause()
        let marks = editor.marks
        board.setMarks(pad.id, start: marks.start > 0.01 ? marks.start : nil, end: editor.hasEnd ? marks.end : nil)
        onDone()
    }
}

/// Lista de emojis sacada de las tablas Unicode del sistema, así incluye todos los que macOS sabe dibujar.
enum EmojiCatalog {
    /// Todos los emojis de un solo carácter, en el orden de Unicode (queda agrupado por temas de forma aproximada).
    static let all: [String] = {
        var result: [String] = []
        // Primero los pictogramas modernos (caras, gente, animales, comida, objetos) y después los símbolos antiguos.
        for range in [0x1F300...0x1FAFF, 0x203C...0x3299] as [ClosedRange<UInt32>] {
            for value in range {
                guard let scalar = Unicode.Scalar(value), scalar.properties.isEmoji else { continue }
                // Fuera: tonos de piel, letras de bandera y piezas que solo sirven combinadas (pelo).
                if (0x1F3FB...0x1F3FF).contains(value) || (0x1F1E6...0x1F1FF).contains(value) || (0x1F9B0...0x1F9B3).contains(value) { continue }
                // Los que por defecto se dibujan como texto necesitan el selector de variante para verse a color.
                result.append(scalar.properties.isEmojiPresentation ? String(Character(scalar)) : String(Character(scalar)) + "\u{FE0F}")
            }
        }
        return result
    }()

    /// Banderas de países: dos letras regionales por cada código de región.
    static let flags: [String] = {
        Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }.sorted().compactMap { code in
            var text = String.UnicodeScalarView()
            for letter in code.uppercased().unicodeScalars {
                guard let scalar = Unicode.Scalar(0x1F1E6 + letter.value - 65) else { return nil }
                text.append(scalar)
            }
            return String(text)
        }
    }()
}
