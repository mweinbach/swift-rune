// crates/rune-kit-core/src/overlays/menu/menubar/native.rs
import Rune

/// Controlled state for an in-window bar built from native menu items.
/// Submenu indices are local to the current top-level menu.
public struct MenubarState: Equatable, Sendable {
    public private(set) var openMenu: String?
    fileprivate var submenu: [Int] = []

    public init() {}
    public var isOpen: Bool { openMenu != nil }

    public mutating func setOpenMenu(_ menu: String?) {
        if menu != openMenu {
            openMenu = menu
            submenu.removeAll(keepingCapacity: true)
        }
    }

    public mutating func close() {
        openMenu = nil
        submenu.removeAll(keepingCapacity: true)
    }

    fileprivate mutating func toggle(_ path: [Int], open: Bool) {
        if open {
            submenu = path
        } else if submenu.starts(with: path) {
            submenu.removeSubrange((path.count <= 2 ? 0 : path.count - 1)...)
        }
    }
}

private func menuRank(_ name: String) -> Int {
    switch name {
    case "File": 1
    case "Edit": 2
    case "Window": 4
    case "Help": 5
    default: 3
    }
}

private func menuIdentifier(_ raw: String) -> String? {
    var result = ""
    for scalar in raw.unicodeScalars {
        if scalar == "/" || scalar.properties.generalCategory == .control {
            result.append("_")
        } else {
            result.unicodeScalars.append(scalar)
        }
    }
    return kitNonblank(result) == nil ? nil : result
}

private func uniqueMenuKey(_ key: String, index: Int, used: inout Set<String>) -> String {
    if used.insert(key).inserted { return key }
    let next = "\(key)-\(index)"
    if used.insert(next).inserted { return next }
    var n = 2
    while !used.insert("\(next)-\(n)").inserted { n += 1 }
    return "\(next)-\(n)"
}

private struct NativeCommands<State> {
    typealias Action = (inout State, inout Tx) -> Void

    let barKey: String
    let access: WritableKeyPath<State, MenubarState>
    let submenu: [Int]
    var eager: [(Chord, Action)] = []
    var fallback: [(Chord, Action)] = []

    func bindings(_ entries: [(Chord, Action)]) -> KeyHandler? {
        guard !entries.isEmpty else { return nil }
        let access = access
        return KeyHandler { (state: inout State, event, tx) in
            for (chord, action) in entries where chord.matchesTx(event, tx) {
                state[keyPath: access].close()
                tx.setKeyboardCues(false)
                action(&state, &tx)
                return true
            }
            return false
        }
    }

    mutating func rows(_ items: [NativeMenuItem<State>], enabled: Bool, open: Bool, path: [Int]) -> [MenuBarEntry<State>] {
        var used = Set<String>()
        let access = access
        var rows: [MenuBarEntry<State>] = []
        rows.reserveCapacity(items.count)
        for (index, item) in NativeMenuValidator.orderEntries(items).enumerated() {
            if item.isSeparator {
                rows.append(.separator)
                continue
            }
            let active = enabled && item.enabled
            var row = MenuItem<State>(item.title).disabled(!active)
            if let mnemonic = item.accessKeyChar { row = row.accessKey(mnemonic) }
            if let checked = item.checkedState { row = row.checked(checked) }
            if let children = item.submenuItems {
                let nested = path + [index]
                let key = barKey + "-sub-" + nested.map(String.init).joined(separator: "-")
                let visible = open && active && submenu.starts(with: nested)
                let contents = self.rows(children, enabled: active, open: open, path: nested)
                row = row.key(key).submenu(contents, open: visible)
                if active {
                    row = row.onSubmenu { app, shown in
                        app[keyPath: access].toggle(nested, open: shown)
                    }
                }
            } else {
                let id = menuIdentifier(item.id) ?? String(index)
                row = row.key(uniqueMenuKey("\(barKey)-item-\(id)", index: index, used: &used))
                let action = item.action
                if let shortcut = item.keyEquivalentShortcut {
                    row = row.shortcut(shortcut.menuDisplay())
                    if active, let chord = shortcut.toChord() {
                        if item.keysFirst { fallback.append((chord, action)) }
                        else { eager.append((chord, action)) }
                    }
                }
                if active {
                    row = row.onSelectTx { app, tx in
                        app[keyPath: access].close()
                        tx.setKeyboardCues(false)
                        action(&app, &tx)
                    }
                }
            }
            rows.append(.item(row))
        }
        return rows
    }
}

extension Menubar {
    /// Translate named menus, including after-item ordering, nested entries,
    /// mnemonic labels, checked states and keyboard shortcut priorities.
    /// Application and Dock entries belong to the operating system.
    public static func fromMenuItems(
        _ key: String, _ items: [NativeMenuItem<State>],
        state: MenubarState, access: WritableKeyPath<State, MenubarState>
    ) -> Self {
        var groups: [(name: String, items: [NativeMenuItem<State>])] = []
        for item in items {
            guard case let .named(name) = item.location else { continue }
            if let index = groups.firstIndex(where: { $0.name == name }) {
                groups[index].items.append(item)
            } else {
                let index = groups.firstIndex(where: { menuRank($0.name) > menuRank(name) }) ?? groups.endIndex
                groups.insert((name, [item]), at: index)
            }
        }
        var mapped = NativeCommands(barKey: key, access: access, submenu: state.submenu)
        var used = Set<String>()
        var slots: [MenubarMenu<State>] = []
        for (index, group) in groups.enumerated() {
            let base = menuIdentifier(group.name).map { "\(key)-menu-\($0)" } ?? "\(key)-menu"
            let id = uniqueMenuKey(base, index: index, used: &used)
            var menu = Menu<State>(id)
            menu.entries = mapped.rows(group.items, enabled: true, open: state.openMenu == id, path: [index])
            var slot = MenubarMenu(Rune.label(.menu(group.name)), menu)
            if let key = group.items.lazy.compactMap(\.menuAccessKeyChar).first {
                slot = slot.accessKey(key)
            }
            slots.append(slot)
        }
        var bar = Self(key).open(state.openMenu).onOpenChange { app, open in
            app[keyPath: access].setOpenMenu(open)
        }.menus(slots)
        bar.shortcutEager = mapped.bindings(mapped.eager)
        bar.shortcutFallback = mapped.bindings(mapped.fallback)
        return bar
    }
}

/// Use the same declared commands on platforms without an operating-system
/// menu bar. A native bar and its shortcuts are never duplicated.
public func nativeMenuBar<State>(
    _ key: String, _ items: [NativeMenuItem<State>],
    state: MenubarState, access: WritableKeyPath<State, MenubarState>,
    cx: Cx<State>, kit: Kit, layer: inout [El<State>]
) -> El<State>? {
    guard !cx.hasNativeMenubar() else { return nil }
    return Menubar.fromMenuItems(key, items, state: state, access: access)
        .build(kit: kit, layer: &layer, cx: cx)
}
