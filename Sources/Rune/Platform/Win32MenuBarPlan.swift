// Win32 menu bars for standard OS-decorated windows (`native_menu/win32.rs`, upstream 5edfbe9aa).
//
// Each standard window (`!borderless && App.titlebar unset`) gets its own Win32 menu bar holding the
// App's named top-level menus (`NativeMenuLocation.named`) with submenus, separators, checked and
// enabled states, `WM_COMMAND` dispatch and keyboard accelerators. Custom-titlebar and borderless
// windows keep the menu bar unattached so Rune's custom chrome is not clobbered. macOS-only
// `.app` (including `NativeMenuItem.about`) and `.dock` entries are omitted from the Win32 bar.
//
// Planning, label/shortcut formatting, flag calculation, command-ID tables and accelerator matching
// are pure Swift so they compile and test on every platform; `WindowsMenu` builds the native
// `HMENU` tree from the plan through `CRuneWin32/Menus.c`.

/// One allocated Win32 `WM_COMMAND` id's item (`win32::CommandEntry`).
public struct Win32MenuCommandEntry: Sendable, Equatable, Hashable {
    public var id: String
    public var enabled: Bool
}

/// Maps 16-bit Win32 `WM_COMMAND` ids (`commandBase...commandMax`) back to Rune menu item ids
/// (`win32::CommandTable`).
public struct Win32MenuCommandTable: Sendable, Equatable, Hashable {
    public private(set) var entries: [Win32MenuCommandEntry] = []

    public init() {}

    public var count: Int { entries.count }

    /// Allocates the next Win32 command id for `id`, or `nil` once `commandMax` is exhausted.
    public mutating func alloc(_ id: String, enabled: Bool) -> UInt16? {
        guard let offset = UInt16(exactly: entries.count) else { return nil }
        let (commandId, overflow) = Win32MenuBar.commandBase.addingReportingOverflow(offset)
        guard !overflow, commandId <= Win32MenuBar.commandMax else { return nil }
        entries.append(Win32MenuCommandEntry(id: id, enabled: enabled))
        return commandId
    }

    /// Resolves a `WM_COMMAND` id to an enabled item's id, refusing disabled or out-of-range ids.
    public func lookup(_ commandId: UInt16) -> String? {
        guard commandId >= Win32MenuBar.commandBase else { return nil }
        let index = Int(commandId - Win32MenuBar.commandBase)
        guard index < entries.count, entries[index].enabled else { return nil }
        return entries[index].id
    }
}

/// An enabled menu item's keyboard accelerator, active while the Win32 menu bar is attached
/// (`win32::AcceleratorEntry`).
public struct Win32MenuAccelerator: Sendable, Equatable, Hashable {
    /// The logical chord (`Shortcut::matches_key`).
    public var chord: Chord
    /// The physical-key shortcut parsed for Windows (`Shortcut::from_physical_key`), when the key
    /// equivalent names a physical key.
    public var shortcut: ParsedShortcut?
    public var id: String
    public var keysFirst: Bool

    public init(chord: Chord, shortcut: ParsedShortcut?, id: String, keysFirst: Bool) {
        self.chord = chord
        self.shortcut = shortcut
        self.id = id
        self.keysFirst = keysFirst
    }
}

/// One planned entry inside a Win32 popup menu (`win32::EntryPlan`).
public indirect enum Win32MenuEntryPlan: Sendable, Equatable, Hashable {
    case action(commandId: UInt16, label: String, flags: UInt32)
    case separator
    case submenu(label: String, flags: UInt32, children: [Win32MenuEntryPlan])
}

/// One planned top-level menu on the Win32 menu bar (`win32::TopMenuPlan`).
public struct Win32TopMenuPlan: Sendable, Equatable, Hashable {
    /// The `NativeMenuLocation.named` group name.
    public var name: String
    /// The escaped, localized title (`Label::Menu(name)`).
    public var title: String
    public var entries: [Win32MenuEntryPlan]
}

/// Complete Win32 menu bar plan derived from a validated item snapshot (`win32::BarPlan`).
public struct Win32MenuBarPlan: Sendable, Equatable, Hashable {
    public var tops: [Win32TopMenuPlan] = []
    public var commands = Win32MenuCommandTable()
    public var accelerators: [Win32MenuAccelerator] = []

    public init() {}

    /// Returns the first enabled accelerator matching the key press (`win32::find_accelerator`).
    public func findAccelerator(
        physical: PhysicalKeyCode?, logical: KeyEvent?, mods: Mods
    ) -> (id: String, keysFirst: Bool)? {
        Win32MenuBar.findAccelerator(accelerators, physical: physical, logical: logical, mods: mods)
    }
}

/// Pure Win32 menu bar planning (`native_menu/win32.rs`).
public enum Win32MenuBar {
    /// Win32 `MF_*` flag values, kept as plain integers so planning tests run on every OS.
    public static let flagString: UInt32 = 0x0000_0000
    public static let flagGrayed: UInt32 = 0x0000_0001
    public static let flagChecked: UInt32 = 0x0000_0008
    public static let flagPopup: UInt32 = 0x0000_0010
    public static let flagSeparator: UInt32 = 0x0000_0800

    /// First Win32 `WM_COMMAND` id assigned to a menu item, clear of standard dialog ids (`1...11`)
    /// and `WM_SYSCOMMAND`'s `0xF000...` range (`win32::COMMAND_BASE`).
    public static let commandBase: UInt16 = 0x1000
    /// Last Win32 `WM_COMMAND` id assigned to a menu item, inclusive (`win32::COMMAND_MAX`).
    public static let commandMax: UInt16 = 0xEFFF

    /// Whether a window gets a Win32 menu bar: standard OS-decorated windows only. Custom-titlebar
    /// (`App.titlebar`) and borderless windows keep it unattached (`window/host/create/mod.rs`).
    public static func shouldAttach(customTitlebar: Bool, borderless: Bool) -> Bool {
        !customTitlebar && !borderless
    }

    /// Escapes a title so Windows shows it literally: `&` would underline the next character as a
    /// mnemonic and a tab would start the shortcut column (`win32::escape_title`).
    public static func escapeTitle(_ title: String) -> String {
        title.replacingOccurrences(of: "&", with: "&&").replacingOccurrences(of: "\t", with: " ")
    }

    /// Inserts one mnemonic before the first scalar match, escaping all literal ampersands.
    public static func formatTitle(_ title: String, accessKey: Character?) -> String {
        guard let key = accessKey.flatMap(NativeMenuValidator.accessKey) else { return escapeTitle(title) }
        let needle = String(key).lowercased()
        var found = false
        var result = ""
        result.reserveCapacity(title.utf8.count + 4)
        for scalar in title.unicodeScalars {
            switch scalar {
            case "&": result += "&&"
            case "\t": result += " "
            default:
                if !found && String(scalar).lowercased() == needle {
                    result += "&"
                    found = true
                }
                result.unicodeScalars.append(scalar)
            }
        }
        if !found { result += "(&" + String(key).uppercased() + ")" }
        return result
    }

    /// A menu item's title with its right-aligned shortcut hint after a tab (`win32::format_item_label`).
    public static func formatItemLabel(_ title: String, equivalent: Chord?) -> String {
        formatItemLabel(title, accessKey: nil, equivalent: equivalent)
    }

    public static func formatItemLabel(_ title: String, accessKey: Character?, equivalent: Chord?) -> String {
        let escaped = formatTitle(title, accessKey: accessKey)
        guard let equivalent else { return escaped }
        return escaped + "\t" + equivalent.menuKeycaps(on: .windows).joined(separator: "+")
    }

    /// `AppendMenuW` flags for a leaf action item (`win32::action_flags`).
    public static func actionFlags(enabled: Bool, checked: Bool) -> UInt32 {
        flagString | (enabled ? 0 : flagGrayed) | (checked ? flagChecked : 0)
    }

    /// `AppendMenuW` flags for a nested submenu item (`win32::submenu_flags`).
    public static func submenuFlags(enabled: Bool, checked: Bool) -> UInt32 {
        flagString | flagPopup | (enabled ? 0 : flagGrayed) | (checked ? flagChecked : 0)
    }

    /// `AppendMenuW` flags for a top-level menu bar popup (`win32::top_menu_flags`).
    public static func topMenuFlags() -> UInt32 {
        flagString | flagPopup
    }

    /// Our menu command id from `WM_COMMAND`'s `wparam`/`lparam`, or `nil` for child-control
    /// notifications (`lparam != 0`), non-menu notify codes (`HIWORD(wparam) != 0`) or ids outside
    /// `commandBase...commandMax` (`win32::menu_command_id`).
    public static func menuCommandId(wparam: UInt, lparam: Int) -> UInt16? {
        guard lparam == 0 else { return nil }
        guard (wparam >> 16) & 0xFFFF == 0 else { return nil }
        let id = UInt16(truncatingIfNeeded: wparam & 0xFFFF)
        return (commandBase...commandMax).contains(id) ? id : nil
    }

    /// Standard menu bar ordering: File, Edit, app menus (first-seen order), Window, Help (`win32::top_rank`).
    public static func topRank(_ name: String) -> UInt8 {
        switch name {
        case "File": 1
        case "Edit": 2
        case "Window": 4
        case "Help": 5
        default: 3
        }
    }

    /// Plans a Win32 menu bar from `items`, turning each distinct `.named` group into a top-level
    /// menu titled `labelMenu(name)`. `.app` and `.dock` items are macOS-only and omitted
    /// (`win32::plan_menu_bar`).
    public static func plan<State>(
        _ items: [NativeMenuItem<State>],
        labelMenu: (String) -> String
    ) -> Win32MenuBarPlan {
        var groups: [(name: String, items: [NativeMenuItem<State>])] = []
        for item in items {
            guard case .named(let name) = item.location else { continue }
            if let index = groups.firstIndex(where: { $0.name == name }) {
                groups[index].items.append(item)
            } else {
                let position = groups.firstIndex { topRank($0.name) > topRank(name) } ?? groups.count
                groups.insert((name, [item]), at: position)
            }
        }
        var plan = Win32MenuBarPlan()
        for group in groups {
            let entries = planEntries(group.items, ancestorsEnabled: true,
                                      commands: &plan.commands, accelerators: &plan.accelerators)
            let key = group.items.lazy.compactMap { $0.menuAccessKeyChar }.first
            let title = formatTitle(labelMenu(group.name), accessKey: key)
            plan.tops.append(Win32TopMenuPlan(name: group.name, title: title, entries: entries))
        }
        return plan
    }

    static func orderEntries<State>(_ entries: [NativeMenuItem<State>]) -> [NativeMenuItem<State>] {
        NativeMenuValidator.orderEntries(entries)
    }

    private static func planEntries<State>(
        _ entries: [NativeMenuItem<State>],
        ancestorsEnabled: Bool,
        commands: inout Win32MenuCommandTable,
        accelerators: inout [Win32MenuAccelerator]
    ) -> [Win32MenuEntryPlan] {
        var out: [Win32MenuEntryPlan] = []
        for item in orderEntries(entries) {
            if item.isSeparator {
                out.append(.separator)
            } else if let children = item.submenuItems {
                let enabled = ancestorsEnabled && item.enabled
                let planned = planEntries(children, ancestorsEnabled: enabled,
                                          commands: &commands, accelerators: &accelerators)
                out.append(.submenu(label: formatTitle(item.title, accessKey: item.accessKeyChar),
                                    flags: submenuFlags(enabled: enabled, checked: item.checked),
                                    children: planned))
            } else {
                let enabled = ancestorsEnabled && item.enabled
                guard let commandId = commands.alloc(item.id, enabled: enabled) else { continue }
                let chord = item.keyEquivalent.flatMap(Chord.init(parsing:))
                if enabled, let chord, let spec = item.keyEquivalent {
                    accelerators.append(Win32MenuAccelerator(
                        chord: chord,
                        shortcut: try? ParsedShortcut.parseOn(spec, platform: .windows),
                        id: item.id,
                        keysFirst: item.keysFirst))
                }
                out.append(.action(commandId: commandId,
                                   label: formatItemLabel(item.title, accessKey: item.accessKeyChar, equivalent: chord),
                                   flags: actionFlags(enabled: enabled, checked: item.checked)))
            }
        }
        return out
    }

    /// Whether a key press matches an accelerator (`win32::matches_accelerator`). Letter and digit
    /// shortcuts follow the logical character when mapped (so alternate layouts such as Dvorak
    /// match their keycaps); other keys (F-keys, arrows, punctuation) and unmapped chords fall back
    /// to physical key + modifiers.
    public static func matchesAccelerator(
        _ accelerator: Win32MenuAccelerator,
        physical: PhysicalKeyCode?,
        logical: KeyEvent?,
        mods: Mods
    ) -> Bool {
        if let logical, accelerator.chord.matches(logical, on: .windows) { return true }
        guard let shortcut = accelerator.shortcut else { return false }
        let isAlphanumeric = shortcut.keyName.count == 1
            && shortcut.keyName.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) }
        if isAlphanumeric && logical != nil { return false }
        guard let physical,
              let pressed = try? ParsedShortcut.fromPhysicalKey(physical, mods: mods, platform: .windows) else { return false }
        return pressed == shortcut
    }

    /// The first enabled accelerator matching the key press (`win32::find_accelerator`).
    public static func findAccelerator(
        _ accelerators: [Win32MenuAccelerator],
        physical: PhysicalKeyCode?,
        logical: KeyEvent?,
        mods: Mods
    ) -> (id: String, keysFirst: Bool)? {
        accelerators.first { matchesAccelerator($0, physical: physical, logical: logical, mods: mods) }
            .map { ($0.id, $0.keysFirst) }
    }
}
