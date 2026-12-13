// Pure planning for com.canonical.dbusmenu v3. The bus worker sees immutable
// property snapshots and numeric IDs only. Actions stay on the application loop.
struct LinuxMenuExportState: Equatable {
    var hasMenu = false
    var busServed = false
    var windowAnnounced = false
    var registrarOwned = false

    var isExported: Bool { hasMenu && busServed && windowAnnounced && registrarOwned }
}

struct LinuxMenuModel {
    static let maxDepth = 16

    static func label(_ title: String, accessKey: Character?) -> String {
        let key = accessKey.flatMap(NativeMenuValidator.accessKey).flatMap { $0 == "_" ? nil : $0 }
        let needle = key.map { String($0).lowercased() }
        var result = ""
        var inserted = false
        for scalar in title.unicodeScalars {
            switch scalar {
            case "_": result += "__"
            case "\0": continue
            case "\t": result += " "
            default:
                if !inserted, let needle, String(scalar).lowercased() == needle {
                    result += "_"
                    inserted = true
                }
                result.unicodeScalars.append(scalar)
            }
        }
        if let key, !inserted { result += "(_" + String(key).uppercased() + ")" }
        return result
    }

    struct Node: Equatable {
        let id: Int32
        let parent: Int32
        let label: String?
        let enabled: Bool
        let submenu: Bool
        let checked: Bool?
        let shortcut: ParsedShortcut?

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.id == rhs.id, lhs.parent == rhs.parent, lhs.enabled == rhs.enabled,
                  lhs.submenu == rhs.submenu, lhs.checked == rhs.checked,
                  lhs.shortcut == rhs.shortcut else { return false }
            if let a = lhs.label, let b = rhs.label { return a.utf8.elementsEqual(b.utf8) }
            return lhs.label == nil && rhs.label == nil
        }
    }

    enum Change: Equatable { case unchanged, properties, layout }

    private enum Kind: Hashable {
        case action([UInt8]), check([UInt8]), submenu([UInt8]), separator
    }
    private struct Key: Hashable {
        let parent: Int32
        let kind: Kind
        let occurrence: Int
    }

    private var nextID: Int32 = 1
    private var assigned: [Key: Int32] = [:]
    private var actions: [Int32: String] = [:]
    private var accelerators: [(DesktopMenuEntry, ParsedShortcut?)] = []
    private(set) var nodes: [Node] = []
    private(set) var layoutRevision: UInt32 = 1
    private(set) var actionRevision: UInt64 = 0

    func action(_ id: Int32, at revision: UInt64) -> String? {
        revision == actionRevision ? actions[id] : nil
    }

    func matching(physical: PhysicalKeyCode?, logical: KeyEvent?, mods: Mods) -> DesktopMenuEntry? {
        accelerators.first { entry, shortcut in
            NativeMenuPlan.matches(chord: entry.accelerator, shortcut: shortcut, platform: .linux,
                                   physical: physical, logical: logical, mods: mods)
        }?.0
    }

    @discardableResult
    mutating func update<State>(_ items: [NativeMenuItem<State>], revision: UInt64,
                                labelMenu: (String) -> String = { $0 }) -> Change {
        var next = Self()
        next.nextID = nextID
        next.actionRevision = revision
        next.layoutRevision = layoutRevision
        var reserved = Set(assigned.values)

        func allocate(_ key: Key) -> Int32 {
            let id: Int32
            if let existing = assigned[key] {
                id = existing
            } else {
                while !reserved.insert(next.nextID).inserted {
                    next.nextID = next.nextID == .max ? 1 : next.nextID + 1
                }
                id = next.nextID
                next.nextID = id == .max ? 1 : id + 1
            }
            next.assigned[key] = id
            return id
        }

        func visit(_ items: [NativeMenuItem<State>], parent: Int32, depth: Int, enabled: Bool) {
            var counts: [Kind: Int] = [:]
            for item in NativeMenuValidator.orderEntries(items) {
                let kind: Kind
                if item.isSeparator { kind = .separator }
                else if item.submenuItems != nil { kind = .submenu(Array(item.id.utf8)) }
                else if item.checkedState != nil { kind = .check(Array(item.id.utf8)) }
                else { kind = .action(Array(item.id.utf8)) }
                let id = allocate(Key(parent: parent, kind: kind, occurrence: counts[kind, default: 0]))
                counts[kind, default: 0] += 1
                let active = enabled && item.enabled && !item.isSeparator
                let leaf = !item.isSeparator && item.submenuItems == nil
                let shortcut = leaf ? item.keyEquivalent.flatMap { try? ParsedShortcut.parseOn($0, platform: .linux) } : nil
                next.nodes.append(Node(id: id, parent: parent,
                                       label: item.isSeparator ? nil : Self.label(item.title, accessKey: item.accessKeyChar),
                                       enabled: active, submenu: item.submenuItems != nil,
                                       checked: leaf ? item.checkedState : nil, shortcut: shortcut))
                if let children = item.submenuItems, depth < Self.maxDepth {
                    visit(children, parent: id, depth: depth + 1, enabled: active)
                } else if leaf && active {
                    next.actions[id] = item.id
                    if item.keyEquivalent != nil { next.accelerators.append((DesktopMenuEntry(item), shortcut)) }
                }
            }
        }

        for (name, items) in NativeMenuPlan.groups(items) {
            let id = allocate(Key(parent: 0, kind: .submenu(Array(name.utf8)), occurrence: 0))
            let access = items.lazy.compactMap { $0.menuAccessKeyChar }.first
            next.nodes.append(Node(id: id, parent: 0, label: Self.label(labelMenu(name), accessKey: access),
                                   enabled: true, submenu: true, checked: nil, shortcut: nil))
            visit(items, parent: id, depth: 1, enabled: true)
        }
        let change: Change
        if !nodes.elementsEqual(next.nodes, by: { $0.id == $1.id && $0.parent == $1.parent }) {
            change = .layout
            next.layoutRevision = layoutRevision == .max ? 1 : layoutRevision + 1
        } else {
            change = nodes == next.nodes ? .unchanged : .properties
        }
        // Identical wire data can have new callbacks, keysFirst or a new attempt.
        self = next
        return change
    }
}
