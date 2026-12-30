import AppKit
import SwiftUI

/// Entrada de un menú contextual nativo.
indirect enum MenuEntry {
    case action(String, enabled: Bool = true, run: () -> Void)
    case submenu(String, [MenuEntry])
    case divider
}

/// Menús contextuales hechos con AppKit en lugar de `.contextMenu` de SwiftUI.
///
/// El menú de SwiftUI se reconstruye cuando la vista se actualiza, y con un submenú abierto eso lo cerraba
/// (no se podía llegar a «Agregar a playlist»). Este se arma una sola vez, al abrirlo, y ya no cambia.
enum NativeMenu {
    private final class Target: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    static func build(_ entries: [MenuEntry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .divider:
                menu.addItem(.separator())
            case .action(let title, let enabled, let run):
                let target = Target(run)
                let item = NSMenuItem(title: title, action: #selector(Target.fire), keyEquivalent: "")
                item.target = target
                // El destino de un elemento de menú no se retiene: se guarda aquí para que viva lo que el menú.
                item.representedObject = target
                item.isEnabled = enabled
                menu.addItem(item)
            case .submenu(let title, let children):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = build(children)
                menu.addItem(item)
            }
        }
        return menu
    }
}

/// Capa invisible que solo atiende el clic secundario (o Control + clic) y muestra el menú.
/// El resto de clics, arrastres y desplazamientos pasan a la vista de SwiftUI que hay debajo.
private struct ContextMenuCatcher: NSViewRepresentable {
    let entries: () -> [MenuEntry]

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.entries = entries
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.entries = entries }

    final class CatcherView: NSView {
        var entries: (() -> [MenuEntry])?

        private func isSecondary(_ event: NSEvent) -> Bool {
            event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, isSecondary(event) else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let items = entries?(), !items.isEmpty else { return nil }
            return NativeMenu.build(items)
        }

        override func mouseDown(with event: NSEvent) {
            // Control + clic: se trata como clic secundario.
            if event.modifierFlags.contains(.control), let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            } else {
                super.mouseDown(with: event)
            }
        }
    }
}

extension View {
    /// Menú contextual nativo. Las entradas se calculan en el momento de abrirlo.
    func nativeContextMenu(_ entries: @escaping () -> [MenuEntry]) -> some View {
        overlay(ContextMenuCatcher(entries: entries))
    }
}

extension AppModel {
    /// Submenú «Agregar a playlist» para unas canciones, con las playlists al día.
    func playlistMenu(songIDs: [Int64]) -> MenuEntry {
        reloadPlaylists()
        var items: [MenuEntry] = playlists.map { playlist in
            .action("\(playlist.name) (\(playlist.songCount))") { [weak self] in self?.addToPlaylist(playlist, songIDs: songIDs) }
        }
        if !items.isEmpty { items.append(.divider) }
        items.append(.action("Crear nueva playlist") { [weak self] in
            self?.prompt(title: "Crear nueva playlist", placeholder: "Nombre", initial: AppModel.defaultPlaylistName(), confirm: "Crear") { name in
                _ = self?.savePlaylist(name: name, songIDs: songIDs, message: "Playlist creada")
            }
        })
        return .submenu("Agregar a playlist", items)
    }

    /// Fechas en las que la música automática puede elegir estas canciones. Un ✓ marca las que ya tienen todas.
    func calendarMenu(songIDs: [Int64]) -> MenuEntry {
        var items: [MenuEntry] = calendar.rules.map { rule in
            let all = songIDs.allSatisfy(rule.songIDs.contains)
            return .action((all ? "✓ " : "") + rule.label) { [weak self] in
                if all { self?.calendar.remove(songIDs, from: rule.id) } else { self?.calendar.add(songIDs, start: rule.start, end: rule.end) }
            }
        }
        if !items.isEmpty { items.append(.divider) }
        items.append(.action("Elegir otras fechas") { [weak self] in
            self?.calendarSongs = songIDs
            self?.panel = .automations
        })
        if songIDs.contains(where: { calendar.rule(for: $0) != nil }) {
            items.append(.action("Quitar sus fechas") { [weak self] in self?.calendar.clear(songIDs) })
        }
        return .submenu("Sonar solo en estas fechas", items)
    }
}
