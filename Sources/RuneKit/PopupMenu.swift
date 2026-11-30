import Foundation
import Rune

// MARK: - In-window `PopupMenuRequest` Fallback (`overlays/popup_menu.rs`, `#2347`, `#2722`)

/// Thread-safe store tracking open submenu index paths per `Menu.fromPopupMenu` key across frames.
private final class PopupMenuSubmenuStore: @unchecked Sendable {
    static let shared = PopupMenuSubmenuStore()

    private struct Record {
        var menu: PopupMenu
        var openPath: [Int]
    }

    private let lock = NSLock()
    private var records: [String: Record] = [:]

    func currentPath(for key: String, menu: PopupMenu) -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        if let rec = records[key], rec.menu == menu {
            return rec.openPath
        }
        records[key] = Record(menu: menu, openPath: [])
        return []
    }

    func setOpen(_ open: Bool, path: [Int], for key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var rec = records[key] else { return }
        if open {
            rec.openPath = path
        } else if rec.openPath.starts(with: path) {
            rec.openPath = Array(path.dropLast())
        }
        records[key] = rec
    }

    func toggle(path: [Int], for key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var rec = records[key] else { return }
        if rec.openPath.starts(with: path) {
            rec.openPath = Array(path.dropLast())
        } else {
            rec.openPath = path
        }
        records[key] = rec
    }

    func clear(for key: String) {
        lock.lock()
        defer { lock.unlock() }
        records.removeValue(forKey: key)
    }
}

private func popupMenuPathSlug(_ path: [Int]) -> String {
    path.map(String.init).joined(separator: "-")
}

private func formatPopupMenuShortcut(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return raw }
    if let chord = try? Chord.parse(trimmed) {
        let caps = chord.menuKeycaps(on: .current)
        if !caps.isEmpty {
            #if os(macOS)
            return caps.joined(separator: "")
            #else
            return caps.joined(separator: "+")
            #endif
        }
    }
    return trimmed
}

private func mapPopupEntries<State>(
    menuKey: String,
    entries: [PopupMenuEntry],
    prefix: [Int],
    currentOpen: [Int],
    onResolve: @escaping (inout State, String?, inout Tx) -> Void
) -> [MenuBarEntry<State>] {
    entries.enumerated().map { idx, entry in
        switch entry {
        case .separator:
            return .separator

        case .item(let item):
            let id = item.id
            var row = MenuItem<State>(item.title)
                .key("\(menuKey)-item-\(id)")
                .disabled(!item.enabled)
            if item.checked {
                row = row.checked(true)
            }
            if let keyEquiv = item.keyEquivalent, !keyEquiv.isEmpty {
                row = row.shortcut(formatPopupMenuShortcut(keyEquiv))
            }
            row = row.onSelectTx { s, tx in
                PopupMenuSubmenuStore.shared.clear(for: menuKey)
                onResolve(&s, id, &tx)
            }
            return .item(row)

        case .submenu(let title, let submenu, let enabled):
            let path = prefix + [idx]
            let isOpen = enabled && currentOpen.starts(with: path)
            let subEntries = mapPopupEntries(
                menuKey: menuKey,
                entries: submenu.entries,
                prefix: path,
                currentOpen: currentOpen,
                onResolve: onResolve
            )
            let subKey = "\(menuKey)-sub-\(popupMenuPathSlug(path))"
            let row = MenuItem<State>(title)
                .key(subKey)
                .disabled(!enabled)
                .submenu(subEntries, open: isOpen)
                .onSubmenu { _, open in
                    PopupMenuSubmenuStore.shared.setOpen(open, path: path, for: menuKey)
                }
                .onSelect { _ in
                    PopupMenuSubmenuStore.shared.toggle(path: path, for: menuKey)
                }
            return .item(row)
        }
    }
}

extension Menu {
    /// Builds an in-window `Menu` from a `Rune.PopupMenuRequest` handed to `App.onPopupMenu`,
    /// ready to mount into `layer` with `.build(kit:layer:cx:)` (`Menu::from_popup_menu`, `#2347`).
    ///
    /// Maps every `PopupMenuEntry` (items, separators, disabled and checked states, shortcut
    /// keycaps, and arbitrarily nested submenus), anchors at `request.anchorRect` (dropping below
    /// the element, or covering it from its start edge when `request.positioned` is set) or at
    /// `request.point`, flips/clamps and scrolls inside small windows via `El.anchoredFit`, and
    /// invokes `onResolve(&state, id, &tx)` on pick or `onResolve(&state, nil, &tx)` on dismiss.
    public static func fromPopupMenu(
        _ key: String,
        request: PopupMenuRequest,
        onResolve: @escaping (inout State, String?, inout Tx) -> Void
    ) -> Menu<State> {
        let currentOpen = PopupMenuSubmenuStore.shared.currentPath(for: key, menu: request.menu)
        let entries = mapPopupEntries(
            menuKey: key,
            entries: request.menu.entries,
            prefix: [],
            currentOpen: currentOpen,
            onResolve: onResolve
        )

        var menu = Menu<State>(key)
            .label(RuneLabels.shared.label(for: .contextMenu))
            .minWidth(max(request.minWidth, 160.0))
            .open(true)
            .onCloseTx { s, tx in
                PopupMenuSubmenuStore.shared.clear(for: key)
                onResolve(&s, nil, &tx)
            }

        if let rect = request.anchorRect, rect.count >= 4 {
            if request.positioned != nil {
                // Anchor to the element's top edge across its full width so `bottomStart`
                // opens from its start edge (left in LTR, right in RTL) covering the trigger (`#2722`).
                menu = menu
                    .withAnchorRect([rect[0], rect[1], rect[2], 0.0])
                    .placement(.bottomStart)
                    .gutter(0.0)
            } else {
                menu = menu
                    .withAnchorRect([rect[0], rect[1], rect[2], rect[3]])
                    .placement(.bottomStart)
                    .gutter(4.0)
            }
            if case .key(let anchorKey) = request.anchor {
                menu = menu.withFocusReturn(anchorKey)
            }
        } else {
            let p = request.point.window
            menu = menu.at(p.x, p.y)
        }

        for entry in entries {
            switch entry {
            case .item(let i): menu = menu.item(i)
            case .separator: menu = menu.separator()
            case .label(let l): menu = menu.groupLabel(l)
            }
        }
        return menu
    }
}
