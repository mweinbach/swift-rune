import Foundation

/// AppKit `NSEventModifierFlags` bits for menu key equivalents (`native_menu/key_equivalent.rs`).
/// Never includes the function-key flag, which AppKit draws as a globe glyph.
public struct MenuKeyEquivalent: Sendable, Equatable {
    public static let shiftMask: UInt = 1 << 17
    public static let controlMask: UInt = 1 << 18
    public static let optionMask: UInt = 1 << 19
    public static let commandMask: UInt = 1 << 20

    public var key: String
    public var modifierMask: UInt

    public init(key: String, modifierMask: UInt) {
        self.key = key
        self.modifierMask = modifierMask
    }

    public init(chord: Chord) {
        let scalar: UInt32
        switch chord.key {
        case .escape: scalar = 0x1b
        case .enter: scalar = 0x0d
        case .tab: scalar = 9
        case .backspace: scalar = 8
        case .space: scalar = 32
        case .arrowUp: scalar = 0xf700
        case .arrowDown: scalar = 0xf701
        case .arrowLeft: scalar = 0xf702
        case .arrowRight: scalar = 0xf703
        case .insert: scalar = 0xf727
        case .delete: scalar = 0xf728
        case .home: scalar = 0xf729
        case .end: scalar = 0xf72b
        case .pageUp: scalar = 0xf72c
        case .pageDown: scalar = 0xf72d
        case .f(let n) where (1...24).contains(n):
            scalar = 0xf704 + UInt32(n - 1)
        case .command, .text, .f, .contextMenu, .printScreen, .capsLock, .numLock, .scrollLock, .modeChange, .groupNext, .media, .browserBack, .browserForward, .pause, .modifier:
            scalar = 0
        }

        if scalar != 0, let unicode = UnicodeScalar(scalar) {
            self.key = String(unicode)
        } else {
            switch chord.key {
            case .command(let ch):
                self.key = String(ch).lowercased()
            case .text(let str):
                self.key = str.lowercased()
            default:
                self.key = ""
            }
        }

        self.modifierMask = chord.mods(on: .mac).reduce(into: 0) { mask, modifier in
            switch modifier {
            case .ctrl: mask |= Self.controlMask
            case .alt: mask |= Self.optionMask
            case .shift: mask |= Self.shiftMask
            case .primary, .super: mask |= Self.commandMask
            case .hyper: break
            }
        }
    }

    /// Parses an accelerator string (`"cmd+b"`, `"mod+shift+z"`) into a menu key equivalent.
    public init?(parsing spec: String) {
        guard let chord = Chord(parsing: spec) else { return nil }
        self.init(chord: chord)
    }
}

/// What a standard macOS menu item does (`native_menu/standard.rs`).
public enum StandardMenuRole: String, Sendable, Equatable, CaseIterable {
    case undo
    case redo
    case cut
    case copy
    case paste
    case selectAll
    case minimize
    case zoom
    case close
    case bringAllToFront
}

/// Key-down event snapshot as AppKit reports it (`charactersIgnoringModifiers` + modifier flags).
public struct StandardKeyDown: Sendable, Equatable, DefaultInitializable {
    public var chars: String
    public var cmd: Bool
    public var shift: Bool
    public var alt: Bool
    public var ctrl: Bool

    public init() {
        self.chars = ""
        self.cmd = false
        self.shift = false
        self.alt = false
        self.ctrl = false
    }

    public init(chars: String, cmd: Bool = false, shift: Bool = false, alt: Bool = false, ctrl: Bool = false) {
        self.chars = chars
        self.cmd = cmd
        self.shift = shift
        self.alt = alt
        self.ctrl = ctrl
    }
}

public protocol DefaultInitializable {
    init()
}

/// A key equivalent as AppKit matches it (`key` lowercased; uppercase implies `shift`).
public struct StandardEquivalent: Sendable, Equatable, Hashable {
    public var key: String
    public var cmd: Bool
    public var shift: Bool
    public var alt: Bool
    public var ctrl: Bool

    public init?(key: String, cmd: Bool, shift: Bool, alt: Bool, ctrl: Bool) {
        guard !key.isEmpty else { return nil }
        let lower = key.lowercased()
        self.key = lower
        self.cmd = cmd
        self.shift = shift || (lower != key)
        self.alt = alt
        self.ctrl = ctrl
    }
}

/// Routing decision for a standard menu action reaching a Rune view (`native_menu/standard.rs`).
public struct StandardMenuRoute: Sendable, Equatable {
    public var current: Bool
    public var thenButton: Bool

    public init(current: Bool, thenButton: Bool) {
        self.current = current
        self.thenButton = thenButton
    }
}

/// Descriptor for one of the standard Edit / Window items (`native_menu/standard.rs`).
public struct StandardMenuItem: Sendable, Equatable {
    public let role: StandardMenuRole
    public let menu: String
    public let title: String
    public let action: String
    public let key: Character
    public let shift: Bool
    public let separatorBefore: Bool
    public let keyCode: UInt16

    public static let items: [StandardMenuItem] = [
        StandardMenuItem(role: .undo, menu: "Edit", title: "Undo", action: "undo:", key: "z", shift: false, separatorBefore: false, keyCode: 0x06),
        StandardMenuItem(role: .redo, menu: "Edit", title: "Redo", action: "redo:", key: "z", shift: true, separatorBefore: false, keyCode: 0x06),
        StandardMenuItem(role: .cut, menu: "Edit", title: "Cut", action: "cut:", key: "x", shift: false, separatorBefore: true, keyCode: 0x07),
        StandardMenuItem(role: .copy, menu: "Edit", title: "Copy", action: "copy:", key: "c", shift: false, separatorBefore: false, keyCode: 0x08),
        StandardMenuItem(role: .paste, menu: "Edit", title: "Paste", action: "paste:", key: "v", shift: false, separatorBefore: false, keyCode: 0x09),
        StandardMenuItem(role: .selectAll, menu: "Edit", title: "Select All", action: "selectAll:", key: "a", shift: false, separatorBefore: false, keyCode: 0x00),
        StandardMenuItem(role: .minimize, menu: "Window", title: "Minimize", action: "performMiniaturize:", key: "m", shift: false, separatorBefore: false, keyCode: 0x2e),
        StandardMenuItem(role: .zoom, menu: "Window", title: "Zoom", action: "performZoom:", key: "\0", shift: false, separatorBefore: false, keyCode: 0),
        StandardMenuItem(role: .close, menu: "Window", title: "Close", action: "performClose:", key: "w", shift: false, separatorBefore: false, keyCode: 0x0d),
        StandardMenuItem(role: .bringAllToFront, menu: "Window", title: "Bring All to Front", action: "arrangeInFront:", key: "\0", shift: false, separatorBefore: true, keyCode: 0),
    ]

    public static func byAction(_ action: String) -> StandardMenuItem? {
        items.first { $0.action == action }
    }

    /// True if this standard item has a non-empty key equivalent.
    public var hasKeyEquivalent: Bool { key != "\0" }

    public var label: RuneLabel {
        switch role {
        case .undo: return .undo
        case .redo: return .redo
        case .cut: return .cut
        case .copy: return .copy
        case .paste: return .paste
        case .selectAll: return .selectAll
        case .minimize: return .minimize
        case .zoom: return .menu("Zoom")
        case .close: return .close
        case .bringAllToFront: return .menu("Bring All to Front")
        }
    }

    public func matches(_ keyDown: StandardKeyDown) -> Bool {
        guard hasKeyEquivalent else { return false }
        return keyDown.chars.lowercased() == String(self.key)
            && keyDown.cmd
            && keyDown.shift == self.shift
            && !keyDown.alt
            && !keyDown.ctrl
    }

    public var equivalent: StandardEquivalent? {
        guard hasKeyEquivalent else { return nil }
        return StandardEquivalent(key: String(key), cmd: true, shift: shift, alt: false, ctrl: false)
    }

    /// Returns the yieldable key equivalent of a standard or built-in Quit item (`standard.rs::yieldable_equivalent`, `#1904`).
    public static func yieldableEquivalent(
        inAppMenu: Bool,
        isStandard: Bool,
        hasTarget: Bool,
        action: String?
    ) -> StandardEquivalent? {
        if inAppMenu && !hasTarget && action == "terminate:" {
            return StandardEquivalent(key: "q", cmd: true, shift: false, alt: false, ctrl: false)
        }
        if isStandard, let action, let std = byAction(action) {
            return std.equivalent
        }
        return nil
    }

    /// Descriptor used to resolve key equivalent yields across the menu bar (`standard.rs::YieldItem`).
    public struct YieldItem: Sendable, Equatable {
        public var inAppMenu: Bool
        public var isStandard: Bool
        public var hasTarget: Bool
        public var action: String?
        public var equivalent: StandardEquivalent?

        public init(
            inAppMenu: Bool,
            isStandard: Bool,
            hasTarget: Bool,
            action: String?,
            equivalent: StandardEquivalent?
        ) {
            self.inAppMenu = inAppMenu
            self.isStandard = isStandard
            self.hasTarget = hasTarget
            self.action = action
            self.equivalent = equivalent
        }
    }

    /// Resolves effective key strings across items, yielding built-in Quit `⌘Q` and standard items
    /// whenever a custom item claims the same chord (`standard.rs::resolve_yields`, `#1904`).
    public static func resolveYields(_ items: [YieldItem]) -> [String] {
        var claimed = Set<StandardEquivalent>()
        for item in items {
            if yieldableEquivalent(
                inAppMenu: item.inAppMenu,
                isStandard: item.isStandard,
                hasTarget: item.hasTarget,
                action: item.action
            ) == nil, let eq = item.equivalent {
                claimed.insert(eq)
            }
        }
        return items.map { item in
            if let yieldable = yieldableEquivalent(
                inAppMenu: item.inAppMenu,
                isStandard: item.isStandard,
                hasTarget: item.hasTarget,
                action: item.action
            ) {
                return claimed.contains(yieldable) ? "" : yieldable.key
            }
            return item.equivalent?.key ?? ""
        }
    }

    /// Mac top-level menu placement: App (0), File (1), Edit (2), app menus (3), Window (4), Help (5).
    public static func topIndex(name: String, tops: [String]) -> Int {
        func rank(_ n: String) -> UInt8 {
            switch n {
            case "File": return 1
            case "Edit": return 2
            case "Window": return 4
            case "Help": return 5
            default: return 3
            }
        }
        let targetRank = rank(name)
        if tops.count > 1 {
            for i in 1..<tops.count {
                if rank(tops[i]) > targetRank {
                    return i
                }
            }
        }
        return tops.count
    }

    public func route(hasButton: Bool, current: StandardKeyDown?) -> StandardMenuRoute {
        StandardMenuRoute(
            current: current.map { matches($0) } ?? false,
            thenButton: hasButton && (role == .close || role == .minimize)
        )
    }

    public static func isWinitDefault(topCount: Int, appMenuActions: [String?]) -> Bool {
        topCount == 1
            && appMenuActions.first == .some("orderFrontStandardAboutPanel:")
            && appMenuActions.last == .some("terminate:")
    }
}

/// Defers menu-bar creation on launch until the first window presents its first frame
/// (`native_menu/bar_wait.rs`, `#1717`).
public struct MenuBarWait: Sendable, Equatable {
    public struct Owed: Sendable, Equatable {
        public var standard: Bool?
        public init(standard: Bool?) { self.standard = standard }
    }

    public private(set) var waits: Bool = false
    private var standardOptIn: Bool? = nil

    public init() {}

    /// Marks the launch menu bar as waiting for the first frame.
    public mutating func begin() {
        waits = true
    }

    /// Records a window start's `standardMenus` preference; returns `true` if deferred.
    @discardableResult
    public mutating func standard(_ optIn: Bool) -> Bool {
        if waits {
            standardOptIn = (standardOptIn ?? false) || optIn
        }
        return waits
    }

    /// Ends the wait once, returning what menu-bar initialization is owed.
    public mutating func end() -> Owed? {
        guard waits else { return nil }
        waits = false
        let std = standardOptIn
        standardOptIn = nil
        return Owed(standard: std)
    }
}

/// Platform-agnostic validation and lookup for native menu items (`native_menu/mod.rs`).
public enum NativeMenuValidator {
    /// Orders entries within one menu by `afterId`, matching macOS's anchor semantics: items naming
    /// the same anchor chain in the order given, and an anchor not in this menu appends at the end
    /// (`win32::order_entries`).
    package static func orderEntries<State>(_ entries: [NativeMenuItem<State>]) -> [NativeMenuItem<State>] {
        var ordered: [Int] = []
        // The last item placed after each anchor, so chained items keep their order.
        var chained: [(anchor: String, offset: Int)] = []
        for (offset, entry) in entries.enumerated() {
            var insertAt: (anchor: String, index: Int)?
            if let anchor = entry.afterId {
                let position = chained.first(where: { $0.anchor == anchor })
                    .flatMap { link in ordered.firstIndex(of: link.offset) }
                    ?? ordered.firstIndex { !entries[$0].isSeparator && entries[$0].id == anchor }
                insertAt = position.map { (anchor, $0 + 1) }
            }
            if let insertAt {
                ordered.insert(offset, at: insertAt.index)
                chained.removeAll { $0.anchor == insertAt.anchor }
                chained.append((insertAt.anchor, offset))
            } else {
                ordered.append(offset)
            }
        }
        return ordered.map { entries[$0] }
    }

    package static func accessKey(_ key: Character) -> Character? {
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first,
              !scalar.properties.isWhitespace, scalar.properties.generalCategory != .control, key != "&" else { return nil }
        return key
    }

    public static func validate<State>(_ items: [NativeMenuItem<State>]) throws {
        var ids = Set<String>()
        var aboutCount = 0
        try validateList(items, parent: nil, ids: &ids, aboutCount: &aboutCount)
    }

    private static func validateList<State>(
        _ items: [NativeMenuItem<State>],
        parent: NativeMenuLocation?,
        ids: inout Set<String>,
        aboutCount: inout Int
    ) throws {
        for item in items {
            // Older Swift declarations may restate the same parent section on a leaf.
            if let parent, item.location != .app, item.location != parent || item.location == .dock {
                throw MenuError.invalid("submenu item cannot set menu or dock")
            }
            if parent == nil, case .named(let title) = item.location,
               title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw MenuError.invalid("empty menu title")
            }
            if item.isSeparator { continue }
            if item.replacesAbout {
                if parent != nil || item.location != .app {
                    throw MenuError.invalid("MenuItem.about must live in the app menu")
                }
                if item.afterId != nil { throw MenuError.invalid("about item cannot use after") }
                if item.isAlternate { throw MenuError.invalid("about item cannot be an alternate") }
                aboutCount += 1
                if aboutCount > 1 {
                    throw MenuError.invalid("at most one MenuItem.about item is allowed")
                }
            }
            if let children = item.submenuItems {
                guard !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MenuError.invalid("empty submenu title")
                }
                try validateList(children, parent: parent ?? item.location, ids: &ids, aboutCount: &aboutCount)
                continue
            }
            if item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw MenuError.invalid("empty id or title")
            }
            if !ids.insert(item.id).inserted {
                throw MenuError.invalid("duplicate id \(item.id)")
            }
        }
    }

    public static func lookupIndex<State>(selector: String, in items: [NativeMenuItem<State>]) throws -> Int {
        let nonSep = items.enumerated().filter { !$0.element.isSeparator }
        let index: Int
        if let byId = nonSep.first(where: { $0.element.id == selector }) {
            index = byId.offset
        } else {
            let matches = nonSep.filter { $0.element.title == selector }
            guard let first = matches.first else {
                throw MenuError.unknownItem(selector)
            }
            if matches.count > 1 {
                throw MenuError.ambiguousTitle(selector)
            }
            index = first.offset
        }
        guard items[index].enabled else {
            throw MenuError.disabled(selector)
        }
        return index
    }

    /// Recursively locates an action item by id or unique title across top-level and nested submenus (`#1944`).
    public static func lookupItem<State>(selector: String, in items: [NativeMenuItem<State>]) throws -> NativeMenuItem<State> {
        var flat: [(item: NativeMenuItem<State>, ancestorEnabled: Bool)] = []
        func flatten(_ list: [NativeMenuItem<State>], parentEnabled: Bool) {
            for entry in list {
                if entry.isSeparator { continue }
                let effEnabled = parentEnabled && entry.enabled
                if let children = entry.submenuItems {
                    flatten(children, parentEnabled: effEnabled)
                } else {
                    flat.append((entry, effEnabled))
                }
            }
        }
        flatten(items, parentEnabled: true)
        let match: (item: NativeMenuItem<State>, ancestorEnabled: Bool)
        if let byId = flat.first(where: { $0.item.id == selector }) {
            match = byId
        } else {
            let matches = flat.filter { $0.item.title == selector }
            guard let first = matches.first else {
                throw MenuError.unknownItem(selector)
            }
            if matches.count > 1 {
                throw MenuError.ambiguousTitle(selector)
            }
            match = first
        }
        guard match.ancestorEnabled else {
            throw MenuError.disabled(selector)
        }
        return match.item
    }
}

extension Chord {
    /// Logical keycaps matching menu accelerators (`Shortcut::menu_keycaps`, independent of keyboard layout).
    public func menuKeycaps(on platform: KeyPlatform = .current) -> [String] {
        var caps: [String] = mods(on: platform).map { mod in
            switch (mod, platform) {
            case (.primary, .mac), (.super, .mac): return "⌘"
            case (.ctrl, .mac): return "⌃"
            case (.alt, .mac): return "⌥"
            case (.shift, .mac): return "⇧"
            case (.primary, _), (.ctrl, _): return "Ctrl"
            case (.alt, _): return "Alt"
            case (.shift, _): return "Shift"
            case (.super, .windows): return "Win"
            case (.super, .linux): return "Super"
            case (.hyper, _): return "Hyper"
            }
        }
        let mac = platform.isMac
        let keyString: String
        switch chordKey {
        case .char(" "): keyString = "Space"
        case .char(let c): keyString = String(c).uppercased()
        case .enter: keyString = mac ? "↩" : "Enter"
        case .tab: keyString = mac ? "⇥" : "Tab"
        case .escape: keyString = mac ? "⎋" : "Esc"
        case .backspace: keyString = mac ? "⌫" : "Backspace"
        case .delete: keyString = mac ? "⌦" : "Delete"
        case .insert: keyString = "Insert"
        case .home: keyString = mac ? "↖" : "Home"
        case .end: keyString = mac ? "↘" : "End"
        case .pageUp: keyString = mac ? "⇞" : (platform == .linux ? "PageUp" : "Page Up")
        case .pageDown: keyString = mac ? "⇟" : (platform == .linux ? "PageDown" : "Page Down")
        case .arrowLeft: keyString = mac ? "←" : "Left"
        case .arrowRight: keyString = mac ? "→" : "Right"
        case .arrowUp: keyString = mac ? "↑" : "Up"
        case .arrowDown: keyString = mac ? "↓" : "Down"
        case .function(let n): keyString = "F\(n)"
        case .contextMenu: keyString = "Menu"
        case .printScreen: keyString = "Print Screen"
        case .capsLock: keyString = mac ? "⇪" : "Caps Lock"
        case .numLock: keyString = "Num Lock"
        case .scrollLock: keyString = "Scroll Lock"
        case .modeChange: keyString = "Mode Change"
        case .groupNext: keyString = "Group Next"
        case .media(let key): keyString = key.keycapLabel
        case .browserBack: keyString = "Back"
        case .browserForward: keyString = "Forward"
        case .pause: keyString = "Pause"
        }
        caps.append(keyString)
        return caps
    }
}
