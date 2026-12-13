// crates/rune/src/native_menu/ios.rs
// A menu snapshot contains data only. Application state and callbacks stay
// in AppMenuBridge and each queued command verifies its source revision again.
struct IOSMenuKey: Equatable, Sendable {
    enum Input: Equatable, Sendable {
        case literal(String)
        case special(PhysicalKeyCode)
    }

    let input: Input
    let modifiers: UInt

    init?(_ shortcut: ParsedShortcut) {
        guard let key = shortcut.physicalKey else { return nil }
        switch key {
        case .escape, .arrowUp, .arrowDown, .arrowLeft, .arrowRight, .pageUp, .pageDown,
             .home, .end, .delete, .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
            input = .special(key)
        case .enter: input = .literal("\r")
        case .backspace: input = .literal("\u{8}")
        case .tab: input = .literal("\t")
        case .space: input = .literal(" ")
        default:
            guard let character = IOSKeys.usChar(key) else { return nil }
            input = .literal(String(character).lowercased())
        }
        let mods = shortcut.modifiers(on: .mac)
        var flags: UInt = 0
        if mods.shift { flags |= 1 << 17 }
        if mods.ctrl { flags |= 1 << 18 }
        if mods.alt { flags |= 1 << 19 }
        if mods.logo { flags |= 1 << 20 }
        modifiers = flags
    }
}

struct IOSMenuToken: Equatable, Sendable {
    var generation: UInt64
    var command: UInt32

    var encoded: String { "rune:\(generation):\(command)" }
    static func decode(_ raw: String) -> Self? {
        let fields = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "rune",
              let generation = UInt64(fields[1]), let command = UInt32(fields[2]) else { return nil }
        return Self(generation: generation, command: command)
    }
}

struct IOSMenuValidation: Equatable, Sendable {
    let enabled: Bool
    let checked: Bool

    static let stale = Self(enabled: false, checked: false)

    func applying(to attributes: UInt) -> UInt {
        enabled ? attributes & ~1 : attributes | 1
    }
}

struct IOSMenuPlan: Sendable {
    enum Entry: Equatable, Sendable {
        case command(UInt32)
        case submenu(String, [[Entry]])
    }

    struct Command: Equatable, Sendable {
        var id: String
        var title: String
        var key: IOSMenuKey?
        var priority: Bool
        var validation: IOSMenuValidation
    }

    struct Top: Equatable, Sendable {
        var name: String
        var title: String
        var sections: [[Entry]]

        var systemID: String? {
            switch name {
            case "File", "Edit", "Format", "View", "Window", "Help":
                return "com.apple.menu." + name.lowercased()
            default: return nil
            }
        }
    }

    private(set) var commands: [Command] = []
    private(set) var about: Entry?
    private(set) var application: [[Entry]] = []
    private(set) var top: [Top] = []
    var isEmpty: Bool { about == nil && application.isEmpty && top.isEmpty }

    private static func rank(_ title: String) -> Int {
        switch title {
        case "File": return 1
        case "Edit": return 2
        case "Format": return 3
        case "View": return 4
        case "Window": return 6
        case "Help": return 7
        default: return 5
        }
    }

    init() {}

    init<State>(_ items: [NativeMenuItem<State>], label: (String) -> String = { $0 }) {
        var appItems: [NativeMenuItem<State>] = []
        var groups: [(String, [NativeMenuItem<State>])] = []
        for item in items {
            switch item.location {
            case .dock: continue
            case .app:
                if item.replacesAbout && about == nil { about = add(item, enabled: true) }
                else { appItems.append(item) }
            case .named(let name):
                if let i = groups.firstIndex(where: { $0.0.utf8.elementsEqual(name.utf8) }) {
                    groups[i].1.append(item)
                } else {
                    let i = groups.firstIndex { Self.rank($0.0) > Self.rank(name) } ?? groups.count
                    groups.insert((name, [item]), at: i)
                }
            }
        }
        application = sections(appItems, enabled: true)
        for (name, group) in groups {
            let body = sections(group, enabled: true)
            if !body.isEmpty { top.append(Top(name: name, title: label(name), sections: body)) }
        }
    }

    private mutating func add<State>(_ item: NativeMenuItem<State>, enabled: Bool) -> Entry? {
        guard let command = UInt32(exactly: commands.count) else { return nil }
        let shortcut = item.keyEquivalent.flatMap { try? ParsedShortcut.parseOn($0, platform: .mac) }
        commands.append(Command(id: item.id, title: item.title, key: shortcut.flatMap(IOSMenuKey.init),
                                priority: !item.keysFirst,
                                validation: .init(enabled: enabled && item.enabled, checked: item.checked)))
        return .command(command)
    }

    private mutating func sections<State>(_ items: [NativeMenuItem<State>], enabled: Bool) -> [[Entry]] {
        var result: [[Entry]] = []
        var current: [Entry] = []
        for item in NativeMenuValidator.orderEntries(items) {
            if item.isSeparator {
                if !current.isEmpty { result.append(current); current = [] }
            } else if let children = item.submenuItems {
                let body = sections(children, enabled: enabled && item.enabled)
                current.append(.submenu(item.title, body))
            } else if let command = add(item, enabled: enabled) {
                current.append(command)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    subscript(_ id: UInt32) -> Command? {
        guard let index = Int(exactly: id), commands.indices.contains(index) else { return nil }
        return commands[index]
    }
}

/// All live accesses are owned by the UIKit main actor. Menu mutation never
/// holds application locks across labels, dispatch or a system menu rebuild.
struct IOSMenuStore {
    typealias Sink = (String) -> Void
    private(set) var generation: UInt64 = 0
    private(set) var owner: UInt64 = 0
    private(set) var plan = IOSMenuPlan()
    private var sink: Sink?

    private mutating func advance() {
        generation &+= 1
        if generation == 0 { generation = 1 }
    }

    @discardableResult
    mutating func sync(_ id: UInt64, plan next: IOSMenuPlan?, sink: @escaping Sink) -> Bool {
        guard id != 0, owner == 0 || id == owner else { return false }
        guard let next else { return clear(id) }
        advance()
        owner = id
        plan = next
        self.sink = sink
        return true
    }

    mutating func releaseForClaim(_ id: UInt64) -> Bool {
        guard owner != id else { return false }
        if owner != 0 { _ = clear(owner) }
        return true
    }

    @discardableResult
    mutating func clear(_ id: UInt64) -> Bool {
        guard owner != 0 && owner == id else { return false }
        advance()
        owner = 0
        plan = IOSMenuPlan()
        sink = nil
        return true
    }

    func validate(_ token: IOSMenuToken) -> IOSMenuValidation {
        guard owner != 0, token.generation == generation else { return .stale }
        return plan[token.command]?.validation ?? .stale
    }

    func canPerform(_ token: IOSMenuToken?) -> Bool {
        guard owner != 0, !plan.commands.isEmpty else { return false }
        guard let token else { return true }
        return token.generation == generation && plan[token.command] != nil
    }

    func dispatch(_ token: IOSMenuToken) -> (Sink, String)? {
        guard token.generation == generation, let sink,
              let entry = plan[token.command], entry.validation.enabled else { return nil }
        return (sink, entry.id)
    }
}
