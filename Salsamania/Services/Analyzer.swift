import Foundation

/// Analiza en segundo plano el tempo, la tonalidad y el volumen de las canciones que aún no los tienen.
@Observable
final class Analyzer {
    private(set) var running = false
    private(set) var pending = 0
    private(set) var analyzedInSession = 0

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private let queue = DispatchQueue(label: "salsamania.analisis", qos: .utility)
    @ObservationIgnored private var generation = 0
    /// Canciones que esperan en la pasada en curso. Solo se toca desde el hilo principal.
    @ObservationIgnored private var waiting: [Int64] = []

    private static func isComplete(_ song: Song) -> Bool { song.bpm != nil && song.loudness != nil }

    /// Canciones de la biblioteca que ya tienen tempo, tonalidad y volumen medidos.
    var analyzedCount: Int { model?.library.songs.filter(Self.isComplete).count ?? 0 }

    /// Analiza todas las canciones que faltan, una a una y con prioridad baja.
    /// Las que están en los decks y en la cola van primero: son las que van a sonar antes.
    func analyzeMissing() {
        guard let model, !running else { return }
        let missing = model.library.missingFiles
        var ids = model.library.songs.filter { !Self.isComplete($0) && !missing.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        let next = Set(model.audio.decks.compactMap { $0.song?.id } + model.mixer.queue.map(\.song.id))
        ids = ids.filter(next.contains) + ids.filter { !next.contains($0) }
        run(ids)
    }

    /// Analiza una canción concreta (recién descargada, o al cargarla en un deck).
    func analyze(_ song: Song) {
        guard !Self.isComplete(song) else { return }
        if running {
            // Pasa al principio de la pasada en curso.
            if let index = waiting.firstIndex(of: song.id) {
                waiting.remove(at: index)
            } else {
                pending += 1
            }
            waiting.insert(song.id, at: 0)
            return
        }
        run([song.id])
    }

    func stop() {
        generation += 1
        running = false
        pending = 0
        waiting = []
    }

    private func run(_ ids: [Int64]) {
        generation += 1
        let current = generation
        running = true
        pending = ids.count
        waiting = ids
        queue.async { [weak self] in
            while true {
                guard let self else { return }
                // Se toma la versión actual de la canción: pudo cambiar mientras esperaba su turno.
                var song: Song?
                var finished = false
                DispatchQueue.main.sync {
                    guard self.generation == current else {
                        finished = true
                        return
                    }
                    while song == nil, !self.waiting.isEmpty {
                        let id = self.waiting.removeFirst()
                        song = self.model?.library.song(id)
                        if song == nil { self.pending = max(0, self.pending - 1) }
                    }
                    if song == nil {
                        finished = true
                        self.running = false
                        self.pending = 0
                    }
                }
                if finished { return }
                guard let song else { return }
                let analysis = song.bpm == nil ? TrackAnalysis.analyze(url: song.fileURL) : nil
                let loudness = song.loudness == nil ? Loudness.measure(url: song.fileURL) : nil
                DispatchQueue.main.sync {
                    guard self.generation == current else { return }
                    self.pending = max(0, self.pending - 1)
                    guard let model = self.model, analysis != nil || loudness != nil else { return }
                    do {
                        if let analysis {
                            try model.db.saveAnalysis(id: song.id, bpm: analysis.bpm, key: analysis.key)
                            model.library.patch(song.id) {
                                // Un tempo marcado a mano mientras se analizaba se queda.
                                if !$0.bpmManual { $0.bpm = analysis.bpm }
                                $0.musicalKey = analysis.key
                            }
                        }
                        // Si el audio se cambió mientras se medía, la medida era del archivo anterior.
                        if let loudness, model.library.song(song.id)?.ytid == song.ytid {
                            try model.db.saveLoudness(id: song.id, loudness: loudness)
                            model.library.patch(song.id) { $0.loudness = loudness }
                        }
                        if let updated = model.library.song(song.id) { model.mixer.songUpdated(updated) }
                        self.analyzedInSession += 1
                    } catch {
                        NSLog("No se pudo guardar el análisis de \(song.name): \(error.localizedDescription)")
                    }
                }
            }
        }
    }
}
