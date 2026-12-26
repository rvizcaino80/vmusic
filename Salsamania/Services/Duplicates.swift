import Foundation

/// Canciones que parecen estar repetidas en la biblioteca.
///
/// Dos canciones son la misma cuando comparten el vídeo, o cuando coinciden en el título (con algo de tolerancia
/// a erratas) y en algún artista. El título solo no basta: hay muchas canciones distintas que se llaman igual.
@Observable
final class Duplicates {
    /// Grupos de canciones repetidas (identificadores, la más antigua primero), por orden alfabético.
    private(set) var groups: [[Int64]] = []
    /// Parejas que el usuario marcó como canciones distintas («12-40», el menor primero).
    @ObservationIgnored private var ignored: Set<String>
    @ObservationIgnored private var generation = 0

    private static let ignoredKey = "duplicates.ignored"

    init() { ignored = Set(UserDefaults.standard.stringArray(forKey: Self.ignoredKey) ?? []) }

    /// Vuelve a buscar en segundo plano. Si se pide otra vez mientras tanto, solo cuenta la última.
    func refresh(songs: [Song]) {
        generation += 1
        let current = generation, ignored = ignored
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = Self.find(songs, ignored: ignored)
            DispatchQueue.main.async {
                guard let self, current == self.generation, found != self.groups else { return }
                self.groups = found
            }
        }
    }

    /// Las canciones de ese grupo son distintas: no vuelven a proponerse juntas.
    func ignore(_ ids: [Int64], songs: [Song]) {
        for (index, a) in ids.enumerated() { for b in ids[(index + 1)...] { ignored.insert(Self.pairKey(a, b)) } }
        UserDefaults.standard.set(ignored.sorted(), forKey: Self.ignoredKey)
        groups.removeAll { $0 == ids }
        refresh(songs: songs)
    }

    // MARK: - Comparación

    static func pairKey(_ a: Int64, _ b: Int64) -> String { "\(min(a, b))-\(max(a, b))" }

    private struct Entry {
        let song: Song
        let title: String
        let artists: [String]
        let version: Set<String>

        init(_ song: Song) {
            self.song = song
            title = ListImport.plain(song.name).nilIfEmpty ?? song.name.normalizedForSearch.trimmed
            artists = (song.artists.map(\.name) + [song.cantante ?? ""]).map(ListImport.plain).filter { !$0.isEmpty }
            version = Duplicates.version(of: song.name)
        }
    }

    /// Lo que distingue dos versiones o partes con el mismo título: números («Parte 2») y palabras como «en vivo» o «remix».
    static func version(of title: String) -> Set<String> {
        let words = title.normalizedForSearch.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(words.compactMap { word in
            if word.allSatisfy(\.isNumber) { return word }
            return versionWords[word]
        })
    }

    private static let versionWords = ["vivo": "live", "live": "live", "directo": "live", "concierto": "live", "remix": "remix", "mix": "remix",
                                       "acustico": "acustico", "acustica": "acustico", "acoustic": "acustico", "unplugged": "acustico",
                                       "instrumental": "instrumental", "karaoke": "instrumental"]

    private static func isSame(_ a: Entry, _ b: Entry) -> Bool {
        if !a.song.ytid.isEmpty, a.song.ytid == b.song.ytid { return true }
        guard a.version == b.version, ListImport.samePlainTitle(a.title, b.title) else { return false }
        // Sin artista en alguna de las dos, decide la duración.
        if a.artists.isEmpty || b.artists.isEmpty { return a.title == b.title && abs(a.song.duration - b.song.duration) <= 3 }
        return ListImport.artistsMatch(a.artists, b.artists)
    }

    static func find(_ songs: [Song], ignored: Set<String> = []) -> [[Int64]] {
        let entries = songs.map(Entry.init)
        // Solo se comparan las que comparten vídeo, título o artista: así no hay que cruzar toda la biblioteca.
        var buckets: [String: [Int]] = [:]
        for (index, entry) in entries.enumerated() {
            if !entry.song.ytid.isEmpty { buckets["v:" + entry.song.ytid, default: []].append(index) }
            if !entry.title.isEmpty { buckets["t:" + entry.title, default: []].append(index) }
            for artist in Set(entry.artists) { buckets["a:" + artist, default: []].append(index) }
        }
        var parent = Array(entries.indices)
        func root(_ index: Int) -> Int {
            var node = index
            while parent[node] != node { node = parent[node] }
            return node
        }
        for members in buckets.values where members.count > 1 {
            for (position, a) in members.enumerated() {
                for b in members[(position + 1)...] {
                    let x = root(a), y = root(b)
                    guard x != y, isSame(entries[a], entries[b]),
                          !ignored.contains(pairKey(entries[a].song.id, entries[b].song.id)) else { continue }
                    parent[y] = x
                }
            }
        }
        return Dictionary(grouping: entries.indices, by: root).values
            .filter { $0.count > 1 }
            .map { group in group.map { entries[$0] }.sorted { $0.song.id < $1.song.id } }
            .sorted { ($0[0].title, $0[0].song.id) < ($1[0].title, $1[0].song.id) }
            .map { $0.map(\.song.id) }
    }
}
