import SwiftUI

/// Calendario de canciones: se eligen unas fechas y se les añaden canciones, que la app solo pondrá por su cuenta en ellas.
struct CalendarView: View {
    let model: AppModel
    /// Primer día del mes a la vista.
    @State private var month = CalendarView.firstOfMonth(Date())
    /// Días elegidos, con su año: así un rango puede pasar de diciembre a enero.
    @State private var first: Date?
    @State private var last: Date?
    /// Fechas que se están cambiando (nil si no se cambia ninguna).
    @State private var editing: Int64?
    @State private var picking = false
    @State private var pickingRule: Int64?
    @State private var expanded: Set<Int64> = []

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "es")
        // Las semanas empiezan en lunes.
        calendar.firstWeekday = 2
        return calendar
    }()

    private static func firstOfMonth(_ date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    private var songCalendar: SongCalendar { model.calendar }
    private var start: Int? { first.map { DateRule.day(of: $0, in: Self.calendar) } }
    private var end: Int? { (last ?? first).map { DateRule.day(of: $0, in: Self.calendar) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("La música continua, la Autosesión y las secuencias solo eligen estas canciones en sus fechas, todos los años. A mano puedes ponerlas siempre.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    monthHeader
                    grid
                    Rectangle().fill(Ink.gray(0.84)).frame(height: 1)
                    footer
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.gray(0.925)))
                if songCalendar.rules.isEmpty {
                    Text("Todavía no hay canciones con fechas: todas pueden sonar todo el año.").foregroundStyle(.secondary)
                } else {
                    Text("Canciones con fechas").font(.gl(.headline)).padding(.top, 4)
                    ForEach(songCalendar.rules) { rule in card(rule) }
                }
            }
        }
        .onDisappear { model.calendarSongs = nil }
    }

    // MARK: - Mes

    private var monthHeader: some View {
        let parts = Self.calendar.dateComponents([.year, .month], from: month)
        return HStack(spacing: 8) {
            Text("\(DateRule.months[(parts.month ?? 1) - 1].capitalized) \(String(parts.year ?? 0))").font(.gl(.headline))
            Spacer()
            ButtonGroup {
                Button { step(-1) } label: { GroupLabel("‹") }.accessibilityLabel("Mes anterior")
                GroupDivider()
                Button { month = Self.firstOfMonth(Date()) } label: { GroupLabel("Hoy") }
                GroupDivider()
                Button { step(1) } label: { GroupLabel("›") }.accessibilityLabel("Mes siguiente")
            }
        }
    }

    private func step(_ months: Int) {
        month = Self.calendar.date(byAdding: .month, value: months, to: month) ?? month
    }

    private var grid: some View {
        let count = Self.calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        let blanks = (Self.calendar.component(.weekday, from: month) - Self.calendar.firstWeekday + 7) % 7
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
        // Siempre seis semanas: al cambiar de mes no se mueve lo de abajo.
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(["L", "M", "X", "J", "V", "S", "D"], id: \.self) { name in
                Text(name).font(.gl(.callout).weight(.medium)).foregroundStyle(Ink.gray(0.5)).frame(height: 18).accessibilityHidden(true)
            }
            ForEach(0..<42, id: \.self) { index in
                let offset = index - blanks
                if offset >= 0, offset < count, let date = Self.calendar.date(byAdding: .day, value: offset, to: month) {
                    dayButton(date, number: offset + 1)
                } else {
                    Color.clear.frame(height: 30)
                }
            }
        }
    }

    private func dayButton(_ date: Date, number: Int) -> some View {
        let isEdge = date == first || date == last
        let isInside = first.map { date > $0 } ?? false && last.map { date < $0 } ?? false
        let marked = songCalendar.rules.contains { $0.contains(date) }
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { choose(date) } label: {
            Text("\(number)").font(.gl(.body).weight(isEdge || marked ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(isEdge ? Ink.onAccent : Ink.gray(0.12))
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(shape.fill(isEdge ? AnyShapeStyle(.tint) : isInside ? AnyShapeStyle(model.theme.primary.opacity(0.22)) : AnyShapeStyle(Ink.gray(1))))
                .overlay(shape.strokeBorder(Self.calendar.isDateInToday(date) ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 1.5))
                // Un punto marca los días en los que hay canciones con fechas.
                .overlay(alignment: .bottom) {
                    if marked { Circle().fill(isEdge ? AnyShapeStyle(Ink.onAccent) : AnyShapeStyle(.tint)).frame(width: 4, height: 4).padding(.bottom, 3) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(DateRule.label(start: DateRule.day(of: date, in: Self.calendar), end: DateRule.day(of: date, in: Self.calendar))
                            + (marked ? ", con canciones" : ""))
        .accessibilityAddTraits(isEdge || isInside ? .isSelected : [])
    }

    /// Primer clic: un día. Segundo clic en uno posterior: el rango hasta él. Otro clic empieza de nuevo.
    private func choose(_ date: Date) {
        if let first, last == nil, date > first, let limit = Self.calendar.date(byAdding: .year, value: 1, to: first), date < limit {
            last = date
        } else if first == date, last == nil {
            first = nil
        } else {
            first = date
            last = nil
        }
    }

    // MARK: - Fechas elegidas

    @ViewBuilder private var footer: some View {
        let label = start.flatMap { start in end.map { DateRule.label(start: start, end: $0) } }
        if let editing, let rule = songCalendar.rules.first(where: { $0.id == editing }) {
            pending("Nuevas fechas para «\(rule.label)»", label: label, cancel: { self.editing = nil }) { start, end in
                songCalendar.move(rule, start: start, end: end)
                self.editing = nil
            }
        } else if let ids = model.calendarSongs {
            let songs = ids.compactMap { model.library.song($0) }
            pending("Fechas para " + (songs.count == 1 ? "«\(songs[0].name)»" : "\(songs.count) canciones"), label: label,
                    cancel: { model.calendarSongs = nil }) { start, end in
                songCalendar.add(ids, start: start, end: end)
                model.calendarSongs = nil
            }
        } else {
            HStack(spacing: 8) {
                if let label {
                    Text(label).font(.gl(.body).weight(.semibold))
                } else {
                    Text("Elige un día, o el primero y el último de un rango.").foregroundStyle(Ink.gray(0.4))
                }
                Spacer(minLength: 8)
                Button("Añadir canciones") { picking = true }
                    .buttonStyle(PanelButtonStyle(primary: true)).disabled(label == nil)
                    .popover(isPresented: $picking, arrowEdge: .bottom) {
                        if let start, let end { SongPopover(model: model, start: start, end: end) }
                    }
            }
        }
    }

    /// Pie del calendario mientras espera fechas para algo concreto.
    private func pending(_ title: String, label: String?, cancel: @escaping () -> Void, save: @escaping (Int, Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.gl(.body).weight(.semibold)).lineLimit(2)
            HStack(spacing: 8) {
                Text(label ?? "Elige un día, o el primero y el último de un rango.").foregroundStyle(Ink.gray(label == nil ? 0.4 : 0.12))
                Spacer(minLength: 8)
                Button("Cancelar", action: cancel)
                Button("Guardar") {
                    guard let start, let end else { return }
                    save(start, end)
                    first = nil
                    last = nil
                }
                .buttonStyle(PanelButtonStyle(primary: true)).disabled(label == nil)
            }
        }
    }

    // MARK: - Tarjetas

    private func card(_ rule: DateRule) -> some View {
        let songs = rule.songIDs.compactMap { model.library.song($0) }
        let limit = 5
        let isExpanded = expanded.contains(rule.id)
        let today = rule.contains(Date())
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(rule.label).font(.gl(.body).weight(.semibold)).foregroundStyle(Ink.gray(0.12))
                Text((songs.count == 1 ? "1 canción" : "\(songs.count) canciones") + (songs.count == 1 ? (today ? " · hoy puede sonar" : " · hoy no suena sola") : (today ? " · hoy pueden sonar" : " · hoy no suenan solas")))
                    .font(.gl(.callout)).foregroundStyle(today ? Ink.success : Ink.gray(0.5))
            }
            HStack(spacing: 8) {
                Button("Añadir canciones") { pickingRule = rule.id }
                    .popover(isPresented: Binding(get: { pickingRule == rule.id }, set: { if !$0 { pickingRule = nil } }), arrowEdge: .bottom) {
                        SongPopover(model: model, start: rule.start, end: rule.end)
                    }
                Button("Cambiar fechas") { edit(rule) }
                Button("Eliminar") { delete(rule) }
            }
            ForEach(isExpanded ? songs : Array(songs.prefix(limit))) { song in
                HStack(spacing: 8) {
                    SmallCover(ytid: song.ytid).frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(song.name).foregroundStyle(Ink.gray(0.12))
                        Text(song.artistsJoined).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 8)
                    Button { songCalendar.remove([song.id], from: rule.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.gray(0.45))
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).tip("Quitar de estas fechas").accessibilityLabel("Quitar \(song.name) de estas fechas")
                }
            }
            if songs.count > limit {
                Button(isExpanded ? "Ver menos" : "Ver las \(songs.count)") {
                    if isExpanded { expanded.remove(rule.id) } else { expanded.insert(rule.id) }
                }
            }
            Toggle("Incluir la madrugada siguiente", isOn: Binding(get: { rule.overnight }, set: { songCalendar.setOvernight($0, for: rule.id) }))
                .toggleStyle(CheckToggleStyle())
                .helpTip("Para fiestas que pasan de medianoche: estas canciones pueden seguir sonando hasta las 6 de la mañana del día siguiente. Sin marcar, dejan de elegirse a las 12 de la noche.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
    }

    /// Lleva las fechas al calendario para cambiarlas.
    private func edit(_ rule: DateRule) {
        model.calendarSongs = nil
        editing = rule.id
        let year = Self.calendar.component(.year, from: Date())
        func date(_ day: Int, _ year: Int) -> Date? {
            Self.calendar.date(from: DateComponents(year: year, month: day / 100, day: day % 100))
        }
        first = date(rule.start, year)
        last = rule.start == rule.end ? nil : date(rule.end, rule.end < rule.start ? year + 1 : year)
        if let first { month = Self.firstOfMonth(first) }
    }

    private func delete(_ rule: DateRule) {
        model.confirm(title: "¿Eliminar las fechas «\(rule.label)»?",
                      message: "Sus canciones no se borran de la biblioteca: vuelven a poder sonar solas cualquier día.",
                      confirm: "Eliminar", destructive: true) { songCalendar.delete(rule.id) }
    }
}

/// Buscador para añadir canciones a unas fechas. Cada clic añade o quita, sin cerrar la lista.
private struct SongPopover: View {
    let model: AppModel
    let start: Int
    let end: Int
    @State private var query = ""
    @State private var hovered: Int64?
    @FocusState private var searching: Bool

    /// Busca por título, artista o etiqueta.
    private var matches: [Song] {
        let words = query.normalizedForSearch.split(separator: " ")
        guard !words.isEmpty else { return model.library.songs }
        return model.library.songs.filter { song in
            let text = song.searchKey + " " + song.tags.map(\.name).joined(separator: " ").normalizedForSearch
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        let matches = matches
        let rule = model.calendar.rule(start: start, end: end)
        let chosen = Set(rule?.songIDs ?? [])
        let dates = Dictionary(model.calendar.rules.flatMap { rule in rule.songIDs.map { ($0, rule.label) } }, uniquingKeysWith: { first, _ in first })
        // Añadir en bloque respeta las que ya tienen otras fechas; una a una sí se pueden cambiar.
        let missing = matches.filter { dates[$0.id] == nil }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.gray(0.5))
                TextField("Buscar canción, artista o etiqueta", text: $query,
                          prompt: Text("Buscar canción, artista o etiqueta").foregroundStyle(Ink.gray(0.55)))
                    .textFieldStyle(.plain).foregroundStyle(Ink.gray(0.1)).focused($searching)
                    // Enter solo actúa cuando no hay duda de cuál es.
                    .onSubmit { if matches.count == 1 { toggle(matches[0], chosen: chosen, rule: rule) } }
            }
            .padding(.horizontal, 14).frame(height: 44)
            Rectangle().fill(Ink.gray(0.88)).frame(height: 1)
            if matches.isEmpty {
                Text("Ninguna canción coincide").foregroundStyle(Ink.gray(0.5)).frame(maxWidth: .infinity).frame(height: 320)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matches) { song in row(song, chosen: chosen, rule: rule, other: chosen.contains(song.id) ? nil : dates[song.id]) }
                    }
                    .padding(6)
                }
                .frame(height: 320)
            }
            Rectangle().fill(Ink.gray(0.88)).frame(height: 1)
            HStack {
                Text(DateRule.label(start: start, end: end)).foregroundStyle(Ink.gray(0.45)).lineLimit(1)
                Spacer(minLength: 8)
                if !query.trimmed.isEmpty, missing.count > 1 {
                    Button("Añadir las \(missing.count)") { model.calendar.add(missing.map(\.id), start: start, end: end) }
                        .buttonStyle(PanelButtonStyle())
                }
            }
            .padding(.horizontal, 14).frame(height: 44)
        }
        .font(.gl(.body))
        .frame(width: 400)
        .background(Ink.gray(1))
        .presentationBackground(Ink.gray(1))
        .environment(\.colorScheme, Ink.panelScheme)
        .tint(model.theme.primary)
        .onAppear { searching = true }
    }

    private func row(_ song: Song, chosen: Set<Int64>, rule: DateRule?, other: String?) -> some View {
        Button { toggle(song, chosen: chosen, rule: rule) } label: {
            HStack(spacing: 10) {
                CheckMark(isOn: chosen.contains(song.id))
                VStack(alignment: .leading, spacing: 0) {
                    Text(song.name).foregroundStyle(Ink.gray(0.1))
                    Text(song.artistsJoined).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if let other { Text(other).font(.gl(.callout)).foregroundStyle(Ink.gray(0.5)).lineLimit(1) }
            }
            .padding(.horizontal, 10).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovered == song.id ? model.theme.primary.opacity(0.14) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? song.id : (hovered == song.id ? nil : hovered) }
        .accessibilityAddTraits(chosen.contains(song.id) ? .isSelected : [])
    }

    private func toggle(_ song: Song, chosen: Set<Int64>, rule: DateRule?) {
        if chosen.contains(song.id), let rule {
            model.calendar.remove([song.id], from: rule.id)
        } else {
            model.calendar.add([song.id], start: start, end: end)
        }
    }
}
