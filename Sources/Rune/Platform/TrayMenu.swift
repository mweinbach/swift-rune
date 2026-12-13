import Foundation

public enum TrayItem: Sendable, Equatable {
    case action(id: String, label: String, enabled: Bool)
    case check(id: String, label: String, checked: Bool, enabled: Bool)
    case submenu(label: String, enabled: Bool, items: [TrayItem])
    indirect case keyEquivalent(item: TrayItem, shortcut: ParsedShortcut)
    case separator

    public static func action(id: String, label: String) -> TrayItem {
        .action(id: id, label: label, enabled: true)
    }
    public static func check(id: String, label: String, checked: Bool) -> TrayItem {
        .check(id: id, label: label, checked: checked, enabled: true)
    }
    public static func submenu(label: String, items: [TrayItem]) -> TrayItem {
        .submenu(label: label, enabled: true, items: items)
    }
    public static func submenu(_ label: String, _ items: [TrayItem]) -> TrayItem {
        .submenu(label: label, items: items)
    }

    // Only the outermost accelerator applies, and never to a heading or divider.
    private var unwrapped: (TrayItem, ParsedShortcut?) {
        var item = self
        var key: ParsedShortcut?
        while case let .keyEquivalent(inner, shortcut) = item {
            key = key ?? shortcut
            item = inner
        }
        switch item {
        case .action, .check: return (item, key)
        default: return (item, nil)
        }
    }

    public var keyEquivalentShortcut: ParsedShortcut? { unwrapped.1 }

    public func keyEquivalent(_ shortcut: ParsedShortcut) -> Self {
        let item = unwrapped.0
        switch item {
        case .action, .check: return .keyEquivalent(item: item, shortcut: shortcut)
        default: return item
        }
    }

    public func enabled(_ value: Bool) -> TrayItem {
        let (item, shortcut) = unwrapped
        let result: Self
        switch item {
        case let .action(id, label, _): result = .action(id: id, label: label, enabled: value)
        case let .check(id, label, checked, _):
            result = .check(id: id, label: label, checked: checked, enabled: value)
        case let .submenu(label, _, children): return .submenu(label: label, enabled: value, items: children)
        case .separator, .keyEquivalent: return item
        }
        return shortcut.map(result.keyEquivalent) ?? result
    }

    public func checked(_ value: Bool) -> TrayItem {
        let (item, shortcut) = unwrapped
        switch item {
        case let .action(id, label, enabled), let .check(id, label, _, enabled):
            let result = Self.check(id: id, label: label, checked: value, enabled: enabled)
            return shortcut.map(result.keyEquivalent) ?? result
        default: return item
        }
    }

    fileprivate var resolved: (TrayNode, [TrayItem]) {
        let (item, shortcut) = unwrapped
        switch item {
        case let .action(id, label, enabled):
            return (.init(action: id, label: label, enabled: enabled, shortcut: shortcut), [])
        case let .check(id, label, checked, enabled):
            return (.init(action: id, label: label, enabled: enabled, checked: checked, shortcut: shortcut), [])
        case let .submenu(label, enabled, children):
            return (.init(label: label, enabled: enabled), children)
        case .separator, .keyEquivalent: return (.init(), [])
        }
    }
}

struct TrayNode: Sendable, Equatable {
    var action: String?
    var label: String?
    var enabled = false
    var checked: Bool?
    var shortcut: ParsedShortcut?
    var submenu: Bool { label != nil && action == nil }
}

extension TrayLabelFormatting {
    public static func win32MenuLabel(_ label: String, shortcut: ParsedShortcut?) -> String {
        let base = win32MenuLabel(label)
        guard let shortcut else { return base }
        let caps = shortcut.menuKeycaps(on: .windows).joined(separator: "+").filter { $0 != "\0" }
        return caps.isEmpty ? base : base + "\t" + caps
    }

    /// DBusMenu v3 uses X keysyms and an array of key sequences (aas).
    public static func dbusMenuShortcut(_ shortcut: ParsedShortcut) -> [[String]] {
        var parts: [String] = []
        if shortcut.mods & ParsedShortcut.ctrlBit != 0 { parts.append("Control") }
        if shortcut.mods & ParsedShortcut.altBit != 0 { parts.append("Alt") }
        if shortcut.mods & ParsedShortcut.shiftBit != 0 { parts.append("Shift") }
        if shortcut.mods & ParsedShortcut.superBit != 0 { parts.append("Super") }
        let name = shortcut.keyName
        switch name {
        case "enter": parts.append("Return")
        case "backspace": parts.append("BackSpace")
        case "pageup": parts.append("Prior")
        case "pagedown": parts.append("Next")
        case "printscreen": parts.append("Print")
        case "quote": parts.append("apostrophe")
        case "backquote": parts.append("grave")
        case "escape", "tab", "delete", "insert", "home", "end", "left", "right", "up", "down":
            parts.append(name.capitalized)
        default:
            if name.hasPrefix("f"), let n = Int(name.dropFirst()), (1...24).contains(n) {
                parts.append("F\(n)")
            } else {
                parts.append(name)
            }
        }
        return [parts]
    }
}

/// Shared bounded native menu tree. IDs are stable across reordering within a
/// parent, but never alias a different action, item kind or submenu branch.
public struct DbusMenuModel: Sendable {
    public enum PropertyValue: Sendable, Equatable {
        case string(String)
        case bool(Bool)
        case int(Int32)
        case shortcut([[String]])
    }

    private enum Kind: Hashable {
        case action(String), check(String), submenu(String), separator
    }
    private struct Key: Hashable {
        let parent: Int32
        let kind: Kind
        let occurrence: Int
    }

    private var nextId: Int32 = 1
    private var assigned: [Key: Int32] = [:]
    private var nodes: [Int32: TrayNode] = [:]
    private var children: [Int32: [Int32]] = [:]
    public private(set) var ids: [Int32] = []
    public private(set) var revision: UInt32 = 1
    public var isEmpty: Bool { ids.isEmpty }

    public init(items: [TrayItem] = []) {
        update(items)
        revision = 1
    }

    @discardableResult
    public mutating func update(_ items: [TrayItem]) -> Bool {
        var next = Self(empty: ())
        next.nextId = nextId
        next.add(items, parent: 0, depth: 0, enabled: true, replacing: self)
        guard nodes != next.nodes || ids != next.ids || children != next.children else { return false }
        next.revision = revision == .max ? 1 : revision + 1
        self = next
        return true
    }
    private init(empty: Void) {}

    private mutating func add(_ items: [TrayItem], parent: Int32, depth: Int,
                              enabled: Bool, replacing previous: Self) {
        var occurrences: [Kind: Int] = [:]
        for item in items {
            var (node, subitems) = item.resolved
            node.enabled = enabled && node.enabled
            let kind: Kind
            if let action = node.action { kind = node.checked == nil ? .action(action) : .check(action) }
            else if let label = node.label { kind = .submenu(label) }
            else { kind = .separator }
            let key = Key(parent: parent, kind: kind, occurrence: occurrences[kind, default: 0])
            occurrences[kind, default: 0] += 1
            let id: Int32
            if let old = previous.assigned[key] {
                id = old
            } else {
                while previous.nodes[nextId] != nil || nodes[nextId] != nil {
                    nextId = nextId == .max ? 1 : nextId + 1
                }
                id = nextId
                nextId = nextId == .max ? 1 : nextId + 1
            }
            assigned[key] = id
            nodes[id] = node
            ids.append(id)
            children[parent, default: []].append(id)
            if node.submenu && depth < 16 {
                add(subitems, parent: id, depth: depth + 1, enabled: node.enabled, replacing: previous)
            }
        }
    }

    public func children(of parent: Int32) -> [Int32] { children[parent] ?? [] }
    func node(_ id: Int32) -> TrayNode? { nodes[id] }

    public func properties(for id: Int32) -> [(String, PropertyValue)] {
        if id == 0 { return [("children-display", .string("submenu"))] }
        guard let node = nodes[id] else { return [] }
        guard let label = node.label else { return [("type", .string("separator"))] }
        var props: [(String, PropertyValue)] = [
            ("type", .string("standard")),
            ("label", .string(TrayLabelFormatting.dbusMenuLabel(label))),
            ("enabled", .bool(node.enabled)),
        ]
        if let checked = node.checked {
            props += [("toggle-type", .string("checkmark")), ("toggle-state", .int(checked ? 1 : 0))]
        }
        if let shortcut = node.shortcut {
            props.append(("shortcut", .shortcut(TrayLabelFormatting.dbusMenuShortcut(shortcut))))
        }
        if node.submenu { props.append(("children-display", .string("submenu"))) }
        return props
    }

    public func actionId(for id: Int32) -> String? {
        guard let node = nodes[id], node.enabled else { return nil }
        return node.action
    }
}
