import Foundation

/// Secuencias (en el código, «set»): arma una lista de canciones por bloques: cada bloque es una etiqueta y un tamaño objetivo,
/// en cantidad de canciones o en minutos.
enum SetBuilder {
    struct Block: Identifiable, Equatable {
        var id = UUID()
        var tagID: Int64
        var minutes: Int
        /// Tamaño del bloque cuando el set se mide por cantidad de canciones.
        var songs: Int = 5
    }

    /// Cómo se mide el tamaño de los bloques.
    enum Measure: Equatable { case songs, minutes }

    struct Options: Equatable {
        var avoidArtistRepeat = true
        var leastPlayedFirst = true
        var sortByTempo = false
        var measure: Measure = .songs
        /// Repite la secuencia de bloques hasta que uno no se pueda completar por falta de canciones.
        var repeatBlocks = false
    }

    /// Lo que dura la canción al sonar, respetando sus marcas de inicio y fin.
    static func playSeconds(_ song: Song) -> Double {
        max(1, (song.end ?? Double(song.duration)) - (song.start ?? 0))
    }

    /// Canciones disponibles para un bloque (con esa etiqueta y con archivo).
    static func candidates(_ songs: [Song], tagID: Int64, excluding: Set<Int64>) -> [Song] {
        songs.filter { !excluding.contains($0.id) && $0.tags.contains { $0.id == tagID } }
    }

    /// Elige canciones para cada bloque hasta completar su cantidad o acercarse a su duración,
    /// sin repetir ninguna entre bloques.
    /// `songs` debe llegar ya barajado si se quiere variedad: aquí el orden de entrada desempata.
    static func build(songs: [Song], blocks: [Block], options: Options, excluding: Set<Int64> = []) -> [[Song]] {
        var used = excluding
        var lastArtists = Set<Int64>()
        var result: [[Song]] = []
        var round = 0
        rounds: repeat {
            for block in blocks {
                var pool = candidates(songs, tagID: block.tagID, excluding: used)
                if options.leastPlayedFirst {
                    pool = pool.enumerated().sorted { ($0.element.playCount, $0.offset) < ($1.element.playCount, $1.offset) }.map(\.element)
                }
                let target = Double(block.minutes) * 60
                var chosen: [Song] = []
                var total = 0.0
                var reachedTarget = false
                let byCount = options.measure == .songs
                while byCount ? chosen.count < block.songs : total < target, !pool.isEmpty {
                    // Se evita repetir artista seguido si hay alternativa.
                    var index = 0
                    if options.avoidArtistRepeat, let free = pool.firstIndex(where: { song in !song.artists.contains { lastArtists.contains($0.id) } }) {
                        index = free
                    }
                    let song = pool.remove(at: index)
                    let seconds = playSeconds(song)
                    // No se añade una canción que deje el bloque más lejos del objetivo que sin ella.
                    if !byCount, total > 0, abs(total + seconds - target) > abs(total - target) {
                        reachedTarget = true
                        break
                    }
                    chosen.append(song)
                    used.insert(song.id)
                    total += seconds
                    lastArtists = Set(song.artists.map(\.id))
                }
                if options.sortByTempo {
                    chosen = chosen.enumerated().sorted { a, b in
                        let x = a.element.bpm ?? .infinity, y = b.element.bpm ?? .infinity
                        return (x, a.offset) < (y, b.offset)
                    }.map(\.element)
                    lastArtists = Set(chosen.last?.artists.map(\.id) ?? [])
                }
                guard options.repeatBlocks else {
                    result.append(chosen)
                    continue
                }
                if !chosen.isEmpty { result.append(chosen) }
                // Al repetir, el set termina en el primer bloque que se queda sin canciones.
                let short = byCount ? chosen.count < block.songs : (!reachedTarget && total < target)
                if short { break rounds }
            }
            round += 1
        } while options.repeatBlocks && !blocks.isEmpty && round < 500
        return result
    }

    static func describe(seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}
