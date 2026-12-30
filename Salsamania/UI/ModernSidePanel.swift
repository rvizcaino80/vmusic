import SwiftUI

/// Panel a la izquierda de la cola: reloj, canción siguiente,
/// resumen de la sesión y canciones recién sonadas.
struct ModernSidePanel: View {
    static let minWidth: CGFloat = 290

    let theme: ColorScheme11

    var body: some View {
        // El panel queda fijo; solo la lista de recién sonadas se desplaza, en el espacio que sobra.
        VStack(alignment: .leading, spacing: 14) {
            SideClock()
            SideEvent()
            line
            SideUpNext(theme: theme)
            line
            SideSession()
            line
            SideRecent()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ModernCard(line: Ink.cardLine))
    }

    private var line: some View { Rectangle().fill(Ink.cardLine).frame(height: 1) }
}

private enum SideFormat {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_CO")
        f.dateFormat = format
        return f
    }

    static let hour = formatter("h:mm")
    static let period = formatter("a")
    static let day = formatter("EEEE d 'de' MMMM")
    static let time = formatter("h:mm a")

    /// «1 h 25 min» o «25 min».
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

private struct SideTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.gl(.callout).weight(.semibold)).foregroundStyle(Ink.fg.opacity(0.5))
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Reloj

/// Hora actual en grande. Se actualiza al cambiar el minuto.
private struct SideClock: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(SideFormat.hour.string(from: context.date))
                        .font(.gl(size: 44, weight: .semibold).monospacedDigit()).foregroundStyle(Ink.fg)
                    Text(SideFormat.period.string(from: context.date))
                        .font(.gl(size: 16, weight: .medium)).foregroundStyle(Ink.fg.opacity(0.55))
                }
                Text(SideFormat.day.string(from: context.date).capitalizedFirst)
                    .font(.gl(.callout)).foregroundStyle(Ink.fg.opacity(0.55))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hora: \(SideFormat.time.string(from: context.date))")
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Evento

/// Nombre del evento o de la sesión, bajo el reloj. Se cambia con un clic en el nombre o en el lápiz.
private struct SideEvent: View {
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let name = model.sessionName
        Button { model.renameSession() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name.isEmpty ? "Nombrar el evento" : name)
                    .font(.gl(size: name.isEmpty ? 15 : 20, weight: name.isEmpty ? .medium : .semibold))
                    .foregroundStyle(name.isEmpty ? Ink.fg.opacity(0.45) : Ink.fg)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Image(systemName: "pencil").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ink.fg.opacity(hovering || name.isEmpty ? 0.6 : 0.3))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .tip(name.isEmpty ? "Ponle nombre al evento o a la sesión" : "Cambiar el nombre del evento")
        .accessibilityLabel(name.isEmpty ? "Nombrar el evento" : "Evento: \(name). Cambiar el nombre")
    }
}

// MARK: - A continuación

private struct SideUpNext: View {
    let theme: ColorScheme11
    @Environment(AppModel.self) private var model

    var body: some View {
        let mixer = model.mixer
        let deck = mixer.upNextDeck
        VStack(alignment: .leading, spacing: 10) {
            SideTitle(text: "A continuación")
            if let song = deck?.song ?? mixer.queue.first?.song {
                HStack(alignment: .top, spacing: 12) {
                    // Igual que en el deck: la portada se amplía, el título edita y el artista filtra la biblioteca.
                    Button { model.coverSong = song } label: {
                        SmallCover(ytid: song.ytid).frame(width: 64, height: 64)
                    }
                    .buttonStyle(.plain)
                    .tip("Ver la portada en grande")
                    .accessibilityLabel("Ver la portada de \(song.name)")
                    VStack(alignment: .leading, spacing: 3) {
                        Button { model.panel = .edit(song.id) } label: {
                            Text(song.name).font(.gl(.body).weight(.semibold)).foregroundStyle(Ink.fg)
                                .lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .tip("Editar información")
                        HStack(spacing: 5) {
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
                        }
                        .font(.gl(.callout)).foregroundStyle(Ink.fg.opacity(0.6)).lineLimit(1)
                        HStack(spacing: 6) {
                            if let deck {
                                Text(deck.name).font(.gl(size: 11, weight: .bold)).foregroundStyle(Ink.onDeck)
                                    .frame(width: 18, height: 16)
                                    .background(deck.name == "B" ? theme.waveB : theme.waveA, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .accessibilityLabel("Cargada en el deck \(deck.name)")
                            }
                            UpNextStart(mixer: mixer)
                        }
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("No hay más canciones.\nAgrega canciones a la cola.")
                    .font(.gl(.callout)).foregroundStyle(Ink.fg.opacity(0.4))
            }
        }
    }
}

/// Cuánto falta para que empiece la siguiente. Vista aparte: cambia cada segundo.
private struct UpNextStart: View {
    let mixer: Mixer

    private var text: String {
        if mixer.isCrossfading { return "Después de la mezcla" }
        guard let playing = mixer.soundingDeck else { return "Lista para empezar" }
        if mixer.finalDeck != nil { return "No entra: la música para antes" }
        if mixer.autopause { return "En espera por la autopausa" }
        return "Empieza en " + Song.format(seconds: Double(playing.shownUntilNext))
    }

    var body: some View {
        Text(text).font(.gl(.callout).monospacedDigit()).foregroundStyle(Ink.fg.opacity(0.6)).lineLimit(1)
    }
}

// MARK: - Sesión

private struct SideSession: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // El tiempo transcurrido solo necesita refrescarse de vez en cuando.
            TimelineView(.periodic(from: .now, by: 20)) { context in
                row("Tiempo", model.sessionStart.map { SideFormat.span(context.date.timeIntervalSince($0)) } ?? "Sin empezar")
            }
            row("Canciones sonadas", "\(model.sessionPlays.count)")
            row("En cola", "\(model.mixer.queue.count)")
            SessionEnd(mixer: model.mixer)
            ambienceRow
        }
    }

    /// Ambiente activo de la música continua. Es un menú: se puede cambiar desde aquí.
    private var ambienceRow: some View {
        let continuous = model.continuous
        return HStack(spacing: 8) {
            Text("Ambiente").foregroundStyle(Ink.fg.opacity(0.6))
            Spacer(minLength: 0)
            Menu {
                ForEach(continuous.ambiences) { ambience in
                    Button {
                        continuous.activeID = ambience.id
                    } label: {
                        if ambience.id == continuous.activeID { Label(ambience.name, systemImage: "checkmark") } else { Text(ambience.name) }
                    }
                }
                Divider()
                Button("Editar ambientes") {
                    UserDefaults.standard.set("continuous", forKey: "automations.group")
                    model.panel = .automations
                }
            } label: {
                HStack(spacing: 4) {
                    Text(continuous.active.name).foregroundStyle(Ink.fg.opacity(continuous.enabled ? 1 : 0.5))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.fg.opacity(0.5))
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .tip(continuous.enabled ? "Ambiente de la música continua. Clic para cambiarlo."
                                    : "La música continua está apagada: este ambiente se usará cuando la actives o lances una Autosesión.")
            .accessibilityLabel("Ambiente: \(continuous.active.name)")
        }
        .font(.gl(.callout))
        .lineLimit(1)
    }
}

private func row(_ label: String, _ value: String) -> some View {
    HStack(spacing: 8) {
        Text(label).foregroundStyle(Ink.fg.opacity(0.6))
        Spacer(minLength: 0)
        Text(value).foregroundStyle(Ink.fg).monospacedDigit()
    }
    .font(.gl(.callout))
    .lineLimit(1)
    .accessibilityElement(children: .combine)
}

/// Hora estimada de fin de la cola. Vista aparte: depende de la posición de los decks.
private struct SessionEnd: View {
    let mixer: Mixer

    var body: some View {
        row("Fin de la cola", mixer.estimatedEnd.map { SideFormat.time.string(from: $0) } ?? "—")
    }
}

// MARK: - Recién sonadas

private struct SideRecent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Las quince últimas, la más reciente arriba. Se omiten las que se hayan eliminado de la biblioteca.
        let plays = model.sessionPlays.reversed().prefix(15).compactMap { play in
            model.library.song(play.songID).map { (play, $0) }
        }
        VStack(alignment: .leading, spacing: 8) {
            SideTitle(text: "Recién sonadas")
            if plays.isEmpty {
                Text("Aquí aparecen las canciones a medida que terminan de sonar.")
                    .font(.gl(.callout)).foregroundStyle(Ink.fg.opacity(0.4))
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(plays, id: \.0.id) { play, song in
                            RecentRow(song: song, at: play.at)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }
}

private struct RecentRow: View {
    let song: Song
    let at: Date
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            SmallCover(ytid: song.ytid).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(song.name).font(.gl(.callout).weight(.medium)).foregroundStyle(Ink.fg)
                Text("\(SideFormat.time.string(from: at)) · \(song.artistsJoined)")
                    .font(.gl(.caption)).foregroundStyle(Ink.fg.opacity(0.55))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                model.mixer.add([song], mode: .append)
                model.showToast("Agregada al final de la cola")
            } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(Ink.fg)
                    .frame(width: 26, height: 26)
                    .background(DarkButtonBackground(shape: Circle()))
                    .contentShape(Circle())
            }
            .buttonStyle(ModernPressStyle())
            .opacity(hovering ? 1 : 0.55)
            .tip("Volver a poner en la cola")
            .accessibilityLabel("Volver a poner \(song.name) en la cola")
        }
        .onHover { hovering = $0 }
    }
}
