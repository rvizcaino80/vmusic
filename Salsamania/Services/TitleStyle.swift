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
    /// - `proper`: nombres propios por clave, con sus mayúsculas («kalalu» → «Kalalú»).
    static func format(_ title: String, proper: [String: String]) -> String {
        let words = title.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        // Título escrito entero en mayúsculas («CALI PACHANGUERO»). Una sola palabra corta en mayúsculas
        // se toma como sigla («ABCD», «LEB») y se deja como está.
        let lettered = words.filter { !key($0).isEmpty }
        let shouting = isAllCaps(title) && (lettered.count >= 2 || title.filter(\.isLetter).count > 4)
        var first = true
        return words.map { word -> String in
            let k = key(word)
            guard !k.isEmpty else { return word }
            defer { first = false }
            if let pattern = proper[k] { return replacingCore(of: word) { applyingCase(of: pattern, to: $0) } }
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

    /// Nombres propios marcados a mano (clave → forma con mayúsculas).
    private(set) var manual: [String: String]
    /// Palabras que el usuario marcó como comunes, aunque la biblioteca sugiera lo contrario.
    private(set) var common: Set<String>
    /// Nombres propios deducidos de los títulos que ya están bien escritos.
    private(set) var learned: [String: String] = [:]
    /// Canciones cuyo título cambiaría al aplicar el estilo.
    private(set) var issues: [Issue] = []

    init() {
        let defaults = UserDefaults.standard
        manual = defaults.dictionary(forKey: Self.properKey) as? [String: String] ?? [:]
        common = Set(defaults.stringArray(forKey: Self.commonKey) ?? [])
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
        UserDefaults.standard.set(manual, forKey: Self.properKey)
        UserDefaults.standard.set(Array(common), forKey: Self.commonKey)
        refresh(songs: songs)
    }
}
