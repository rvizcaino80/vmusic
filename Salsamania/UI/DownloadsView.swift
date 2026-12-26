import SwiftUI

/// Pestaña «Descargas» del panel Descargar: resumen, avance general y todas las descargas agrupadas por estado.
struct DownloadsListView: View {
    @Environment(AppModel.self) private var model

    private var manager: DownloadManager { model.downloads }

    private func isFailed(_ task: DownloadTask) -> Bool { if case .failed = task.state { return true } else { return false } }

    var body: some View {
        let tasks = manager.tasks
        let running = tasks.filter(\.isRunning)
        // La lista guarda primero lo más reciente; la cola se atiende en el orden en que se pidió.
        let queued = Array(tasks.filter { $0.state == .queued }.reversed())
        let failed = tasks.filter(isFailed)
        let done = tasks.filter { $0.state == .done }
        if tasks.isEmpty {
            VStack(spacing: 8) {
                Text("No hay descargas").font(.gl(.title3).weight(.semibold))
                Text("Aquí aparecen las canciones que pidas descargar, una a una o por listas.").foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            summary(total: tasks.count, running: running.count, queued: queued.count, failed: failed.count, done: done.count)
            // Una sola lista con encabezados intercalados y un identificador propio por fila: quitar un grupo
            // entero (por ejemplo, las completadas) no puede afectar a cómo se dibujan los demás.
            let items = entries([("Descargando", running), ("Con error", failed), ("En espera", queued), ("Completadas", done)])
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        switch item.kind {
                        case .header(let title, let count): header(title, count)
                        case .task(let task): row(task)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Resumen

    private func summary(total: Int, running: Int, queued: Int, failed: Int, done: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let active = running + queued
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(active == 0 ? "Descargas terminadas" : "\(done) de \(total) completadas")
                    .font(.gl(.title3).weight(.semibold)).monospacedDigit()
                Spacer()
                if active > 0, let remaining = manager.estimatedRemaining {
                    Text("Faltan unos \(SetBuilder.describe(seconds: max(60, remaining)))").foregroundStyle(.secondary).monospacedDigit()
                        .tip("Estimación a partir de lo que han tardado las descargas ya terminadas")
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Ink.gray(0.86))
                    Capsule().fill(.tint).frame(width: geo.size.width * (total > 0 ? Double(done) / Double(total) : 0))
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            HStack(spacing: 14) {
                count("Descargando", running, Ink.gray(0.2))
                count("En espera", queued, Ink.gray(0.2))
                count("Completadas", done, Ink.success)
                if failed > 0 { count("Con error", failed, .red) }
                Spacer()
            }
            HStack(spacing: 8) {
                if failed > 0 { Button("Reintentar las fallidas") { manager.retryFailed() } }
                if queued > 0 {
                    Button("Cancelar las que esperan") {
                        model.confirm(title: "¿Cancelar \(queued) descargas en espera?", message: "Las que ya se están descargando terminan. Las canciones ya descargadas se conservan.",
                                      confirm: "Cancelar descargas", destructive: true) { manager.cancelQueued() }
                    }
                }
                // El número va en el botón: si no coincide con lo que se ve en la lista, se nota antes de pulsar.
                if done > 0 {
                    Button(done == 1 ? "Quitar la completada" : "Quitar las \(done) completadas") { manager.clearDone() }
                        .helpTip("Solo las quita de esta lista; las canciones siguen en la biblioteca. Las que esperan o se están descargando no se tocan.")
                }
                Spacer()
            }
        }
        .padding(14)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.82), lineWidth: 1))
    }

    private func count(_ label: String, _ value: Int, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Text("\(value)").font(.gl(.body).weight(.semibold)).monospacedDigit().foregroundStyle(color)
            Text(label).foregroundStyle(Ink.gray(0.5))
        }
        .font(.gl(.callout))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Lista

    private struct Entry: Identifiable {
        enum Kind {
            case header(String, Int)
            case task(DownloadTask)
        }

        let id: String
        let kind: Kind
    }

    private func entries(_ groups: [(String, [DownloadTask])]) -> [Entry] {
        groups.filter { !$0.1.isEmpty }.flatMap { title, tasks in
            // El identificador de la fila incluye el grupo: cuando una descarga cambia de estado, su fila se
            // crea de nuevo en vez de reutilizar la anterior, que se quedaba mostrando el estado viejo.
            [Entry(id: "grupo-\(title)", kind: .header(title, tasks.count))] + tasks.map { Entry(id: "\(title)-\($0.id.uuidString)", kind: .task($0)) }
        }
    }

    private func header(_ title: String, _ count: Int) -> some View {
        Text("\(title) · \(count)").font(.gl(.callout).weight(.semibold)).foregroundStyle(Ink.gray(0.45)).monospacedDigit()
            .padding(.top, 8).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ task: DownloadTask) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 10) {
            Group {
                switch task.state {
                case .queued: Image(systemName: "clock").foregroundStyle(Ink.gray(0.5))
                case .downloading, .saving: ProgressView().controlSize(.small)
                // La portada ya existe cuando la canción terminó de guardarse.
                case .done: SmallCover(ytid: task.videoID)
                case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.title).font(.gl(.body).weight(.medium)).foregroundStyle(Ink.gray(0.12)).lineLimit(1)
                switch task.state {
                case .queued: Text("En espera").font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                case .downloading:
                    Group {
                        if let retry = task.blockRetry {
                            Text("YouTube la bloqueó por ahora. Reintento \(retry.number) de \(YouTubeBlock.delays.count) a las \(retry.at.formatted(date: .omitted, time: .standard))")
                        } else {
                            Text("Descargando…")
                        }
                    }
                    .font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                case .saving: Text("Guardando en la biblioteca…").font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
                case .done: Text("Completada").font(.gl(.callout)).foregroundStyle(Ink.success)
                case .failed(let reason): Text(reason).font(.gl(.callout)).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            switch task.state {
            case .queued:
                Button("Cancelar") { manager.dismiss(task.id) }
            case .failed:
                if task.request != nil { Button("Reintentar") { manager.retry(task.id) } }
                Button("Quitar") { manager.dismiss(task.id) }
            case .done:
                if let song = model.library.songs.first(where: { $0.ytid == task.videoID }) {
                    Button("Ver en biblioteca") { model.revealInLibrary(song) }
                }
                Button("Quitar") { manager.dismiss(task.id) }
            case .downloading, .saving:
                if task.blockRetry != nil { Button("Cancelar") { manager.dismiss(task.id) } }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.86), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
