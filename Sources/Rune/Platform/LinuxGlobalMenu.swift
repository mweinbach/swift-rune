#if os(Linux)
import CRuneLinux

/// The session worker wakes the SDL loop for registrar changes and clicks.
/// Native handles and every action stay on this window's event thread.
final class LinuxGlobalMenu {
    private var window: OpaquePointer?
    private var registration: OpaquePointer?
    private var unavailable = false
    private var everServed = false
    private(set) var model = LinuxMenuModel()

    func attach(_ window: OpaquePointer) {
        if self.window != window {
            detach()
            self.window = window
            unavailable = false
            everServed = false
        }
    }

    func detach() {
        unregister()
        window = nil
    }

    private func unregister() {
        if let registration { rune_linux_menu_close(registration) }
        registration = nil
    }

    func update<State>(_ items: [NativeMenuItem<State>], revision: UInt64) {
        guard let window, !unavailable else { return }
        model.update(items, revision: revision) { RuneLabels.shared.label(for: .menu($0)) }
        guard !model.nodes.isEmpty else {
            unregister()
            return
        }
        guard let tree = rune_linux_menu_tree(model.layoutRevision, model.actionRevision) else { return }
        for node in model.nodes {
            let shortcut = node.shortcut.flatMap {
                TrayLabelFormatting.dbusMenuShortcut($0).first?.joined(separator: "\t")
            }
            rune_linux_menu_add(tree, node.id, node.parent, node.label, node.enabled, node.submenu,
                                node.checked.map { $0 ? 1 : 0 } ?? -1, shortcut)
        }
        // Even if no properties changed, the action revision may have changed.
        if let registration {
            rune_linux_menu_update(registration, tree)
        } else {
            registration = rune_linux_menu_open(window, tree)
            unavailable = registration == nil
        }
    }

    func poll(_ fire: (String, UInt64) -> Void) -> LinuxMenuExportState {
        guard let registration else { return LinuxMenuExportState() }
        let status = rune_linux_menu_poll(registration)
        if status.disconnected {
            // No startup bus (for example Xvfb without a session): don't
            // reconnect on every setMenu. A later broken session may retry.
            unavailable = !everServed
            unregister()
            return LinuxMenuExportState()
        }
        if status.bus_served { everServed = true }
        var action = RuneLinuxMenuAction()
        while rune_linux_menu_next(registration, &action) {
            if let id = model.action(action.id, at: action.revision) {
                fire(id, action.revision)
            }
        }
        return LinuxMenuExportState(hasMenu: !model.nodes.isEmpty, busServed: status.bus_served,
                                    windowAnnounced: status.window_announced, registrarOwned: status.registrar_owned)
    }
}
#endif
