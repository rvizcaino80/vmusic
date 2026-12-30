import SwiftUI
import AppKit

// MARK: - Casilla redondeada

/// Casilla de verificación propia: cuadro redondeado que se rellena con el color del tema.
struct CheckMark: View {
    let isOn: Bool
    var size: CGFloat = 18

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.33, style: .continuous)
        ZStack {
            shape.fill(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.04)))
            shape.strokeBorder(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.32)), lineWidth: 1.5)
            Image(systemName: "checkmark")
                .font(.system(size: size * 0.58, weight: .bold))
                .foregroundStyle(Ink.onAccent)
                .scaleEffect(isOn ? 1 : 0.3)
                .opacity(isOn ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: isOn)
    }
}

/// Estilo de Toggle que usa la casilla redondeada.
struct CheckToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                CheckMark(isOn: configuration.isOn)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

// MARK: - Ayuda emergente

/// Ventana flotante que muestra la ayuda junto al cursor, con el estilo de la app.
final class TooltipWindow {
    static let shared = TooltipWindow()

    private var panel: NSPanel?
    private var controller: NSViewController?
    private var monitor: Any?
    private var owner: UUID?

    private struct Bubble: View {
        let text: String

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            Text(text)
                .font(.gl(.body))
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .lineSpacing(2)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(shape.fill(Color(white: 0.11)))
                .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 1))
                // Margen para que la sombra de la ventana no recorte el borde.
                .padding(4)
        }
    }

    func show(_ text: String, owner: UUID) {
        watchInteractions()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        self.owner = owner
        // El ancho máximo es 340; el alto sale de cuántas líneas ocupe el texto con ese ancho.
        let controller = NSHostingController(rootView: Bubble(text: text))
        // Sin opciones de tamaño: la vista no debe pedirle a la ventana que recalcule sus límites.
        // Con ellas, AppKit lanzaba una excepción ("needs another Update Constraints pass") y la app se cerraba.
        controller.sizingOptions = []
        let fitted = controller.sizeThatFits(in: CGSize(width: 340, height: 600))
        let size = CGSize(width: ceil(fitted.width), height: ceil(fitted.height))
        // La vista de SwiftUI va dentro de un contenedor normal, con tamaño fijo y sin restricciones automáticas.
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        let hosted = controller.view
        hosted.translatesAutoresizingMaskIntoConstraints = true
        hosted.autoresizingMask = []
        hosted.frame = container.bounds
        container.addSubview(hosted)
        panel.contentView = container
        self.controller = controller
        // Debajo y a la derecha del cursor, sin salirse de la pantalla.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = NSPoint(x: mouse.x + 10, y: mouse.y - size.height - 14)
        if origin.y < screen.minY { origin.y = mouse.y + 16 }
        origin.x = min(max(screen.minX + 4, origin.x), screen.maxX - size.width - 4)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.alphaValue = 0
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    /// Cuenta los clics, teclas y desplazamientos. Una ayuda que estaba esperando para aparecer se
    /// descarta si entretanto hubo alguno: así no sale encima del menú que acaba de abrirse con el clic.
    private(set) var interactions = 0

    /// Vigila desde el arranque cualquier clic, tecla o desplazamiento: oculta la ayuda visible y anula las pendientes.
    func watchInteractions() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            self?.interactions += 1
            self?.hide()
            return event
        }
    }

    func hide(owner: UUID? = nil) {
        if let owner, owner != self.owner { return }
        self.owner = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        controller = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }
}

private struct TipModifier: ViewModifier {
    let text: String
    @State private var id = UUID()
    @State private var pending: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                pending?.cancel()
                pending = nil
                guard inside, !text.isEmpty else {
                    TooltipWindow.shared.hide(owner: id)
                    return
                }
                TooltipWindow.shared.watchInteractions()
                let seen = TooltipWindow.shared.interactions
                let work = DispatchWorkItem {
                    // Si se pulsó algo mientras esperaba (por ejemplo, el propio control), ya no se muestra.
                    guard TooltipWindow.shared.interactions == seen else { return }
                    TooltipWindow.shared.show(text, owner: id)
                }
                pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
            }
            .onDisappear {
                pending?.cancel()
                TooltipWindow.shared.hide(owner: id)
            }
            .accessibilityHint(text)
    }
}

extension View {
    /// Ayuda emergente con el estilo de la app (sustituye al tooltip del sistema).
    /// Aparece al dejar el cursor sobre el propio control: se usa en la ventana principal y,
    /// en los paneles, solo para nombrar botones que son un icono o un segmento.
    func tip(_ text: String) -> some View { modifier(TipModifier(text: text)) }

    /// Ayuda de los paneles: un icono de interrogación junto al control, que muestra el texto al pasar el cursor.
    func helpTip(_ text: String) -> some View {
        HStack(spacing: 6) {
            self.accessibilityHint(text)
            if !text.isEmpty { HelpIcon(text: text) }
        }
    }
}

/// Icono de ayuda de los paneles. Muestra su texto en cuanto el cursor entra, sin espera.
struct HelpIcon: View {
    let text: String
    @State private var id = UUID()
    @State private var hovering = false

    var body: some View {
        Image("IconHelp").resizable().scaledToFit().frame(width: 15, height: 15)
            .foregroundStyle(Ink.gray(hovering ? 0.25 : 0.55))
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { TooltipWindow.shared.show(text, owner: id) } else { TooltipWindow.shared.hide(owner: id) }
            }
            .onDisappear { TooltipWindow.shared.hide(owner: id) }
            .accessibilityElement()
            .accessibilityLabel("Ayuda")
            .accessibilityValue(text)
    }
}

// MARK: - Campos y selectores de los paneles

/// Caja común de campos de texto y selectores: fondo blanco, borde y esquinas redondeadas.
struct InputBox: ViewModifier {
    var focused = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        content
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(shape.fill(Ink.gray(1)))
            .overlay(shape.strokeBorder(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(0.70)), lineWidth: focused ? 2 : 1))
    }
}

/// Campo de texto con la caja común. Resalta el borde con el color del tema al escribir.
struct InputField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(Ink.gray(0.55)))
            .textFieldStyle(.plain)
            .labelsHidden()
            .multilineTextAlignment(.leading)
            .foregroundStyle(Ink.gray(0.1))
            .focused($focused)
            .onSubmit(onSubmit)
            .frame(maxWidth: .infinity)
            .modifier(InputBox(focused: focused))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .accessibilityLabel(placeholder)
    }
}

/// Fila de formulario: etiqueta a la izquierda y campo de texto a la derecha.
struct FormField: View {
    /// Ancho máximo común de los campos de un formulario, para que queden alineados.
    static let width: CGFloat = 340

    let label: String
    @Binding var text: String
    var placeholder: String = ""

    var body: some View {
        // Etiqueta centrada en vertical respecto al campo.
        HStack(alignment: .center, spacing: 12) {
            Text(label)
            Spacer(minLength: 8)
            InputField(placeholder: placeholder.isEmpty ? label : placeholder, text: $text).frame(maxWidth: FormField.width)
        }
    }
}

/// Selector desplegable con la caja común.
struct InputPicker<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value

    var body: some View {
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection { Label(option.label, systemImage: "checkmark") } else { Text(option.label) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(options.first { $0.value == selection }?.label ?? "Seleccionar").foregroundStyle(Ink.gray(0.1)).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.gray(0.45))
            }
            .modifier(InputBox())
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 280)
    }
}

/// Editor de notas con la caja común.
struct NoteEditor: View {
    @Binding var text: String
    var height: CGFloat
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        TextEditor(text: $text)
            .font(.gl(.body))
            .foregroundStyle(Ink.gray(0.1))
            .multilineTextAlignment(.leading)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .focused($focused)
            .padding(.horizontal, 5).padding(.vertical, 7)
            .frame(height: height)
            .background(shape.fill(Ink.gray(1)))
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Opcional").foregroundStyle(Ink.gray(0.55)).padding(.horizontal, 10).padding(.vertical, 7).allowsHitTesting(false)
                }
            }
            .overlay(shape.strokeBorder(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(Ink.gray(0.70)), lineWidth: focused ? 2 : 1))
            .accessibilityLabel("Nota")
    }
}

// MARK: - Grupo de botones

/// Varios botones unidos en una sola pieza (paneles claros). Usar `GroupLabel` y `GroupDivider` dentro.
struct ButtonGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        HStack(spacing: 0) { content }
            .buttonStyle(GroupButtonStyle())
            .background(shape.fill(Ink.gray(1)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Ink.gray(0.68), lineWidth: 1))
    }
}

struct GroupLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12))
            .lineLimit(1).fixedSize().padding(.horizontal, 11).frame(height: 26).contentShape(Rectangle())
    }
}

/// Etiqueta de un grupo que funciona como pestañas: la elegida se rellena con el color de acento.
struct TabLabel: View {
    let title: String
    let selected: Bool

    init(_ title: String, selected: Bool) {
        self.title = title
        self.selected = selected
    }

    var body: some View {
        Text(title).font(.gl(.body).weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? Ink.onAccent : Ink.gray(0.3))
            .lineLimit(1).fixedSize().padding(.horizontal, 13).frame(height: 26)
            .background(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear))
            .contentShape(Rectangle())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct GroupDivider: View {
    var body: some View { Rectangle().fill(Ink.gray(0.70)).frame(width: 1, height: 16) }
}

/// Botón dentro de un grupo: se oscurece al pasar el cursor y al pulsar; atenuado si está desactivado.
struct GroupButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .opacity(enabled ? 1 : 0.4)
                .background(Color.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.14 : hovering ? 0.06 : 0))
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Distribución en líneas

/// Coloca los elementos uno tras otro y salta de línea cuando no caben.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (positions: [CGPoint], size: CGSize) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (positions, CGSize(width: maxX, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(subviews, width: bounds.width)
        for (subview, point) in zip(subviews, result.positions) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
}

// MARK: - Diálogo de la app

/// Diálogo centrado con el estilo de los paneles. Esc cancela y Enter ejecuta la acción principal.
struct DialogOverlay: View {
    let dialog: AppDialog
    let model: AppModel
    @State private var text = ""
    @State private var checked = false
    @FocusState private var typing: Bool

    /// Hay que escribir algo para aceptar: el diálogo tiene campo de texto y no admite dejarlo vacío.
    private var needsText: Bool { dialog.placeholder != nil && !dialog.allowsEmpty }
    private var stacked: Bool { dialog.actions.count > 1 }

    var body: some View {
        ZStack {
            Color.black.opacity(0.38).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.dialog = nil }
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(dialog.title).font(.gl(.title3).weight(.semibold)).foregroundStyle(Ink.gray(0.1))
                        .fixedSize(horizontal: false, vertical: true)
                    if let message = dialog.message {
                        Text(message).foregroundStyle(Ink.gray(0.4)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let placeholder = dialog.placeholder {
                    InputField(placeholder: placeholder, text: $text, onSubmit: { runPrimary() })
                        .focused($typing)
                }
                if let check = dialog.check {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(check.label, isOn: $checked).toggleStyle(CheckToggleStyle())
                        if !checked, let note = check.offNote {
                            Text(note).font(.gl(.callout)).foregroundStyle(Ink.gray(0.4)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if stacked {
                    // Varias opciones: una debajo de otra, a todo el ancho.
                    VStack(spacing: 8) {
                        ForEach(dialog.actions) { action in button(action).frame(maxWidth: .infinity) }
                        Button { model.dialog = nil } label: { Text(dialog.cancelTitle).frame(maxWidth: .infinity) }
                    }
                    .padding(.top, 2)
                } else {
                    HStack(spacing: 8) {
                        Spacer()
                        Button(dialog.cancelTitle) { model.dialog = nil }
                        ForEach(dialog.actions) { action in button(action) }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(22)
            .frame(width: 400)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Ink.gray(1)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
            .font(.gl(.body))
            .buttonStyle(PanelButtonStyle())
            .tint(model.theme.primary)
            .environment(\.colorScheme, Ink.panelScheme)
        }
        .onAppear {
            text = dialog.initialText
            checked = dialog.check?.isOn ?? false
            typing = dialog.placeholder != nil
        }
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder private func button(_ action: AppDialog.Action) -> some View {
        let label = Text(action.title).frame(maxWidth: stacked ? .infinity : nil)
        if action.destructive {
            Button { run(action) } label: { label }
                .buttonStyle(PanelButtonStyle(primary: true)).tint(Color(hex: 0xdc2626))
                .keyboardShortcut(.defaultAction)
                .disabled(needsText && text.trimmed.isEmpty)
        } else if action.primary {
            Button { run(action) } label: { label }
                .buttonStyle(PanelButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(needsText && text.trimmed.isEmpty)
        } else {
            Button { run(action) } label: { label }
        }
    }

    private func run(_ action: AppDialog.Action) {
        let value = text.trimmed
        dialog.check?.isOn = checked
        model.dialog = nil
        action.run(value)
    }

    private func runPrimary() {
        guard let action = dialog.actions.first(where: { $0.primary || $0.destructive }), !(needsText && text.trimmed.isEmpty) else { return }
        run(action)
    }
}

/// Portada de una canción en grande, con su título y artistas. Esc, V o un clic en cualquier parte la cierran.
struct CoverOverlay: View {
    let song: Song
    let model: AppModel
    @State private var image: NSImage?
    @State private var loaded = false

    var body: some View {
        GeometryReader { geo in
            let side = max(200, min(geo.size.width - 80, geo.size.height - 150, 900))
            ZStack {
                Color.black.opacity(0.75).ignoresSafeArea()
                VStack(spacing: 14) {
                    if let image {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                            .frame(maxWidth: side, maxHeight: side)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
                            .accessibilityLabel("Portada de \(song.name)")
                    } else if loaded {
                        VStack(spacing: 10) {
                            Image(systemName: "photo").font(.system(size: 56, weight: .light))
                            Text("Esta canción no tiene portada")
                        }
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: min(side, 360), height: min(side, 360))
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.08)))
                    }
                    VStack(spacing: 4) {
                        Text(song.name).font(.gl(size: 20, weight: .bold)).foregroundStyle(.white)
                        if !song.artistsJoined.isEmpty {
                            Text(song.artistsJoined).font(.gl(.body)).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .multilineTextAlignment(.center).lineLimit(2)
                    .frame(maxWidth: side)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.coverSong = nil }
        .task(id: song.ytid) {
            image = model.coverPreview ?? CoverStore.shared.image(ytid: song.ytid)
            loaded = true
        }
    }
}

/// Ventana con la tarjeta de una canción o de un efecto, para copiarla y pegarla en un chat. Esc o un clic fuera la cierran.
struct ShareCardOverlay: View {
    let card: ShareCard
    let model: AppModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.shareCard = nil }
            VStack(spacing: 16) {
                Image(nsImage: card.image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 440, height: 440)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityLabel("Tarjeta de \(card.title)")
                Text("Cópiala y pégala en el chat. Quien la reciba la suelta en su Salsamanía, o la copia y la pega ahí.")
                    .foregroundStyle(Ink.gray(0.4)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cerrar") { model.shareCard = nil }
                    Button("Copiar") { model.copyShareCard() }
                        .buttonStyle(PanelButtonStyle(primary: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 484)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Ink.gray(1)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
            .font(.gl(.body))
            .buttonStyle(PanelButtonStyle())
            .tint(model.theme.primary)
            .environment(\.colorScheme, Ink.panelScheme)
        }
        .accessibilityAddTraits(.isModal)
    }
}

/// Botón para escuchar un vídeo sin descargarlo, por la salida secundaria. Otro clic lo detiene.
struct ListenButton: View {
    let videoID: String
    let title: String
    let model: AppModel
    /// Con texto («Escuchar») además del icono.
    var labeled = false

    var body: some View {
        let preview = model.streamPreview
        let playing = preview.playingID == videoID
        let loading = preview.loadingID == videoID
        Button { preview.toggle(videoID) } label: {
            HStack(spacing: 6) {
                Group {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: playing ? "stop.fill" : "play.fill")
                    }
                }
                .frame(width: 16, height: 16)
                if labeled { Text(loading ? "Preparando…" : playing ? "Detener" : "Escuchar") }
            }
        }
        .tip(loading ? "Preparando el audio… (clic para cancelar)" : playing ? "Detener" : "Escuchar sin descargar. Suena por la salida secundaria.")
        .accessibilityLabel(playing || loading ? "Detener la escucha" : "Escuchar \(title)")
    }
}

/// Etiqueta pequeña para datos informativos (tempo, tonalidad…).
struct InfoBadge: View {
    let text: String

    var body: some View {
        Text(text).font(.gl(.body).weight(.semibold)).monospacedDigit()
            .foregroundStyle(Ink.gray(0.15))
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(Ink.gray(0.90)))
            .overlay(Capsule().strokeBorder(Ink.gray(0.78), lineWidth: 1))
    }
}
