import SwiftUI

// Vistas de la ventana principal: tarjetas planas, decks lado a lado y barra de mezcla.
// El prefijo «Modern» viene de cuando esta interfaz era un tema alternativo al clásico.

/// Distribución de la ventana principal: barra lateral a la izquierda, los dos decks arriba,
/// la barra de mezcla y, debajo, el panel de sesión junto a la cola.
struct ModernLayout: View {
    let theme: ColorScheme11
    @Environment(AppModel.self) private var model
    @Environment(\.isCompact) private var compact

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    ModernDeckView(deck: model.audio.deckA, color: theme.waveA)
                    ModernDeckView(deck: model.audio.deckB, color: theme.waveB)
                }
                ModernMixBar(theme: theme)
                GeometryReader { geo in
                    HStack(spacing: 12) {
                        // El panel ocupa una cuarta parte del ancho, sin bajar de su mínimo. En modo compacto no se muestra.
                        if !compact {
                            ModernSidePanel(theme: theme)
                                .frame(width: max(ModernSidePanel.minWidth, (geo.size.width * 0.25).rounded()))
                        }
                        QueueView()
                            .padding(14)
                            .background(ModernCard(line: Ink.cardLine))
                    }
                }
            }
            .padding(EdgeInsets(top: 14, leading: 4, bottom: 14, trailing: 14))
        }
    }
}

/// Tarjeta plana con borde fino.
struct ModernCard: View {
    var line: Color
    var lineWidth: CGFloat = 1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        shape.fill(Ink.card).overlay(shape.strokeBorder(line, lineWidth: lineWidth))
    }
}

/// Dónde está el disco dentro del deck, para ponerle el gorro de temporada.
private struct DiscBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

/// Deck: portada girando en pequeño, datos de la canción, tiempo restante, onda y controles.
struct ModernDeckView: View {
    let deck: Deck
    let color: Color
    @Environment(AppModel.self) private var model
    @Environment(\.isCompact) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var moment: SeasonMoment?
    @State private var hatSwings = 0

    private var seasonMotion: Bool { model.settings.seasonAnimations && !reduceMotion }
    /// Hay un panel o un diálogo encima y lo de detrás está desenfocado. El fondo animado se quita mientras tanto:
    /// cada copo que se mueve obligaría a recalcular el desenfoque de toda la ventana en cada fotograma.
    private var covered: Bool {
        model.panel != nil || model.dialog != nil || model.shareCard != nil || model.coverSong != nil || model.tapTempoSongID != nil
    }
    private var otherDeck: Deck { deck === model.audio.deckA ? model.audio.deckB : model.audio.deckA }

    /// En Halloween, al empezar una mezcla un murciélago vuela del deck que sale al que entra.
    private func flyBat(outgoing: Bool) {
        guard model.settings.season == .halloween else { return }
        let fromA = (deck === model.audio.deckA) == outgoing
        moment = SeasonMoment(kind: .bat(rightward: fromA, delay: outgoing ? 0 : SeasonAmbienceView.batCrossing))
    }

    private var statusText: String {
        switch deck.status {
        case .empty: return "Vacío"
        case .loading: return "Cargando…"
        case .ready: return "Lista"
        case .playing: return "Sonando"
        case .paused: return "En pausa"
        case .fading: return "Mezclando"
        }
    }

    var body: some View {
        let sounding = deck.status.isSounding
        // Cada canción es su propio contenido: la que termina sale hacia arriba y la siguiente entra
        // desde abajo, de transparente a opaca.
        ZStack {
            DeckFadeOpacity(deck: deck) { content(sounding: sounding) }
                .id(deck.song?.id)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .move(edge: .top).combined(with: .opacity)))
        }
        .padding(16)
        .clipped()
        .frame(maxWidth: .infinity)
        // El deck que suena se distingue por el borde de su color. Mientras sale en la mezcla, ese borde
        // se apaga al ritmo del crossfade, igual que el contenido.
        .background {
            if let season = model.settings.season, seasonMotion, !covered {
                SeasonAmbience(season: season, dark: Ink.windowDark, moment: moment).padding(1.5).allowsHitTesting(false)
            }
        }
        .onChange(of: deck.status) { if deck.status == .fading { flyBat(outgoing: true) } }
        .onChange(of: otherDeck.status) { if otherDeck.status == .fading { flyBat(outgoing: false) } }
        // Confeti al llegar el 1 de enero.
        .onChange(of: model.settings.today) { _, now in
            if model.settings.season == .newYear, Season.isNewYearMidnight(now) { moment = SeasonMoment(kind: .confetti) }
        }
        .background(ModernCard(line: deck.status == .playing ? color : Ink.cardLine, lineWidth: deck.status == .playing ? 1.5 : 1))
        .overlay { FadingDeckBorder(deck: deck, color: color) }
        // Justo antes de entrar, un trozo de ese borde gira cada vez más rápido hasta cerrarlo.
        .overlay { ArmingBorder(deck: deck, other: otherDeck,
                                mixer: model.mixer, color: color) }
        // El gorro va encima de la tarjeta y no dentro: sobresale del disco y del borde del deck.
        .overlayPreferenceValue(DiscBounds.self) { disc in
            if let season = model.settings.season, let disc {
                GeometryReader { geo in
                    let frame = geo[disc]
                    DeckFadeOpacity(deck: deck) { SwingingHat(season: season, size: frame.width, swings: hatSwings).equatable() }
                        .position(x: frame.midX, y: frame.midY)
                }
                .allowsHitTesting(false)
            }
        }
        .onChange(of: deck.status) { if deck.status == .playing && seasonMotion { hatSwings += 1 } }
        .animation(.easeInOut(duration: 0.3), value: deck.status)
        .animation(.easeOut(duration: 0.45), value: deck.song?.id)
        .onHover { hovering = $0 }
    }

    private func content(sounding: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                CDView(cover: deck.cover, zoom: deck.song?.coverZoom ?? 0, color: color, spinning: deck.status == .playing,
                       canEject: deck.canEject, eject: deck.eject,
                       showCover: deck.song.map { song in { model.coverSong = song } }, optionDown: model.isOptionDown)
                    .frame(width: 76, height: 76)
                    .anchorPreference(key: DiscBounds.self, value: .bounds) { $0 }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(deck.name)
                            .font(.gl(size: 14, weight: .bold)).foregroundStyle(Ink.onDeck)
                            .frame(width: 24, height: 22).background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .accessibilityLabel("Deck \(deck.name)")
                        Text(statusText).font(.gl(.callout).weight(.medium))
                            .foregroundStyle(sounding ? color : Ink.fg.opacity(0.55))
                        if deck.status == .loading { ProgressView().controlSize(.small) }
                        if let error = deck.loadError { Text(error).font(.gl(.callout)).foregroundStyle(.red).lineLimit(1) }
                        if !compact { tags }
                    }
                    title
                    artists
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if deck.song != nil { ModernDeckTime(deck: deck) }
            }
            DeckWave(deck: deck, color: color, height: 84)
            if model.settings.lyricsEnabled && model.settings.lyricsInDeck { DeckLyricLine(deck: deck, color: color) }
            HStack(spacing: 10) {
                if deck.song != nil {
                    if !deck.status.isSounding { previewButton }
                    DeckSpeedControl(deck: deck, color: color, baseSpeed: model.settings.baseSpeed)
                    if model.settings.baseSpeed != 0 && !compact {
                        Text("Base \(model.settings.baseSpeed > 0 ? "+" : "")\(model.settings.baseSpeed)")
                            .font(.gl(.callout).weight(.medium)).foregroundStyle(Ink.fg.opacity(0.6))
                            .tip("Velocidad base")
                    }
                    if model.settings.showMixAdjustment { MixBadge(deck: deck, mixer: model.mixer, color: color) }
                }
                Spacer(minLength: 0)
                // Con Opción pulsada y el cursor sobre el deck aparece «Eliminar». Una vez marcada,
                // el aviso se queda a la vista hasta que la canción sale del deck o se cancela.
                if let song = deck.song {
                    let marked = model.pendingDeletion.contains(song.id)
                    if marked || (hovering && model.isOptionDown) { deleteButton(song, marked: marked) }
                }
            }
            .frame(height: 30)
        }
    }

    private func deleteButton(_ song: Song, marked: Bool) -> some View {
        let red = Color(hex: Ink.windowDark ? 0xf87171 : 0xb91c1c)
        return Button { model.toggleDeleteAfterDeck(song) } label: {
            HStack(spacing: 6) {
                Image(systemName: marked ? "xmark" : "trash").font(.system(size: 11, weight: .semibold))
                Text(marked ? "Se eliminará" : "Eliminar").font(.gl(.callout).weight(.medium))
            }
            .foregroundStyle(marked ? Color.white : red)
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(marked ? AnyShapeStyle(Color(hex: 0xb91c1c)) : AnyShapeStyle(red.opacity(0.14))))
            .contentShape(Capsule())
        }
        .buttonStyle(ModernPressStyle())
        .tip(marked ? "Esta canción se eliminará de la biblioteca cuando salga del deck. Clic para cancelarlo."
                    : "Eliminar esta canción de la biblioteca cuando termine de sonar o salga del deck. Su archivo va a la Papelera.")
        .accessibilityLabel(marked ? "Cancelar la eliminación de \(song.name)" : "Eliminar \(song.name) al salir del deck")
    }

    @ViewBuilder private var title: some View {
        if let song = deck.song {
            Button(song.name) { model.panel = .edit(song.id) }
                .buttonStyle(.plain)
                .font(.gl(size: 22, weight: .semibold)).foregroundStyle(Ink.fg)
                .lineLimit(1)
                .tip("Editar información")
        } else {
            Text("Sin canción").font(.gl(size: 22, weight: .semibold)).foregroundStyle(Ink.fg.opacity(0.4))
        }
    }

    /// Etiquetas de la canción en píldoras grises (sin «agregado reciente»), como mucho 3. Un clic abre la
    /// biblioteca con solo esa etiqueta.
    @ViewBuilder private var tags: some View {
        if let song = deck.song {
            let own = song.tags.filter { $0.id != Tag.recentID }
            HStack(spacing: 4) {
                ForEach(own.prefix(3)) { tag in
                    Button {
                        model.library.showOnly(tagID: tag.id)
                        model.panel = .library
                    } label: {
                        Text(tag.name)
                            .font(.gl(size: 11, weight: .medium))
                            .foregroundStyle(Ink.fg.opacity(0.6))
                            .padding(.horizontal, 7).frame(height: 18)
                            .background(Capsule().fill(Ink.fg.opacity(0.08)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .tip("Ver canciones de esta etiqueta")
                }
                if own.count > 3 {
                    Text("+\(own.count - 3)").font(.gl(size: 11, weight: .medium)).foregroundStyle(Ink.fg.opacity(0.45))
                        .tip(own.dropFirst(3).map(\.name).joined(separator: ", "))
                }
            }
            .lineLimit(1)
        }
    }

    @ViewBuilder private var artists: some View {
        if let song = deck.song {
            HStack(spacing: 6) {
                if song.artists.isEmpty {
                    Text("Sin artista")
                } else {
                    ForEach(Array(song.artists.enumerated()), id: \.element.id) { index, artist in
                        Button(artist.name + (index < song.artists.count - 1 ? "," : "")) {
                            model.library.showOnly(artistID: artist.id)
                            model.panel = .library
                        }
                        .buttonStyle(.plain)
                        .tip("Ver canciones de este artista")
                    }
                }
                if let cantante = song.cantante { Label(cantante, systemImage: "music.mic") }
                if let compositor = song.compositor, !song.artists.isEmpty { Text("(\(compositor))").foregroundStyle(Ink.fg.opacity(0.4)) }
            }
            .font(.gl(.body))
            .foregroundStyle(Ink.fg.opacity(0.65))
            .lineLimit(1)
        } else {
            Text("Carga una canción desde la cola").font(.gl(.body)).foregroundStyle(Ink.fg.opacity(0.4)).lineLimit(1)
        }
    }

    private var previewButton: some View {
        let active = model.audio.preview.source == "deck-\(deck.name)"
        return HoldButton(onPress: { _ in
            if let song = deck.song { model.audio.preview.start(song: song, source: "deck-\(deck.name)") }
        }, onRelease: { model.audio.preview.stop() }) {
            Image(systemName: "headphones").font(.system(size: 15)).foregroundStyle(active ? color : Ink.fg)
        }
        .frame(width: 40, height: 30)
        .background(DarkButtonBackground(shape: Capsule()))
        .tip("Mantén pulsado para escuchar en la salida secundaria")
        .accessibilityLabel("Pre-escucha del deck \(deck.name)")
    }
}

/// Ajuste de velocidad del tempo igualado para este deck, en puntos y con el color del deck («Mix −2»).
/// Sale en cuanto se puede calcular: con el deck en espera es el previsto para la próxima mezcla; durante
/// la mezcla es el real, y baja a cero mientras la canción vuelve a su velocidad.
/// Vista aparte: en ese regreso cambia muchas veces por segundo.
private struct MixBadge: View {
    let deck: Deck
    let mixer: Mixer
    let color: Color

    var body: some View {
        // Se ve siempre que haya una mezcla prevista, para que al cambiar la velocidad se note el efecto en vivo.
        switch mixer.mixPreview(for: deck) {
        case .factor(let factor):
            let points = Int(((factor - 1) * 100).rounded())
            Text(points == 0 ? "Mix 0" : "Mix \(points > 0 ? "+" : "−")\(abs(points))")
                .font(.gl(.callout).weight(.semibold)).monospacedDigit()
                .foregroundStyle(points == 0 ? AnyShapeStyle(Ink.fg.opacity(0.5)) : AnyShapeStyle(color))
                .tip(deck.isTempoSynced
                     ? "Tempo igualado: la mezcla está cambiando la velocidad de esta canción y vuelve poco a poco a la suya"
                     : points == 0 ? "Tempo igualado: el tempo ya coincide con el de la que suena; entrará sin cambio de velocidad"
                     : "Tempo igualado: al mezclar, esta canción entrará con este cambio de velocidad para acercarse a la que suena")
                .accessibilityLabel(points == 0 ? "Ajuste de tempo de la mezcla: ninguno" : "Ajuste de tempo de la mezcla: \(points > 0 ? "más" : "menos") \(abs(points))")
        case .outOfRange:
            Text("Mix —").font(.gl(.callout).weight(.semibold)).foregroundStyle(Ink.fg.opacity(0.4))
                .tip("Tempo igualado: los tempos están a más de un 10 % y la mezcla no los igualará. Acerca la velocidad de una de las dos canciones")
                .accessibilityLabel("Tempos demasiado distintos para igualarlos")
        case .missingBPM:
            Text("Mix —").font(.gl(.callout).weight(.semibold)).foregroundStyle(Ink.fg.opacity(0.4))
                .tip("Tempo igualado: falta el tempo (BPM) de alguna de las dos canciones")
                .accessibilityLabel("Falta el tempo de alguna canción")
        case nil:
            EmptyView()
        }
    }
}

/// Anticipo de la entrada del deck: en los últimos segundos antes de la mezcla, un trozo del borde gira
/// alrededor de la tarjeta, cada vez más rápido y más largo, hasta cerrar el borde justo cuando el deck
/// empieza a sonar. Vista aparte: cambia 30 veces por segundo.
private struct ArmingBorder: View {
    let deck: Deck
    let other: Deck
    let mixer: Mixer
    let color: Color
    /// Segundos de anticipo.
    static let window = Deck.fadeNotice
    /// Vueltas que da el trozo.
    static let turns: Double = 3

    /// Cuánto borde se ve (0…1), dónde empieza (vueltas) y su opacidad; nil si no toca.
    private var spin: (fill: Double, phase: Double, opacity: Double)? {
        if deck.status.isLoadedIdle, !mixer.autopause, other.isNearFade, let seconds = other.secondsUntilFade, seconds <= Self.window {
            // Empieza corto y lento, acaba entero y rápido.
            let p = 1 - seconds / Self.window
            return (p, Self.turns * p * p, 1)
        }
        return nil
    }

    var body: some View {
        if let spin {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            let start = spin.phase.truncatingRemainder(dividingBy: 1)
            let length = min(1, 0.08 + 0.92 * pow(spin.fill, 3))
            let end = start + length
            let stroke = StrokeStyle(lineWidth: 1.5, lineCap: .round)
            ZStack {
                shape.trim(from: start, to: min(1, end)).stroke(color, style: stroke)
                // Si el trozo pasa por el punto de inicio del contorno, se dibuja la parte que da la vuelta.
                if end > 1 { shape.trim(from: 0, to: end - 1).stroke(color, style: stroke) }
            }
            .shadow(color: color.opacity(0.6 * spin.fill), radius: 4 * spin.fill)
            .opacity(spin.opacity)
            .allowsHitTesting(false)
        }
    }
}

/// Borde de color del deck que sale: se va apagando al ritmo del crossfade hasta dejar el borde gris.
/// Vista aparte: el avance cambia 30 veces por segundo.
private struct FadingDeckBorder: View {
    let deck: Deck
    let color: Color

    var body: some View {
        if deck.status == .fading {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(color, lineWidth: 1.5)
                .opacity(1 - (deck.fadeProgress ?? 0))
                .allowsHitTesting(false)
        }
    }
}

/// Contenido del deck que se va volviendo transparente al ritmo del crossfade de salida (hasta un 35 %).
/// Vista aparte: el avance cambia 30 veces por segundo y así no se redibuja el deck entero.
private struct DeckFadeOpacity<Content: View>: View {
    let deck: Deck
    @ViewBuilder var content: Content

    var body: some View {
        content.opacity(1 - 0.65 * (deck.fadeProgress ?? 0))
    }
}

/// Tiempo restante en grande y duración debajo. Vista aparte: cambia cada segundo.
private struct ModernDeckTime: View {
    let deck: Deck

    var body: some View {
        // Los números cambian sin animación: `.numericText` los desenfoca y redibuja en cada fotograma, y era
        // lo que más procesador gastaba de toda la ventana mientras sonaba música.
        let remaining = "-" + Song.format(seconds: Double(deck.shownRemaining))
        let fading = deck.status == .fading
        VStack(alignment: .trailing, spacing: 0) {
            Text(remaining)
                .font(.gl(size: 26, weight: .semibold).monospacedDigit())
                .foregroundStyle(fading ? Color.red : Ink.fg)
                .animation(.easeInOut(duration: 0.3), value: fading)
            Text(Song.format(seconds: deck.endMark))
                .font(.gl(.callout).monospacedDigit()).foregroundStyle(Ink.fg.opacity(0.5))
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Faltan \(Song.format(seconds: Double(deck.shownRemaining)))")
    }
}

/// Barra entre los decks y la cola: reproducir o pausar, mezclar ahora, nueva sesión, Autosesión y los ajustes rápidos.
struct ModernMixBar: View {
    let theme: ColorScheme11
    @Environment(AppModel.self) private var model
    /// Ventana en modo compacto: sin los ajustes rápidos de Mezcla y Velocidad base.
    @Environment(\.isCompact) private var windowCompact

    var body: some View {
        // Si la ventana es estrecha, «Mezclar ahora» y «Nueva sesión» se quedan solo con su icono.
        ViewThatFits(in: .horizontal) {
            bar(compact: false)
            bar(compact: true)
        }
        .tint(theme.primary)
    }

    private func bar(compact: Bool) -> some View {
        let mixer = model.mixer
        return HStack(spacing: 12) {
            Button {
                if mixer.isAnySounding { mixer.pause() } else { mixer.play() }
            } label: {
                Image(systemName: mixer.isAnySounding ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(Ink.onAccent)
                    .frame(width: 58, height: 40)
                    .background(theme.primary, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(ModernPressStyle())
            .disabled(mixer.isAnySounding ? !mixer.canPause : !mixer.canPlay)
            .tip(mixer.isAnySounding ? "Pausar" : "Reproducir")
            .accessibilityLabel(mixer.isAnySounding ? "Pausar" : "Reproducir")

            // Con la tecla Opción pulsada el botón pasa a «Saltar ahora»: corta a la siguiente sin crossfade.
            let skip = model.isOptionDown
            Button { if NSEvent.modifierFlags.contains(.option) { mixer.next() } else { mixer.mixNow() } } label: {
                HStack(spacing: 7) {
                    Image(systemName: skip ? "forward.end.fill" : "arrow.left.arrow.right").font(.system(size: 13, weight: .semibold))
                    // Los dos textos ocupan lo mismo: el botón no cambia de ancho al pulsar Opción.
                    if !compact {
                        ZStack {
                            Text("Mezclar").opacity(skip ? 0 : 1)
                            Text("Saltar").opacity(skip ? 1 : 0)
                        }
                        .font(.gl(.body).weight(.medium))
                        .lineLimit(1).fixedSize()
                    }
                }
                .foregroundStyle(Ink.fg)
                .padding(.horizontal, 16).frame(height: 40)
                .background(DarkButtonBackground(shape: Capsule()))
                .contentShape(Capsule())
            }
            .buttonStyle(ModernPressStyle())
            .disabled(!mixer.canNext)
            // Durante la mezcla el botón se va llenando de izquierda a derecha.
            .background(MixFill(mixer: mixer, color: theme.primary))
            .tip("Mezclar: empieza ya el crossfade hacia la siguiente canción. Con ⌥ pulsada, «Saltar»: pasa a la siguiente de golpe, sin crossfade.")
            .accessibilityLabel(skip ? "Saltar" : "Mezclar")

            // «Nueva sesión» y «Autosesión» comparten una sola pieza: las dos sirven para empezar.
            HStack(spacing: 0) {
                Button { model.newSession() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 13, weight: .semibold))
                        if !compact { Text("Nueva sesión").font(.gl(.body).weight(.medium)).lineLimit(1).fixedSize() }
                    }
                    .foregroundStyle(Ink.fg)
                    .padding(.leading, 16).padding(.trailing, 13).frame(height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ModernPressStyle())
                .tip("Nueva sesión: vacía los decks y la cola y reinicia el resumen de la sesión (pide confirmación)")
                .accessibilityLabel("Nueva sesión")

                Rectangle().fill(Ink.fg.opacity(0.14)).frame(width: 1, height: 20)

                Menu {
                    Section("Empezar con el ambiente") {
                        ForEach(model.continuous.ambiences) { ambience in
                            Button {
                                model.automix(ambience.id)
                            } label: {
                                if ambience.id == model.continuous.activeID { Label(ambience.name, systemImage: "checkmark") } else { Text(ambience.name) }
                            }
                        }
                    }
                    Divider()
                    if model.mixer.isPartyActive {
                        Button("Terminar Hora Loca") { model.endParty() }
                    } else {
                        Button(model.party.preparing ? "Preparando Hora Loca…" : "Empezar Hora Loca") { model.startParty() }.disabled(model.party.preparing)
                    }
                    Button("Ajustes de Hora Loca") {
                        UserDefaults.standard.set("party", forKey: "automations.group")
                        model.panel = .automations
                    }
                    Divider()
                    Button("Editar ambientes") {
                        UserDefaults.standard.set("continuous", forKey: "automations.group")
                        model.panel = .automations
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "wand.and.stars").font(.system(size: 13, weight: .semibold))
                        if !compact { Text("Autosesión").font(.gl(.body).weight(.medium)).lineLimit(1).fixedSize() }
                    }
                    .foregroundStyle(Ink.fg)
                    .padding(.leading, 13).padding(.trailing, 16).frame(height: 40)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .tip("Autosesión: empieza una sesión nueva con el ambiente que elijas, con la música sonando sola (pide confirmación)")
                .accessibilityLabel("Autosesión")
            }
            .background(DarkButtonBackground(shape: Capsule()))

            VolumeControl(audio: model.audio, compact: compact)

            Spacer(minLength: 0)

            // Ajustes rápidos: lo que más se toca durante una fiesta, sin abrir Ajustes.
            let settings = model.settings
            if !windowCompact {
            QuickStepper(title: "Mezcla", value: "\(Int(settings.crossfaderTime.rounded())) s", range: 0...10,
                         current: Int(settings.crossfaderTime.rounded()), help: "Duración del crossfade entre canciones") {
                settings.crossfaderTime = Double($0)
            }
            QuickStepper(title: "Velocidad", value: "\(settings.baseSpeed > 0 ? "+" : "")\(settings.baseSpeed)", range: -20...20,
                         current: settings.baseSpeed, help: "Velocidad que se suma a la de cada canción") {
                settings.baseSpeed = $0
            }
            }
            Toggle("Igualar tempo", isOn: Binding(get: { settings.matchTempo }, set: { settings.matchTempo = $0 }))
                .toggleStyle(CheckToggleStyle())
                .foregroundStyle(Ink.fg.opacity(0.85))
                .fixedSize()
                .tip("Durante la mezcla, la canción que entra se acerca al tempo de la que sale")
            Toggle("Autopausa", isOn: Bindable(mixer).autopause)
                .toggleStyle(CheckToggleStyle())
                .foregroundStyle(Ink.fg.opacity(0.85))
                .fixedSize()
                .tip("Al terminar la canción actual no arranca la siguiente")
            Toggle("Música continua", isOn: Bindable(model.continuous).enabled)
                .toggleStyle(CheckToggleStyle())
                .foregroundStyle(Ink.fg.opacity(0.85))
                .fixedSize()
                .tip("Mientras suena música, la cola lleva siempre al final unas canciones del ambiente activo. Lo que añadas a mano queda delante. El número se cambia en Ajustes")
        }
    }
}


/// Volumen propio de Salsamanía en la barra de mezcla. Es el mismo que mueve el control remoto.
private struct VolumeControl: View {
    @Bindable var audio: AudioCore
    let compact: Bool

    var body: some View {
        let percent = Int((audio.volume * 100).rounded())
        HStack(spacing: 8) {
            let silent = audio.isMuted || percent == 0
            Button { audio.isMuted.toggle() } label: {
                Image(systemName: silent ? "speaker.slash.fill" : percent < 50 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(audio.isMuted ? Color.red : Ink.fg.opacity(0.7))
                    .frame(width: 24, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(ModernPressStyle())
            .tip(audio.isMuted ? "Quitar el silencio" : "Silenciar")
            .accessibilityLabel(audio.isMuted ? "Quitar el silencio" : "Silenciar")
            Slider(value: $audio.volume, in: 0...1).controlSize(.small).frame(width: compact ? 80 : 120)
                .opacity(audio.isMuted ? 0.45 : 1)
                .accessibilityLabel("Volumen de Salsamanía")
                .accessibilityValue(audio.isMuted ? "Silenciado" : "\(percent) %")
            Text("\(percent) %").font(.gl(.callout).monospacedDigit()).foregroundStyle(Ink.fg.opacity(audio.isMuted ? 0.3 : 0.6))
                .lineLimit(1).fixedSize().frame(width: 54, alignment: .trailing)
        }
        .padding(.leading, 10).padding(.trailing, 10).frame(height: 40)
        .background(DarkButtonBackground(shape: Capsule()))
        .tip("Volumen de Salsamanía: sube o baja la música y los efectos de la salida principal, sin tocar el volumen del Mac. La pre-escucha no cambia.")
    }
}

/// Relleno del botón «Mezclar ahora» mientras dura el crossfade. Vista aparte: cambia con cada avance.
private struct MixFill: View {
    let mixer: Mixer
    let color: Color

    var body: some View {
        let progress = mixer.audio.decks.compactMap(\.fadeProgress).max()
        GeometryReader { geo in
            Rectangle().fill(color.opacity(0.45)).frame(width: geo.size.width * (progress ?? 0))
        }
        .clipShape(Capsule())
        .opacity(progress == nil ? 0 : 1)
        .accessibilityHidden(true)
    }
}

/// Ajuste numérico compacto de la barra de mezcla: nombre, valor y botones de menos y más.
private struct QuickStepper: View {
    let title: String
    let value: String
    let range: ClosedRange<Int>
    let current: Int
    let help: String
    let set: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.gl(.callout)).foregroundStyle(Ink.fg.opacity(0.6)).lineLimit(1).fixedSize()
            HStack(spacing: 0) {
                button("minus", to: current - 1)
                Text(value).font(.gl(.body).weight(.medium).monospacedDigit()).foregroundStyle(Ink.fg)
                    .lineLimit(1).frame(minWidth: 36)
                button("plus", to: current + 1)
            }
            .frame(height: 34)
            .background(DarkButtonBackground(shape: Capsule()))
        }
        .tip(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            let target = direction == .increment ? current + 1 : current - 1
            if range.contains(target) { set(target) }
        }
    }

    private func button(_ icon: String, to target: Int) -> some View {
        Button { set(target) } label: {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(Ink.fg)
                .frame(width: 30, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(ModernPressStyle())
        .disabled(!range.contains(target))
    }
}

/// Botón de la ventana principal: se encoge un poco al pulsar y se atenúa si está desactivado.
struct ModernPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// Miniatura de portada para las filas de la cola. Se lee fuera del hilo principal.
struct SmallCover: View {
    let ytid: String
    @State private var image: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            shape.fill(Ink.fg.opacity(0.08))
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").font(.system(size: 12)).foregroundStyle(Ink.fg.opacity(0.35))
            }
        }
        .clipShape(shape)
        // Se vuelve a leer si cambia la canción de la fila o si se guardó alguna portada.
        .task(id: "\(ytid)#\(CoverRevision.shared.value)") {
            let id = ytid
            image = await Task.detached(priority: .utility) { CoverStore.shared.thumbnail(ytid: id) }.value
        }
        .accessibilityHidden(true)
    }
}
