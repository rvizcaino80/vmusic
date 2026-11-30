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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6, pinnedViews: [.sectionHeaders]) {
                    section("Descargando", running)
                    section("Con error", failed)
                    section("En espera", queued)
                    section("Completadas", done)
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
                if done > 0 { Button("Quitar las completadas") { manager.clearDone() }.helpTip("Solo las quita de esta lista; las canciones siguen en la biblioteca") }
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

    @ViewBuilder private func section(_ title: String, _ tasks: [DownloadTask]) -> some View {
        if !tasks.isEmpty {
            Section {
                ForEach(tasks) { task in row(task) }
            } header: {
                HStack {
                    Text("\(title) · \(tasks.count)").font(.gl(.callout).weight(.semibold)).foregroundStyle(Ink.gray(0.45)).monospacedDigit()
                    Spacer()
                }
                .padding(.vertical, 6)
                .background(Ink.panelBackground)
                .accessibilityAddTraits(.isHeader)
            }
        }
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
                case .downloading: Text("Descargando…").font(.gl(.callout)).foregroundStyle(Ink.gray(0.5))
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
                Button("Quitar") { manager.dismiss(task.id) }
            case .downloading, .saving:
                EmptyView()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(shape.fill(Ink.gray(1)))
        .overlay(shape.strokeBorder(Ink.gray(0.86), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
