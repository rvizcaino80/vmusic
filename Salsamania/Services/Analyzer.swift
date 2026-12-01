import Foundation

/// Analiza en segundo plano el tempo y la tonalidad de las canciones que aún no los tienen.
@Observable
final class Analyzer {
    private(set) var running = false
    private(set) var pending = 0
    private(set) var analyzedInSession = 0

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private let queue = DispatchQueue(label: "salsamania.analisis", qos: .utility)
    @ObservationIgnored private var generation = 0

    /// Canciones de la biblioteca que ya tienen tempo y tonalidad.
    var analyzedCount: Int { model?.library.songs.filter { $0.bpm != nil }.count ?? 0 }

    /// Analiza todas las canciones que faltan, una a una y con prioridad baja.
    func analyzeMissing() {
        guard let model, !running else { return }
        let missing = model.library.missingFiles
        let songs = model.library.songs.filter { $0.bpm == nil && !missing.contains($0.id) }
        guard !songs.isEmpty else { return }
        run(songs)
    }

    /// Analiza una canción concreta (recién descargada, o al cargarla en un deck).
    func analyze(_ song: Song) {
        guard song.bpm == nil else { return }
        if running {
            // Ya hay una pasada en curso que la alcanzará.
            return
        }
        run([song])
    }

    func stop() {
        generation += 1
        running = false
        pending = 0
    }

    private func run(_ songs: [Song]) {
        generation += 1
        let current = generation
        running = true
        pending = songs.count
        queue.async { [weak self] in
            for song in songs {
                guard let self else { return }
                var cancelled = false
                DispatchQueue.main.sync { cancelled = self.generation != current }
                if cancelled { return }
                let result = TrackAnalysis.analyze(url: song.fileURL)
                DispatchQueue.main.sync {
                    guard self.generation == current else { return }
                    self.pending -= 1
                    guard let result, let model = self.model else { return }
                    do {
                        try model.db.saveAnalysis(id: song.id, bpm: result.bpm, key: result.key)
                        model.library.patch(song.id) {
                            // Un tempo marcado a mano mientras se analizaba se queda.
                            if !$0.bpmManual { $0.bpm = result.bpm }
                            $0.musicalKey = result.key
                        }
                        if let updated = model.library.song(song.id) { model.mixer.songUpdated(updated) }
                        self.analyzedInSession += 1
                    } catch {
                        NSLog("No se pudo guardar el análisis de \(song.name): \(error.localizedDescription)")
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                self.running = false
                self.pending = 0
            }
        }
    }
}
