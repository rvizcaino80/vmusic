import Foundation

/// Estilo de los títulos de canción: solo la primera palabra con mayúscula inicial, salvo los nombres
/// propios («Madame Kalalú») y las siglas («ABCD»), que se respetan.
enum TitleCase {
    /// Parte de una palabra sin signos a los lados: «(Kalalú)» → «Kalalú».
    static func core(_ word: String) -> Substring {
        let isEdge: (Character) -> Bool = { !$0.isLetter && !$0.isNumber }
        guard let start = word.firstIndex(where: { !isEdge($0) }), let end = word.lastIndex(where: { !isEdge($0) }) else { return "" }
        return word[start...end]
    }

    /// Clave para comparar palabras: sin signos, sin mayúsculas y sin tildes.
    static func key(_ word: String) -> String {
        String(core(word)).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    /// Sigla: dos o más letras, todas mayúsculas («DJ», «ABCD», «NY»).
    static func isAcronym(_ word: String) -> Bool {
        let letters = core(word).filter(\.isLetter)
        return letters.count >= 2 && String(letters) == String(letters).uppercased() && String(letters) != String(letters).lowercased()
    }

    private static func isAllCaps(_ text: String) -> Bool {
        let letters = String(text.filter(\.isLetter))
        return !letters.isEmpty && letters == letters.uppercased() && letters != letters.lowercased()
    }

    /// Cambia solo la parte central de la palabra, conservando los signos de los lados.
    private static func replacingCore(of word: String, with transform: (String) -> String) -> String {
        let middle = core(word)
        guard !middle.isEmpty else { return word }
        return String(word[..<middle.startIndex]) + transform(String(middle)) + String(word[middle.endIndex...])
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst().lowercased() }

    private static func isUppercase(_ character: Character) -> Bool {
        let text = String(character)
        return text == text.uppercased() && text != text.lowercased()
    }

    /// Aplica a `text` las mayúsculas de `pattern` letra a letra («McCoy», «DJ»); si no miden lo mismo, solo la inicial.
    private static func applyingCase(of pattern: String, to text: String) -> String {
        let model = Array(pattern), letters = Array(text)
        guard model.count == letters.count else { return capitalized(text) }
        var result = ""
        for (index, letter) in letters.enumerated() {
            let piece = String(letter)
            result += isUppercase(model[index]) ? piece.uppercased() : piece.lowercased()
        }
        return result
    }

    /// Devuelve el título con el estilo de la app.
    /// - `proper`: nombres propios por clave, con sus mayúsculas («kalalu» → «Kalalú»). Una clave con
    ///   espacios es un nombre de varias palabras («pablo pueblo» → «Pablo Pueblo»): solo vale cuando
    ///   aparecen juntas, así «pueblo» puede seguir en minúscula en los demás títulos.
    static func format(_ title: String, proper: [String: String]) -> String {
        let words = title.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        // Título escrito entero en mayúsculas («CALI PACHANGUERO»). Una sola palabra corta en mayúsculas
        // se toma como sigla («ABCD», «LEB») y se deja como está.
        let lettered = words.filter { !key($0).isEmpty }
        let shouting = isAllCaps(title) && (lettered.count >= 2 || title.filter(\.isLetter).count > 4)
        // Primero los nombres de varias palabras: fijan las mayúsculas de cada palabra que ocupan.
        let keys = words.map(key)
        var fixed: [Int: String] = [:]
        for (phrase, pattern) in proper where phrase.contains(" ") {
            let parts = phrase.split(separator: " ").map(String.init), shapes = pattern.split(separator: " ").map(String.init)
            guard parts.count == shapes.count, parts.count <= keys.count else { continue }
            for start in 0...(keys.count - parts.count) where Array(keys[start..<(start + parts.count)]) == parts {
                for offset in parts.indices { fixed[start + offset] = shapes[offset] }
            }
        }
        var first = true
        return words.enumerated().map { index, word -> String in
            let k = keys[index]
            guard !k.isEmpty else { return word }
            defer { first = false }
            if let pattern = fixed[index] ?? proper[k] { return replacingCore(of: word) { applyingCase(of: pattern, to: $0) } }
            // Las siglas se respetan, salvo que el título entero venga en mayúsculas.
            if !shouting, isAcronym(word) { return word }
            return replacingCore(of: word) { first ? capitalized($0) : $0.lowercased() }
        }.joined(separator: " ")
    }

    /// Nombres propios que se deducen de la biblioteca: palabras con mayúscula en mitad de títulos que
    /// ya están escritos con el estilo de la app (es decir, donde otras palabras van en minúscula).
    static func learn(from titles: [String]) -> [String: String] {
        var result: [String: String] = [:]
        for title in titles {
            let words = title.split(separator: " ").map(String.init).filter { !key($0).isEmpty }
            guard words.count >= 3 else { continue }
            let rest = words.dropFirst()
            let startsUpper: (String) -> Bool = { word in
                guard let letter = core(word).first(where: \.isLetter) else { return false }
                return String(letter) == String(letter).uppercased() && String(letter) != String(letter).lowercased()
            }
            // Solo cuentan los títulos donde alguna palabra interior va en minúscula: los que vienen
            // con todas las palabras en mayúscula no dicen nada sobre cuáles son nombres propios.
            guard rest.contains(where: { core($0).contains(where: \.isLetter) && !startsUpper($0) }) else { continue }
            for word in rest where startsUpper(word) && !isAcronym(word) {
                result[key(word)] = String(core(word))
            }
        }
        return result
    }
}

/// Nombres propios del usuario y títulos de la biblioteca que no siguen el estilo.
@Observable
final class TitleStyle {
    struct Issue: Identifiable, Equatable {
        let id: Int64
        let current: String
        let proposed: String
    }

    private static let properKey = "titles.proper"
    private static let commonKey = "titles.common"
    private static let ignoredKey = "titles.ignored"

    /// Nombres propios marcados a mano (clave → forma con mayúsculas).
    private(set) var manual: [String: String]
    /// Palabras que el usuario marcó como comunes, aunque la biblioteca sugiera lo contrario.
    private(set) var common: Set<String>
    /// Títulos que el usuario decidió dejar como están (id de la canción → título en ese momento).
    private(set) var ignored: [String: String]
    /// Nombres propios deducidos de los títulos que ya están bien escritos.
    private(set) var learned: [String: String] = [:]
    /// Canciones cuyo título cambiaría al aplicar el estilo.
    private(set) var issues: [Issue] = []

    init() {
        let defaults = UserDefaults.standard
        manual = defaults.dictionary(forKey: Self.properKey) as? [String: String] ?? [:]
        common = Set(defaults.stringArray(forKey: Self.commonKey) ?? [])
        ignored = defaults.dictionary(forKey: Self.ignoredKey) as? [String: String] ?? [:]
    }

    /// Nombres propios en vigor: los deducidos, menos los marcados como comunes, más los marcados a mano.
    var proper: [String: String] {
        var result = learned.filter { !common.contains($0.key) }
        for (key, value) in manual { result[key] = value }
        return result
    }

    func format(_ title: String) -> String { TitleCase.format(title.trimmed, proper: proper) }

    func isProper(_ word: String) -> Bool { proper[TitleCase.key(word)] != nil }

    /// Recalcula los nombres propios deducidos y los títulos por corregir.
    func refresh(songs: [Song]) {
        learned = TitleCase.learn(from: songs.map(\.name))
        let dictionary = proper
        issues = songs.compactMap { song in
            // Los que se decidió dejar como están no vuelven a salir, salvo que el título cambie.
            if ignored[String(song.id)] == song.name { return nil }
            let proposed = TitleCase.format(song.name.trimmed, proper: dictionary)
            return proposed == song.name ? nil : Issue(id: song.id, current: song.name, proposed: proposed)
        }
    }

    /// Marca o desmarca una palabra como nombre propio. Vale para todos los títulos.
    func setProper(_ word: String, _ value: Bool, songs: [Song]) {
        let key = TitleCase.key(word)
        guard !key.isEmpty else { return }
        if value {
            let middle = String(TitleCase.core(word))
            // Se guarda con mayúscula inicial, o tal cual si ya trae mayúsculas propias (McCoy, DJ).
            manual[key] = middle == middle.lowercased() ? middle.prefix(1).uppercased() + middle.dropFirst() : middle
            common.remove(key)
        } else {
            manual[key] = nil
            common.insert(key)
        }
        save()
        refresh(songs: songs)
    }

    private func save() {
        UserDefaults.standard.set(manual, forKey: Self.properKey)
        UserDefaults.standard.set(Array(common), forKey: Self.commonKey)
        UserDefaults.standard.set(ignored, forKey: Self.ignoredKey)
    }

    private static func capital(_ word: String) -> String {
        let middle = String(TitleCase.core(word))
        return middle == middle.lowercased() ? middle.prefix(1).uppercased() + middle.dropFirst() : middle
    }

    /// Clave del nombre formado por dos palabras seguidas.
    static func phraseKey(_ first: String, _ second: String) -> String { TitleCase.key(first) + " " + TitleCase.key(second) }

    /// Hay un nombre de dos palabras guardado para ese par («Pablo Pueblo»).
    func hasPhrase(_ first: String, _ second: String) -> Bool { manual[Self.phraseKey(first, second)] != nil }

    /// Marca dos palabras seguidas como un nombre propio: la segunda solo lleva mayúscula junto a la primera.
    /// Sirve para palabras que a veces son apellido y a veces no («Pablo Pueblo» frente a «Calma pueblo»).
    func setPhrase(_ first: String, _ second: String, _ value: Bool, songs: [Song]) {
        let key = Self.phraseKey(first, second)
        guard !TitleCase.key(first).isEmpty, !TitleCase.key(second).isEmpty else { return }
        manual[key] = value ? Self.capital(first) + " " + Self.capital(second) : nil
        save()
        refresh(songs: songs)
    }

    // MARK: Listas para el apartado «Nombres propios»

    /// Palabras marcadas a mano, con sus mayúsculas, en orden alfabético.
    var manualWords: [String] { manual.filter { !$0.key.contains(" ") }.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }
    /// Nombres de dos palabras marcados a mano.
    var phrases: [String] { manual.filter { $0.key.contains(" ") }.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }
    /// Deducidos de la biblioteca que siguen en vigor (ni rechazados ni marcados a mano).
    var learnedWords: [String] {
        learned.filter { !common.contains($0.key) && manual[$0.key] == nil }.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
    /// Palabras que el usuario marcó como comunes.
    var commonWords: [String] { common.sorted() }

    /// Añade a mano un nombre propio: una palabra, o dos para un nombre que solo vale con las dos juntas.
    /// Devuelve false si el texto no sirve.
    @discardableResult
    func add(_ text: String, songs: [Song]) -> Bool {
        let parts = text.split(separator: " ").map(String.init).filter { !TitleCase.key($0).isEmpty }
        switch parts.count {
        case 1: setProper(parts[0], true, songs: songs)
        case 2: setPhrase(parts[0], parts[1], true, songs: songs)
        default: return false
        }
        return true
    }

    /// Quita un nombre de dos palabras.
    func removePhrase(_ phrase: String, songs: [Song]) {
        let parts = phrase.split(separator: " ").map(String.init)
        guard parts.count == 2 else { return }
        setPhrase(parts[0], parts[1], false, songs: songs)
    }

    /// Una palabra marcada como común deja de estarlo: vuelve a decidir la biblioteca.
    func forgetCommon(_ key: String, songs: [Song]) {
        common.remove(key)
        save()
        refresh(songs: songs)
    }

    /// Un título que se dejó como estaba vuelve a evaluarse.
    func unignore(_ id: String, songs: [Song]) {
        ignored[id] = nil
        save()
        refresh(songs: songs)
    }

    /// Deja un título como está: no vuelve a proponerse su corrección.
    func ignore(_ issue: Issue, songs: [Song]) {
        ignored[String(issue.id)] = issue.current
        save()
        refresh(songs: songs)
    }
}
