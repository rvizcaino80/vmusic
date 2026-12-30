import SwiftUI

/// Modo compacto: la ventana es estrecha (por ejemplo, media pantalla). Se oculta el panel de info,
/// los paneles ocupan todo el ancho y la biblioteca pone sus filtros arriba.
private struct CompactKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var isCompact: Bool {
        get { self[CompactKey.self] }
        set { self[CompactKey.self] = newValue }
    }
}

struct MainView: View {
    /// Por debajo de este ancho la ventana pasa a modo compacto.
    static let compactWidth: CGFloat = 1200

    @Environment(AppModel.self) private var model

    var body: some View {
        let theme = model.theme
        GeometryReader { geo in
            let compact = geo.size.width < Self.compactWidth
            ZStack(alignment: .trailing) {
                ModernLayout(theme: theme)
                .environment(\.colorScheme, Ink.windowScheme)
                // Con un panel abierto, la mezcla de detrás se desenfoca igual que con los diálogos.
                .blur(radius: model.panel == nil ? 0 : 5)
                // El desenfoque aparece de golpe: animar su radio obliga a recalcularlo en cada fotograma.
                .animation(nil, value: model.panel == nil)

                if let panel = model.panel {
                    Color.black.opacity(0.45)
                        .contentShape(Rectangle())
                        .onTapGesture { model.requestPanel(nil) }
                    // El panel sale por la izquierda, junto a la barra lateral.
                    PanelContainer(panel: panel)
                        // En modo compacto el panel ocupa el 90 %: queda a la vista un trozo del fondo para cerrarlo con un clic.
                        .frame(width: (geo.size.width - Sidebar.width) * (compact ? 0.9 : model.panelExpanded ? 11.0 / 12.0 : panel.widthFraction))
                        .animation(.easeInOut(duration: 0.2), value: model.panelExpanded)
                        .padding(.leading, Sidebar.width)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    Sidebar().environment(\.colorScheme, Ink.windowScheme)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let toast = model.toast {
                    Text(toast)
                        .font(.gl(.callout).weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(model.toastIsError ? AnyShapeStyle(Color.red) : AnyShapeStyle(.regularMaterial), in: Capsule())
                        .foregroundStyle(model.toastIsError ? .white : .primary)
                        .shadow(radius: 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 18)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .environment(\.isCompact, compact)
            .background { Ink.windowBackground.ignoresSafeArea() }
            // Con un diálogo abierto, lo de detrás se desenfoca un poco.
            .blur(radius: model.dialog == nil && model.shareCard == nil && model.coverSong == nil && model.tapTempoSongID == nil ? 0 : 5)
            .overlay {
                if let id = model.tapTempoSongID, let song = model.library.song(id) {
                    TapTempoOverlay(song: song, model: model).id(id).transition(.opacity)
                }
                if let card = model.shareCard {
                    ShareCardOverlay(card: card, model: model).id(card.id).transition(.opacity)
                }
                if let song = model.coverSong {
                    CoverOverlay(song: song, model: model).id(song.id).transition(.opacity)
                }
                if let dialog = model.dialog {
                    DialogOverlay(dialog: dialog, model: model).id(dialog.id).transition(.opacity)
                }
                if let number = model.recording.countdown { RecordingCountdown(number: number).transition(.identity) }
            }
            .animation(.easeOut(duration: 0.16), value: model.dialog?.id)
            .animation(.easeOut(duration: 0.16), value: model.shareCard?.id)
            .animation(.easeOut(duration: 0.16), value: model.coverSong?.id)
            .animation(.easeOut(duration: 0.16), value: model.tapTempoSongID)
            .animation(.easeOut(duration: 0.18), value: model.panel)
            .animation(.easeOut(duration: 0.2), value: model.toast)
            .animation(.easeInOut(duration: 1), value: theme.id)
            .tint(theme.primary)
            .font(.gl(.body))
            // La barra de título acompaña al esquema de la app.
            .preferredColorScheme(Ink.windowScheme)
            // Soltar archivos de audio desde Finder abre "Agregar MP3" con ellos.
            .dropDestination(for: URL.self) { urls, _ in model.importDropped(urls) }
        }
    }
}

struct Sidebar: View {
    static let width: CGFloat = 44
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            item(.library, "asset:IconLibrary", "Biblioteca")
            item(.download, "asset:IconDownload", "Descargar", badge: model.downloads.activeCount)
            item(.addMP3, "asset:IconAddMP3", "Agregar MP3")
            item(.history, "asset:IconHistory", "Historial")
            item(.playlists, "asset:IconPlaylist", "Playlists")
            item(.lyrics, "quote.bubble", "Letra")
            item(.effects, "asset:IconSound", "Efectos de ambiente")
            item(.automations, "asset:IconRobot", "Automatizaciones")
            Spacer()
            // Solo aparece cuando hay algo que arreglar.
            let problems = model.library.missingFiles.count + model.library.untagged.count + model.titleStyle.issues.count + model.library.appleMusic.count
                + model.duplicateGroups.count
            if problems > 0 {
                item(.problems, "asset:IconWarning", "Solución de problemas", badge: problems, color: Color(hex: 0xfbbf24))
            }
            item(.artists, "asset:IconArtists", "Artistas")
            item(.tags, "asset:IconTags", "Etiquetas")
            item(.settings, "asset:IconSettings", "Ajustes")
        }
        .padding(.vertical, 12)
        .frame(width: Sidebar.width)
        .frame(maxHeight: .infinity)
        .background(Ink.windowBackground)
    }

    private func isActive(_ panel: Panel) -> Bool {
        if model.panel == panel { return true }
        if panel == .library, case .wave = model.panel { return true }
        if panel == .library, case .batch = model.panel { return true }
        if panel == .download, case .downloadPlaylist = model.panel { return true }
        if panel == .download, model.panel == .importList { return true }
        return false
    }

    private func item(_ panel: Panel, _ icon: String, _ help: String, badge: Int = 0, color: Color? = nil) -> some View {
        let active = isActive(panel)
        return Button {
            model.requestPanel(active ? nil : panel)
        } label: {
            Group {
                // "asset:Nombre" usa un icono propio del catálogo; el resto son símbolos del sistema.
                if icon.hasPrefix("asset:") {
                    Image(String(icon.dropFirst(6))).resizable().scaledToFit().frame(width: 20, height: 20)
                } else {
                    Image(systemName: icon).font(.system(size: 16))
                }
            }
                .frame(width: 32, height: 32)
                .background(active ? model.theme.primary : .clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(active ? Ink.onAccent : (color ?? Ink.fg.opacity(0.6)))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)").font(.gl(size: 9, weight: .bold)).foregroundStyle(.white)
                            .frame(minWidth: 20, minHeight: 20).background(.red, in: Circle()).offset(x: 8, y: -8)
                    }
                }
        }
        .buttonStyle(.plain)
        .tip(help)
        .accessibilityLabel(help)
    }
}

/// Panel secundario superpuesto, con apariencia estándar de macOS.
struct PanelContainer: View {
    let panel: Panel
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch panel {
            case .library: LibraryPanel()
            case .history: HistoryPanel()
            case .download: DownloadPanel()
            case .addMP3: AddMP3Panel()
            case .playlists: PlaylistsPanel()
            case .artists: ArtistsPanel()
            case .tags: TagsPanel()
            case .settings: SettingsPanel()
            case .problems: ProblemsPanel()
            case .effects: EffectsPanel()
            case .automations: AutomationsPanel()
            case .lyrics: LyricsPanel()
            case .edit(let id): EditPanel(songID: id).id(id)
            case .batch(let ids): BatchEditPanel(songIDs: ids).id(ids)
            case .downloadPlaylist(let list): PlaylistDownloadPanel(listID: list).id(list)
            case .importList: ImportListPanel()
            case .wave(let id): WavePanel(songID: id).id(id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(panel.isWide ? Ink.gray(1) : Ink.gray(0.955))
        // Los paneles van siempre en claro, con controles estándar de macOS; la ventana principal conserva el tema.
        .buttonStyle(PanelButtonStyle())
        .environment(\.colorScheme, Ink.panelScheme)
    }
}

/// Encabezado común de los paneles.
struct PanelHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Text(title).font(.gl(.title2).weight(.semibold))
            Spacer()
            trailing
        }
    }
}

/// Marca el panel como «con cambios sin guardar»: al cerrarlo con Esc, con un clic fuera o desde la barra lateral
/// se pregunta antes de perderlos. Guardar o cancelar con los botones del panel no pregunta.
private struct UnsavedChanges: ViewModifier {
    let dirty: Bool
    let message: String
    @Environment(AppModel.self) private var model
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: dirty ? message : nil, initial: true) { _, value in
                if let value {
                    model.unsaved = (owner, value)
                } else if model.unsaved?.owner == owner {
                    model.unsaved = nil
                }
            }
            .onDisappear { if model.unsaved?.owner == owner { model.unsaved = nil } }
    }
}

extension View {
    func unsavedChanges(_ dirty: Bool, _ message: String) -> some View {
        modifier(UnsavedChanges(dirty: dirty, message: message))
    }
}

extension PanelHeader where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}

/// Botón de los paneles claros: fondo blanco con borde y sombra, para que se lea como botón.
struct PanelButtonStyle: ButtonStyle {
    /// Acción principal del panel: relleno con el color del tema y texto blanco.
    var primary = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, primary: primary) }

    private struct Face: View {
        let configuration: Configuration
        let primary: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
            let text: Color = primary ? Ink.onAccent : (configuration.role == .destructive ? (Ink.panelDark ? Color(hex: 0xf87171) : Color(hex: 0xb91c1c)) : Ink.gray(0.12))
            configuration.label
                .font(.gl(.body).weight(primary ? .semibold : .medium))
                .foregroundStyle(text)
                .lineLimit(1)
                .padding(.horizontal, primary ? 16 : 12)
                .frame(minHeight: 26)
                .background {
                    if primary {
                        shape.fill(.tint).brightness(configuration.isPressed ? -0.12 : hovering && enabled ? 0.06 : 0)
                    } else {
                        shape.fill(configuration.isPressed ? Ink.gray(0.86) : hovering && enabled ? Ink.gray(0.96) : Ink.gray(1))
                    }
                }
                .overlay { if !primary { shape.strokeBorder(Ink.gray(0.68), lineWidth: 1) } }
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}

/// Fondo común de los botones de la ventana principal.
struct DarkButtonBackground<S: InsettableShape>: View {
    let shape: S
    var body: some View {
        shape.fill(Ink.fg.opacity(0.07)).overlay(shape.strokeBorder(Ink.fg.opacity(0.10), lineWidth: 1))
    }
}

/// Botón que actúa mientras se mantiene pulsado. Informa la posición horizontal (0…1) del clic.
struct HoldButton<Label: View>: View {
    var onPress: (Double) -> Void
    var onRelease: () -> Void
    @ViewBuilder var label: Label
    @State private var pressed = false

    var body: some View {
        GeometryReader { geo in
            label
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !pressed else { return }
                        pressed = true
                        onPress(geo.size.width > 0 ? Double(value.startLocation.x / geo.size.width) : 0)
                    }
                    .onEnded { _ in
                        pressed = false
                        onRelease()
                    })
        }
        .accessibilityAddTraits(.isButton)
    }
}
