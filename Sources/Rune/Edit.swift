import Foundation

public extension KeyPlatform {
    /// Resolves a browser's `navigator.userAgentData.platform` (preferred) and
    /// `navigator.platform` (fallback) into a `KeyPlatform`
    /// (`crates/rune-edit/src/keys.rs::from_browser_platform`, upstream `0e90ba8cf`).
    static func fromBrowserPlatform(
        userAgentDataPlatform: String?,
        navigatorPlatform: String?
    ) -> KeyPlatform {
        let uad = userAgentDataPlatform?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nav = navigatorPlatform?.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw: String
        if let uad, !uad.isEmpty, uad.lowercased() != "unknown" {
            raw = uad
        } else if let nav, !nav.isEmpty {
            raw = nav
        } else {
            raw = ""
        }
        let lower = raw.lowercased()
        if ["mac", "iphone", "ipad", "ipod", "ios"].contains(where: { lower.hasPrefix($0) }) {
            return .mac
        } else if lower.hasPrefix("win") {
            return .windows
        } else {
            return .linux
        }
    }
}

/// Keyboard modifier flags (`rune::Mods`).
public struct Mods: Sendable, Hashable, Codable {
    public var shift: Bool
    public var ctrl: Bool
    public var alt: Bool
    public var cmd: Bool
    public var logo: Bool

    public init(
        shift: Bool = false,
        ctrl: Bool = false,
        alt: Bool = false,
        cmd: Bool = false,
        logo: Bool = false
    ) {
        self.shift = shift
        self.ctrl = ctrl
        self.alt = alt
        self.cmd = cmd
        self.logo = logo
    }

    public static let none = Mods()

    /// A native Apple Command, or a scripted Command independent of the physical Control key.
    internal var isTextLineCommand: Bool { isTextLineCommand(on: .current) }

    internal func isTextLineCommand(on platform: KeyPlatform) -> Bool {
        platform.isMac ? ChordBits.held(self, platform: platform) & ChordBits.primary != 0 : cmd && !ctrl && !logo
    }

    /// Platform primary shortcut modifier (`cmd` on Apple window hosts, `ctrl` elsewhere).
    public var primaryCommand: Bool {
        KeyPlatform.current.isMac ? cmd : ctrl
    }
}

/// Logical key identifier (`rune::Key`).
public enum Key: Sendable, Hashable {
    case text(String)
    case command(Character)
    case enter
    case tab
    case escape
    case backspace
    case delete
    case insert
    case space
    case arrowLeft
    case arrowRight
    case arrowUp
    case arrowDown
    case home
    case end
    case pageUp
    case pageDown
    case f(UInt8)
    case contextMenu
    case printScreen
    /// Caps Lock (`39ebfbf6f`). Text fields ignore it; apps can bind it.
    case capsLock
    /// Num Lock. Text fields ignore it; apps can bind it.
    case numLock
    case scrollLock
    /// Mode change / layout mode switch (`Mode_switch`, DOM `"ModeChange"`). Text fields ignore it.
    case modeChange
    /// Next keyboard layout group (`ISO_Next_Group`, DOM `"GroupNext"`). Text fields ignore it.
    case groupNext
    /// Hardware media transport. Dispatch requires the window to opt in with mediaKeys().
    case media(MediaKey)
    case browserBack, browserForward
    case pause
    case modifier(ModifierKey, pressed: Bool)

    public static func named(_ raw: String) -> Key? {
        guard let ck = ChordTable.chordKey(named: raw) else { return nil }
        return ChordTable.key(from: ck, hasPrimary: false)
    }
}

/// Keyboard press/release event (`rune::KeyEvent`).
public struct KeyEvent: Sendable, Hashable {
    public var key: Key
    public var mods: Mods

    public init(key: Key, mods: Mods = .none) {
        self.key = key
        self.mods = mods
    }
}

/// Parsed keyboard shortcut chord (`"mod+shift+k"`, `"cmd+s"`, `"escape"`, `"alt+up"`).
public struct Chord: Sendable, Hashable, CustomStringConvertible {
    public var mods: Mods
    public var key: Key
    internal let chordModBits: UInt8
    public let chordKey: ChordKey

    public static func == (lhs: Chord, rhs: Chord) -> Bool {
        lhs.chordModBits == rhs.chordModBits && lhs.chordKey == rhs.chordKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(chordModBits)
        hasher.combine(chordKey)
    }

    public init(mods: Mods = .none, key: Key) {
        self.chordModBits = ChordBits.bitsFromMods(mods)
        self.chordKey = ChordTable.chordKey(from: key) ?? .escape
        self.mods = mods
        self.key = key
    }

    public init(chordMods: [ChordMod], key chordKey: ChordKey, platform: KeyPlatform = .current) {
        var bits = chordMods.reduce(UInt8(0)) { $0 | $1.bit }
        if chordKey == .char("{") || chordKey == .char("}") { bits |= ChordBits.shift }
        let chordKey: ChordKey = switch chordKey {
        case .char("{"): .char("[")
        case .char("}"): .char("]")
        case .char("\t"): .tab
        case .char("\n"), .char("\r"): .enter
        case .char("\u{1b}"): .escape
        case .char("\u{8}"): .backspace
        case .char("\u{7f}"): .delete
        case .char(let c) where c.isASCII: .char(ChordTable.lowerChar(c))
        case .function(let n): .function(min(24, max(1, n)))
        default: chordKey
        }
        self.chordModBits = bits
        self.chordKey = chordKey
        let resolvedMods = ChordBits.modsFromBits(bits, platform: platform)
        self.mods = resolvedMods
        let hasPrimary = (ChordBits.fold(bits, platform: platform) & ChordBits.primary) != 0
        self.key = ChordTable.key(from: chordKey, hasPrimary: hasPrimary)
    }

    /// Parses `spec` with platform-specific `mod` resolution (`chord.rs:248`, `KeyPlatform`).
    public static func parse(_ spec: String, platform: KeyPlatform) throws -> Chord {
        let parsed = try parse(spec)
        var list: [ChordMod] = []
        if (parsed.chordModBits & ChordBits.primary) != 0 { list.append(.primary) }
        if (parsed.chordModBits & ChordBits.ctrl) != 0 { list.append(.ctrl) }
        if (parsed.chordModBits & ChordBits.alt) != 0 { list.append(.alt) }
        if (parsed.chordModBits & ChordBits.shift) != 0 { list.append(.shift) }
        if (parsed.chordModBits & ChordBits.super) != 0 { list.append(.super) }
        if (parsed.chordModBits & ChordBits.hyper) != 0 { list.append(.hyper) }
        return Chord(chordMods: list, key: parsed.chordKey, platform: platform)
    }

    /// Parses a comma-separated chord list (`""` or `"none"` returns `[]`, matching `chord::parse_list`).
    public static func parseList(_ spec: String, platform: KeyPlatform = .current) throws -> [Chord] {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "none" {
            return []
        }
        var out: [Chord] = []
        for rawPart in ShortcutScanner(trimmed).alternatives() {
            let part = String(rawPart).trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(try parse(part, platform: platform))
        }
        return out
    }

    /// Strictly parses a chord string (`"mod+shift+t"`, `"cmd+s"`, `"mod++"`, `"super+space"`), throwing `ChordError` on invalid input.
    public static func parse(_ spec: String) throws -> Chord {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ChordError.empty }

        let modifierTokens: [String]
        let keyToken: String
        if trimmed == "+" {
            modifierTokens = []
            keyToken = "+"
        } else if trimmed.hasSuffix("+") {
            let beforeFinalPlus = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
            guard beforeFinalPlus.hasSuffix("+") else {
                throw ChordError.trailingPlus
            }
            let modsPart = String(beforeFinalPlus.dropLast())
            modifierTokens = modsPart.trimmingCharacters(in: .whitespaces).isEmpty ? [] : modsPart.split(separator: "+", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            keyToken = "+"
        } else {
            let parts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard let last = parts.last, !last.isEmpty else { throw ChordError.noKey }
            modifierTokens = Array(parts.dropLast())
            keyToken = last
        }

        var bits: UInt8 = 0
        for p in modifierTokens {
            guard !p.isEmpty else { throw ChordError.unknownModifier("") }
            guard let cm = ChordTable.modifierNamed(p) else {
                throw ChordError.unknownModifier(p)
            }
            guard (bits & cm.bit) == 0 else {
                throw ChordError.duplicateModifier(p)
            }
            bits |= cm.bit
        }

        guard let parsedChordKey = ChordTable.chordKey(named: keyToken) else {
            throw ChordError.unknownKey(keyToken)
        }
        var modsList: [ChordMod] = []
        if (bits & ChordBits.primary) != 0 { modsList.append(.primary) }
        if (bits & ChordBits.ctrl) != 0 { modsList.append(.ctrl) }
        if (bits & ChordBits.alt) != 0 { modsList.append(.alt) }
        if (bits & ChordBits.shift) != 0 { modsList.append(.shift) }
        if (bits & ChordBits.super) != 0 { modsList.append(.super) }
        if (bits & ChordBits.hyper) != 0 { modsList.append(.hyper) }
        return Chord(chordMods: modsList, key: parsedChordKey)
    }

    public init?(parsing spec: String) {
        guard let parsed = try? Chord.parse(spec) else { return nil }
        self = parsed
    }

    public func matches(_ ev: KeyEvent) -> Bool {
        matches(ev, on: .current)
    }

    public func matches(_ ev: KeyEvent, on platform: KeyPlatform) -> Bool {
        matches(ev, keyModifierState: KeyModifierState(), on: platform)
    }

    public func sameKeys(_ other: Chord, on platform: KeyPlatform = .current) -> Bool {
        ChordBits.fold(chordModBits, platform: platform) == ChordBits.fold(other.chordModBits, platform: platform)
            && chordKey == other.chordKey
    }

    public func mods(on platform: KeyPlatform = .current) -> [ChordMod] {
        let bits = ChordBits.fold(chordModBits, platform: platform)
        let order: [ChordMod] = platform.isMac
            ? [.ctrl, .alt, .shift, .primary, .super, .hyper]
            : [.primary, .ctrl, .alt, .shift, .super, .hyper]
        return order.filter { (bits & $0.bit) != 0 }
    }

    public func keycaps(on platform: KeyPlatform = .current) -> [String] {
        var caps = mods(on: platform).map { $0.keycap(on: platform) }
        if platform.isMac,
           case .char(let ch) = chordKey,
           let keyName = MacOSCarbonKeyMap.carbonKeyName(for: .char(ch)),
           let translated = MacOSCarbonKeyMap.displayLabel(
               for: keyName,
               modifiers: MacOSCarbonKeyMap.carbonModifiers(for: mods(on: .mac).reduce(into: Mods.none) { acc, m in
                   switch m {
                   case .primary, .super: acc.cmd = true
                   case .ctrl: acc.ctrl = true
                   case .alt: acc.alt = true
                   case .shift: acc.shift = true
                   case .hyper: break
                   }
               })
           ) {
            caps.append(translated.uppercased())
        } else {
            caps.append(Self.keycapString(chordKey, platform: platform))
        }
        return caps
    }

    public func label(on platform: KeyPlatform = .current) -> String {
        keycaps(on: platform).joined(separator: platform.isMac ? "" : "+")
    }

    public var canonicalString: String {
        var parts: [String] = []
        if (chordModBits & ChordBits.primary) != 0 { parts.append("mod") }
        if (chordModBits & ChordBits.ctrl) != 0 { parts.append("ctrl") }
        if (chordModBits & ChordBits.alt) != 0 { parts.append("alt") }
        if (chordModBits & ChordBits.shift) != 0 { parts.append("shift") }
        if (chordModBits & ChordBits.super) != 0 { parts.append("super") }
        if (chordModBits & ChordBits.hyper) != 0 { parts.append("hyper") }
        parts.append(Self.canonicalKeyToken(chordKey))
        return parts.joined(separator: "+")
    }

    public var description: String {
        var parts: [String] = []
        let active = mods(on: .current)
        if active.contains(.ctrl) { parts.append("Ctrl") }
        if active.contains(.alt) { parts.append("Alt") }
        if active.contains(.shift) { parts.append("Shift") }
        if active.contains(.primary) || active.contains(.super) {
            #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
            parts.append("Cmd")
            #else
            parts.append(active.contains(.super) ? "Super" : "Ctrl")
            #endif
        }
        parts.append(Self.keycapString(chordKey, platform: .linux))
        return parts.joined(separator: "+")
    }

    private static func canonicalKeyToken(_ ck: ChordKey) -> String {
        switch ck {
        case .char(let c): return ChordTable.charToken(c)
        case .enter: return "enter"
        case .tab: return "tab"
        case .escape: return "escape"
        case .backspace: return "backspace"
        case .delete: return "delete"
        case .insert: return "insert"
        case .home: return "home"
        case .end: return "end"
        case .pageUp: return "pageup"
        case .pageDown: return "pagedown"
        case .arrowLeft: return "left"
        case .arrowRight: return "right"
        case .arrowUp: return "up"
        case .arrowDown: return "down"
        case .function(let n): return "f\(n)"
        case .contextMenu: return "contextmenu"
        case .printScreen: return "printscreen"
        case .capsLock: return "capslock"
        case .numLock: return "numlock"
        case .scrollLock: return "scrolllock"
        case .modeChange: return "modechange"
        case .groupNext: return "groupnext"
        case .media(let key): return key.canonicalName
        case .browserBack: return "browserback"
        case .browserForward: return "browserforward"
        case .pause: return "pause"
        }
    }

    private static func keycapString(_ ck: ChordKey, platform: KeyPlatform) -> String {
        let mac = platform.isMac
        switch ck {
        case .char(" "): return "Space"
        case .char(let c): return String(c).uppercased()
        case .enter: return mac ? "↩" : "Enter"
        case .tab: return mac ? "⇥" : "Tab"
        case .escape: return mac ? "⎋" : "Esc"
        case .backspace: return mac ? "⌫" : "Backspace"
        case .delete: return mac ? "⌦" : "Delete"
        case .insert: return "Insert"
        case .home: return mac ? "↖" : "Home"
        case .end: return mac ? "↘" : "End"
        case .pageUp: return mac ? "⇞" : (platform == .linux ? "PageUp" : "Page Up")
        case .pageDown: return mac ? "⇟" : (platform == .linux ? "PageDown" : "Page Down")
        case .arrowLeft: return mac ? "←" : "Left"
        case .arrowRight: return mac ? "→" : "Right"
        case .arrowUp: return mac ? "↑" : "Up"
        case .arrowDown: return mac ? "↓" : "Down"
        case .function(let n): return "F\(n)"
        case .contextMenu: return "Menu"
        case .printScreen: return "Print Screen"
        case .capsLock: return mac ? "⇪" : "Caps Lock"
        case .numLock: return "Num Lock"
        case .scrollLock: return "Scroll Lock"
        case .modeChange: return "Mode Change"
        case .groupNext: return "Group Next"
        case .browserBack: return "Back"
        case .browserForward: return "Forward"
        case .media(let key): return mac ? key.keycapLabel : key.transportLabel
        case .pause: return "Pause"
        }
    }
}

/// Action-mapped shortcut table (`rune::Keybind<A>`).
public struct Keybind<Action: Sendable>: Sendable {
    public var bindings: [(Chord, Action)] = []
    private var defaultChords: [Chord] = []
    private var platformOverrides: [(KeyPlatform, [Chord])] = []

    public init(_ specs: [(String, Action)] = []) {
        for (spec, action) in specs {
            if let chord = Chord(parsing: spec) {
                bindings.append((chord, action))
            }
        }
    }

    public mutating func bind(_ spec: String, to action: Action) {
        if let chord = Chord(parsing: spec) {
            bindings.append((chord, action))
        }
    }

    public func match(_ ev: KeyEvent) -> Action? {
        for (chord, action) in bindings.reversed() {
            if chord.matches(ev) {
                return action
            }
        }
        return nil
    }
}

extension Keybind where Action == Void {
    /// Creates a platform-aware multi-chord `Keybind` from a comma-separated spec (`chord.rs:277`).
    public static func new(_ spec: String) -> Keybind<Void> {
        do {
            var kb = Keybind<Void>()
            kb.defaultChords = try Chord.parseList(spec)
            return kb
        } catch {
            fatalError("Invalid keybind spec '\(spec)': \(error)")
        }
    }

    /// Overrides the chords used on `platform` (`chord.rs:283`).
    public func on(_ platform: KeyPlatform, _ spec: String) -> Keybind<Void> {
        do {
            let parsed = try Chord.parseList(spec, platform: platform)
            return onChords(platform, parsed)
        } catch {
            fatalError("Invalid keybind spec '\(spec)' on \(platform): \(error)")
        }
    }

    /// Overrides the chords used on `platform` (`chord.rs:288`).
    public func onChords(_ platform: KeyPlatform, _ chords: [Chord]) -> Keybind<Void> {
        var copy = self
        copy.platformOverrides.removeAll { $0.0 == platform }
        copy.platformOverrides.append((platform, chords))
        return copy
    }

    /// Chords that apply on `platform` (`chord.rs:295`).
    public func chords(on platform: KeyPlatform = .current) -> [Chord] {
        platformOverrides.first(where: { $0.0 == platform })?.1 ?? defaultChords
    }

    /// Whether `ev` matches any of `platform`'s chords (`chord.rs:309`).
    public func matches(_ ev: KeyEvent, on platform: KeyPlatform = .current) -> Bool {
        chords(on: platform).contains { $0.matches(ev, on: platform) }
    }

    /// First chord's label on `platform`, or `""` when nothing is bound (`chord.rs:322`).
    public func label(on platform: KeyPlatform = .current) -> String {
        chords(on: platform).first?.label(on: platform) ?? ""
    }

    /// Canonical comma-separated spec on `platform` (`"none"` when empty, `chord.rs:327`).
    public func spec(on platform: KeyPlatform = .current) -> String {
        let active = chords(on: platform)
        guard !active.isEmpty else { return "none" }
        return active.map(\.canonicalString).joined(separator: ", ")
    }
}

/// Rich clipboard payload (`rune::ClipboardContent`): plain text and optionally HTML, RTF, an
/// image and files. Its description shows only sizes, never the contents.
public struct ClipboardContent: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Keep a plain copy small. Rich and metadata-only forms share storage
    /// until either value is changed. Only this value type mutates the box.
    private struct Extras: Sendable {
        var html: String?
        var rtf: String?
        var image: ClipboardImage?
        var files: [URL] = []
        var url: String?
        var urlTitle: String?
        var webFiles: [WebFile] = []
        var custom: [(mime: String, bytes: Data)] = []
        var offered: [String] = []
        var ownPills = false
        var offeredOnly = false
    }

    private final class Storage: @unchecked Sendable {
        var value: Extras
        init(_ value: Extras) { self.value = value }
    }

    private var storage: Storage?
    public var text: String {
        didSet { if offeredOnly { offeredOnly = false } }
    }

    private mutating func set<Value>(_ key: WritableKeyPath<Extras, Value>, _ value: Value, empty: Bool) {
        if storage == nil && empty { return }
        if !isKnownUniquelyReferenced(&storage) { storage = Storage(storage?.value ?? Extras()) }
        storage!.value[keyPath: key] = value
    }

    public var html: String? {
        get { storage?.value.html }
        set { set(\.html, newValue, empty: newValue == nil) }
    }

    public var rtf: String? {
        get { storage?.value.rtf }
        set { set(\.rtf, newValue, empty: newValue == nil) }
    }

    public var image: ClipboardImage? {
        get { storage?.value.image }
        set { set(\.image, newValue, empty: newValue == nil) }
    }

    /// Files on the clipboard. Only pastes to a hook carry them.
    public internal(set) var url: String? {
        get { storage?.value.url }
        set { set(\.url, newValue, empty: newValue == nil) }
    }

    public internal(set) var urlTitle: String? {
        get { storage?.value.urlTitle }
        set { set(\.urlTitle, newValue, empty: newValue == nil) }
    }

    public func withURL(_ url: String) -> Self { addingURL(url, title: nil, textFallback: true) }

    public func withURLAndTitle(_ url: String, title: String) -> Self {
        addingURL(url, title: title, textFallback: true)
    }

    internal func addingURL(_ url: String, title: String?, textFallback: Bool) -> Self {
        guard let clean = ClipboardURIList.sanitizeURL(url) else { return self }
        var copy = self
        if textFallback && copy.text.isEmpty { copy.text = clean }
        copy.url = clean
        copy.urlTitle = title.flatMap(ClipboardURIList.sanitizeURLTitle)
        return copy
    }

    public var files: [URL] {
        get { storage?.value.files ?? [] }
        set { set(\.files, newValue, empty: newValue.isEmpty) }
    }

    /// Browser File handles. They have no filesystem path and are read lazily.
    public internal(set) var webFiles: [WebFile] {
        get { storage?.value.webFiles ?? [] }
        set { set(\.webFiles, newValue, empty: newValue.isEmpty) }
    }

    /// Custom MIME forms in insertion order. Add with withType(_:_:).
    public internal(set) var customTypes: [(mime: String, bytes: Data)] {
        get { storage?.value.custom ?? [] }
        set { set(\.custom, newValue, empty: newValue.isEmpty) }
    }

    /// Types advertised by the OS, even when no form could be decoded.
    public internal(set) var offeredTypes: [String] {
        get { storage?.value.offered ?? [] }
        set { set(\.offered, newValue, empty: newValue.isEmpty) }
    }

    /// An unreadable or custom-only offer must never become an empty text
    /// paste, which could delete a selection.
    internal var offeredOnly: Bool {
        get { storage?.value.offeredOnly ?? false }
        set { set(\.offeredOnly, newValue, empty: !newValue) }
    }

    internal var ownPills: Bool {
        get { storage?.value.ownPills ?? false }
        set { set(\.ownPills, newValue, empty: !newValue) }
    }

    /// Whether this clipboard content still holds the pill copy written by Rune (`ClipboardContent::has_own_pills`).
    public var hasOwnPills: Bool {
        get { ownPills }
        set { ownPills = newValue }
    }

    public init(_ text: String = "", html: String? = nil, rtf: String? = nil, image: ClipboardImage? = nil, files: [URL] = []) {
        self.text = text
        if html != nil || rtf != nil || image != nil || !files.isEmpty {
            self.storage = Storage(Extras(html: html, rtf: rtf, image: image, files: files))
        }
    }

    public static func == (a: ClipboardContent, b: ClipboardContent) -> Bool {
        a.text == b.text && a.html == b.html && a.rtf == b.rtf && a.image == b.image && a.files == b.files
            && a.url == b.url && a.urlTitle == b.urlTitle
            && a.webFiles == b.webFiles && a.customTypes.elementsEqual(b.customTypes, by: { $0.mime == $1.mime && $0.bytes == $1.bytes })
    }

    public var description: String {
        "ClipboardContent(text: \(text.utf8.count), html: \(html.map { String($0.utf8.count) } ?? "nil"), "
            + "rtf: \(rtf.map { String($0.utf8.count) } ?? "nil"), image: \(image.map { "\($0.width)x\($0.height)" } ?? "nil"), files: \(files.count), url: \(url.map { String($0.utf8.count) } ?? "nil"), webFiles: \(webFiles.count), custom: \(customTypes.count))"
    }

    public var debugDescription: String { description }
}

/// Colored inline mark over a UTF-8 byte range inside `TextEdit`.
public struct TextMark: Sendable, Equatable {
    public var utf8Range: Range<Int>
    public var textColor: Color?
    public var background: Color?

    public init(utf8Range: Range<Int>, textColor: Color? = nil, background: Color? = nil) {
        self.utf8Range = utf8Range
        self.textColor = textColor
        self.background = background
    }
}

/// Grapheme-cluster-safe single-line and multiline text editor state (`rune::TextEdit`).
///
/// Caret and selection anchor are stored as UTF-8 byte offsets snapped strictly to extended
/// grapheme cluster (`Character`) boundaries, so ZWJ emoji, flags, and combining accents never split.
public struct TextEdit: Sendable, Equatable {
    /// Coalescing behavior of an edit within the open typing run (`crates/rune/src/edit/history.rs`).
    public enum EditKind: Sendable, Equatable {
        case text
        case lineBreak
        case delete
        case deleteRun
        case other
    }

    private enum HistoryRun: Equatable {
        case closed
        case inserting
        case deleting
    }

    private enum HistoryRecord: Equatable {
        case join
        case push
    }

    private enum UndoGroupState {
        case closed
        case open(Snapshot)
        case unrecorded

        var isOpen: Bool {
            if case .closed = self { return false }
            return true
        }
    }

    internal struct Snapshot: Sendable, Equatable {
        var text: String
        var cursor: Int
        var anchor: Int
        var secondary: [Caret] = []
        var marks: [TextMark]
        var richMarks: [RichMarkRange]
        var blocks: SparseBlocks
        var softBreaks: [Int]
        /// Where this snapshot's raw text shifts start in `transformShiftLog` (upstream 888cd328d).
        var shiftGeneration: Int = -1
        var shiftStart: Int = 0
    }

    public static let maxHistorySteps = 128
    public static let maxHistoryBytes = 1024 * 1024
    public static let multilineSecureMask = "••••••••••••"

    // Ordinary drafts keep Swift String's native in-place and copy-on-write
    // paths. In secure mode only the immutable allocation is retained.
    private var ordinaryText: String
    private var secretText: SecureTextBytes?

    /// Secure edits own private UTF-8 bytes. Replacing them drops this
    /// editor's ownership and the last owner zeroes the allocation. Swift
    /// Strings passed in or read out remain under the caller's control.
    public private(set) var text: String {
        get { secretText?.string ?? ordinaryText }
        set {
            if isSecure {
                secretText = SecureTextBytes.copy(newValue)
            } else {
                ordinaryText = newValue
            }
        }
        _modify {
            if isSecure {
                var copy = secretText?.string ?? ""
                defer { secretText = SecureTextBytes.copy(copy) }
                yield &copy
            } else {
                yield &ordinaryText
            }
        }
    }

    /// Borrows the exact UTF-8 bytes without constructing a String for secure
    /// input. The pointer is valid only inside the callback.
    public func withUTF8<Result>(_ body: (UnsafeBufferPointer<UInt8>) throws -> Result) rethrows -> Result {
        if let secretText { return try secretText.withUTF8(body) }
        var value = ordinaryText
        return try value.withUTF8(body)
    }

    internal var textByteCount: Int { secretText?.count ?? ordinaryText.utf8.count }

    /// A consumed input key can move the caret without calling the ordinary
    /// editor path. Keep only the committed bytes and selection, leaving
    /// draft history and callbacks unretained. A secure snapshot shares the
    /// same immutable allocation until the last owner releases it.
    internal final class CaretFollowCheck {
        let path: String
        private let ordinary: String
        private let secret: SecureTextBytes?
        private let anchor, cursor: Int
        private let secondary: [SecondaryCaret]
        private let affinity: TextAffinity

        init(path: String, edit: TextEdit) {
            self.path = path
            ordinary = edit.ordinaryText
            secret = edit.secretText
            anchor = edit.anchor
            cursor = edit.cursor
            secondary = edit.secondaryCaretsStorage
            affinity = edit.caretAffinity
        }

        func changed(_ edit: TextEdit) -> Bool {
            guard cursor == edit.cursor, anchor == edit.anchor, affinity == edit.caretAffinity,
                  secondary.elementsEqual(edit.secondaryCaretsStorage, by: {
                      $0.anchor == $1.anchor && $0.focus == $1.focus
                  }) else { return true }
            if let secret {
                if secret === edit.secretText { return false }
                return secret.withUTF8 { bytes in edit.withUTF8 { !bytes.elementsEqual($0) } }
            }
            if let current = edit.secretText {
                return current.withUTF8 { !ordinary.utf8.elementsEqual($0) }
            }
            return !HistoryText.sameBytes(ordinary, edit.ordinaryText)
        }
    }

    /// Active caret position in UTF-8 bytes (`0...text.utf8.count`).
    public private(set) var cursor: Int
    /// Selection anchor in UTF-8 bytes (`anchor == cursor` when collapsed).
    public private(set) var anchor: Int
    /// Whether rich-text foreground color formatting is allowed (`TextEdit::allow_color`).
    public var allowColor: Bool = false {
        didSet {
            if let existing = allowedRichMarks {
                var next = existing
                if allowColor { next.insert(.color) } else { next.remove(.color) }
                if next != existing { allowedRichMarks = next }
            }
            if !allowColor {
                syncRichInvariants()
            }
        }
    }
    /// Whether Home/End jump to visual line boundaries on macOS (`TextEdit::line_home_end`).
    public var lineHomeEnd: Bool = false
    /// Insertion limits do not truncate existing text when the limit changes.
    public var inputBudget: InputBudget?
    internal var automaticSubstitutions = TextSubstitutions.none
    internal var userTextReplacements: [UserTextReplacement]?
    internal var customQuotes: TextQuoteStorage?
    internal var fieldSubstitutionSource: FieldSubstitutionSource?
    /// A plain Return in a multiline field inserts a new line. The primary
    /// shortcut modifier plus Return submits the field.
    public var returnInsertsNewline = false
    public var maxLen: Int? {
        get { inputBudget?.max }
        set { inputBudget = newValue.map(InputBudget.chars) }
    }

    public mutating func setMaxLen(_ max: Int?) { maxLen = max }

    public func withMaxLen(_ max: Int?) -> TextEdit {
        var copy = self
        copy.maxLen = max
        return copy
    }

    /// Internal multi-caret storage carrying per-caret vertical column goal and affinity.
    internal var secondaryCaretsStorage: [SecondaryCaret] = []
    /// Secondary carets for multi-caret editing (`TextEdit::carets`).
    public var extraCarets: [Caret] {
        get { secondaryCaretsStorage.map(\.asCaret) }
        set {
            if isSecure {
                secondaryCaretsStorage.removeAll()
            } else {
                secondaryCaretsStorage = newValue.map { SecondaryCaret(anchor: $0.anchor, focus: $0.focus) }
                normalizeCarets()
            }
        }
    }

    /// Opt into visual line-based `Home` and `End` on macOS (`TextEdit::set_line_home_end`).
    public mutating func setLineHomeEnd(_ on: Bool) {
        lineHomeEnd = on
    }

    /// Builder form of `setLineHomeEnd(_:)` (`TextEdit::with_line_home_end`).
    public func withLineHomeEnd(_ on: Bool) -> TextEdit {
        var copy = self
        copy.lineHomeEnd = on
        return copy
    }
    // A standalone plain edit accepts paragraphs. A standalone password defaults to one line.
    // Keep the author's choice when the view changes its bound field mode.
    private var authoredMultiline: Bool?
    internal var explicitlyMultiline: Bool { authoredMultiline == true }
    private var fieldMultiline: Bool?
    public var multiline: Bool {
        get { fieldMultiline ?? authoredMultiline ?? !isSecure }
        set {
            authoredMultiline = newValue
            fieldMultiline = nil
        }
    }

    /// A text input accepts paragraphs unless its builder or model chose a line mode.
    @discardableResult
    internal mutating func applyFieldLineMode(singleLine: Bool?) -> Bool {
        let next = singleLine.map { !$0 } ?? authoredMultiline ?? true
        guard fieldMultiline != next else { return false }
        fieldMultiline = next
        return true
    }
    public var isSecure: Bool = false {
        didSet {
            if isSecure && !oldValue {
                secretText = SecureTextBytes.copy(ordinaryText)
                ordinaryText = ""
                undoStack.removeAll()
                redoStack.removeAll()
                historyBytes = 0
                historyTrimAfterBytes = 0
                historyRun = .closed
                if undoGroupState.isOpen {
                    undoGroupState = .unrecorded
                }
                secondaryCaretsStorage.removeAll()
                marks.removeAll()
                richMarks.removeAll()
                blockStorage = SparseBlocks(count: 0)
                softBreaks.removeAll()
                typingStyle = .inherited
                preedit = nil
                preeditClauses.removeAll()
                concealedStorage.removeAll()
                replacementStorage.removeAll()
            } else if !isSecure && oldValue {
                ordinaryText = secretText?.string ?? ""
                secretText = nil
                if case .unrecorded = undoGroupState {
                    syncRichInvariants()
                    undoGroupState = .open(makeSnapshot())
                }
            }
        }
    }
    public var isRevealed: Bool = false
    /// Whether this field holds keyboard focus, as the shell or app records it
    /// (`TextEdit::focused`); kept across `replaceText`.
    public var focused: Bool {
        get { focusIdentity != nil }
        set {
            if newValue != focused {
                focusIdentity = newValue ? EditorFocusIdentity() : nil
            }
        }
    }
    // Focus provenance is deliberately absent from Equatable. Two public
    // values with identical content and focus compare equally across windows.
    internal private(set) var focusIdentity: EditorFocusIdentity?
    public var spellcheckEnabled: Bool = false
    public var marks: [TextMark] = []
    public internal(set) var richMarks: [RichMarkRange] = []
    internal var blockStorage = SparseBlocks(count: 1) {
        didSet {
            if oldValue != blockStorage {
                denseBlocks = blockStorage.count > 1 ? DenseBlockCache() : nil
            }
        }
    }
    private var denseBlocks: DenseBlockCache?
    internal var hasCachedBlocks: Bool { denseBlocks?.hasValue == true }

    /// The public per-line view is materialized only when a caller asks for it.
    public internal(set) var blocks: [Block] {
        get {
            if blockStorage.count == 1 && blockStorage.isPlain { return DenseBlockCache.singleParagraph }
            return denseBlocks?.get(blockStorage) ?? blockStorage.dense()
        }
        set { blockStorage = SparseBlocks(newValue) }
    }
    public internal(set) var softBreaks: [Int] = []
    public var allowedRichMarks: RichMark.AllowMask? = nil {
        didSet { syncRichInvariants() }
    }
    public var allowedBlocks: Block.AllowMask? = nil {
        didSet { syncRichInvariants() }
    }
    public var isRichEnabled: Bool = false
    internal var typingStyle: TypingStyle = .inherited
    public internal(set) var caretColumn: CaretColumn = .free
    public internal(set) var caretAffinity: TextAffinity = .downstream
    /// Optional Ctrl+Shift forced paragraph direction (`direction_keys.rs`).
    public var dir: FieldDir = .natural
    private var composition: (bytes: SecureTextBytes?, cursor: Range<Int>?)? {
        didSet { preeditMapCache = composition == nil ? nil : DisplayMapCache() }
    }

    internal var preeditByteCount: Int? {
        guard let composition else { return nil }
        return composition.bytes?.count ?? 0
    }

    /// Optional open IME composition `(preeditText, cursorRangeInBytes)`.
    /// A replacement, commit or cancellation drops the old owned bytes.
    public var preedit: (text: String, cursor: Range<Int>?)? {
        get {
            guard let composition else { return nil }
            return (composition.bytes?.string ?? "", composition.cursor)
        }
        set {
            if let newValue, !isSecure {
                let cursor = newValue.cursor.map {
                    Self.preeditCursor(in: newValue.text, anchor: $0.lowerBound, focus: $0.upperBound)
                }
                composition = (SecureTextBytes.copy(newValue.text), cursor)
            } else {
                composition = nil
                if !preeditClauses.isEmpty { preeditClauses.removeAll() }
            }
        }
    }

    /// Borrows an open composition during the callback. Returns nil when
    /// the field has no preedit. The pointer must not escape the callback.
    public func withPreeditUTF8<Result>(
        _ body: (UnsafeBufferPointer<UInt8>) throws -> Result
    ) rethrows -> Result? {
        guard let composition else { return nil }
        if let bytes = composition.bytes { return try bytes.withUTF8(body) }
        return try body(UnsafeBufferPointer(start: nil, count: 0))
    }

    /// Platform-supplied IME clauses for the open preedit composition (`rune::edit::Clause`).
    public var preeditClauses: [ImeClause] = [] {
        didSet {
            if isSecure && !preeditClauses.isEmpty { preeditClauses.removeAll() }
        }
    }
    /// Set when the last key press in `handleKey` requested blurring focus (e.g. non-composing Escape).
    public private(set) var didRequestBlur: Bool = false
    private var editedTag: Bool = false

    /// Whether `text` is non-empty and still holds the value last set via `init` or `replaceText` (`TextEdit::is_pristine`).
    public var isPristine: Bool { textByteCount != 0 && !editedTag }

    /// Marks the current `text` as user-edited (`!isPristine`, `TextEdit::mark_edited`).
    public mutating func markEdited() { editedTag = true }

    /// True when this is a masked multi-line secure field (`isSecure && multiline && !isRevealed`).
    public var isHiddenMultiline: Bool { isSecure && multiline && !isRevealed }

    /// Sorted, disjoint byte ranges of `text` concealed from layout, caret stops and a11y
    /// (`TextEdit::concealed`, upstream 226090a5e).
    internal var concealedStorage: [Range<Int>] {
        get { plainMapCache?.concealed ?? [] }
        set { installDisplayTransforms(newValue, replacementStorage) }
    }
    /// Sorted, disjoint replacement text drawn in place of model ranges (`TextEdit::replacements`,
    /// upstream 17b7cc5ac).
    internal var replacementStorage: [TextReplacement] {
        get { plainMapCache?.replacements ?? [] }
        set { installDisplayTransforms(concealedStorage, newValue) }
    }

    // Identity editors stay allocation-free. Copying a transformed or composing
    // editor shares both read caches without making them part of value equality.
    internal private(set) var plainMapCache: DisplayMapCache?
    internal private(set) var preeditMapCache: DisplayMapCache?

    internal mutating func installDisplayTransforms(
        _ concealed: [Range<Int>], _ replacements: [TextReplacement]
    ) {
        plainMapCache = concealed.isEmpty && replacements.isEmpty ? nil
            : DisplayMapCache(concealed: concealed, replacements: replacements)
        if composition != nil { preeditMapCache = DisplayMapCache() }
    }

    /// Strict left-to-right byte-order drawing (`TextEdit::byte_order`, upstream 17b7cc5ac).
    internal var byteOrderStorage: Bool = false
    /// Raw text shifts since the last recorded undo step, so undo/redo rebases display transforms
    /// exactly (`Group::Open(_, Vec<TransformShift>)` / `record_change_with_shifts`, 888cd328d).
    internal var transformShiftLog: [TransformShift] = []
    internal var transformShiftGeneration: Int = 0

    private var undoStack: [HistoryChange] = []
    private var redoStack: [HistoryChange] = []
    private(set) var historyBytes: Int = 0
    private(set) var historyTrimAfterBytes: Int = 0
    private var historyRun: HistoryRun = .closed
    private var undoGroupState: UndoGroupState = .closed

    public static func == (lhs: TextEdit, rhs: TextEdit) -> Bool {
        (lhs.secretText === rhs.secretText ? lhs.ordinaryText == rhs.ordinaryText : lhs.text == rhs.text) &&
        lhs.cursor == rhs.cursor &&
        lhs.anchor == rhs.anchor &&
        lhs.secondaryCaretsStorage == rhs.secondaryCaretsStorage &&
        lhs.allowColor == rhs.allowColor &&
        lhs.lineHomeEnd == rhs.lineHomeEnd &&
        lhs.authoredMultiline == rhs.authoredMultiline &&
        lhs.fieldMultiline == rhs.fieldMultiline &&
        lhs.isSecure == rhs.isSecure &&
        lhs.isRevealed == rhs.isRevealed &&
        lhs.focused == rhs.focused &&
        lhs.marks == rhs.marks &&
        lhs.richMarks == rhs.richMarks &&
        lhs.blockStorage == rhs.blockStorage &&
        lhs.softBreaks == rhs.softBreaks &&
        lhs.dir == rhs.dir &&
        lhs.preedit?.text == rhs.preedit?.text &&
        lhs.preedit?.cursor == rhs.preedit?.cursor &&
        lhs.preeditClauses == rhs.preeditClauses &&
        lhs.concealedStorage == rhs.concealedStorage &&
        lhs.replacementStorage == rhs.replacementStorage &&
        lhs.byteOrderStorage == rhs.byteOrderStorage &&
        lhs.automaticSubstitutions == rhs.automaticSubstitutions &&
        lhs.userTextReplacements == rhs.userTextReplacements &&
        (lhs.customQuotes === rhs.customQuotes || lhs.customQuotes?.style == rhs.customQuotes?.style)
    }

    public init(_ initial: String = "") {
        self.ordinaryText = initial
        let end = initial.utf8.count
        self.cursor = end
        self.anchor = end
        let lineCount = 1 + initial.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        self.blockStorage = SparseBlocks(count: lineCount)
        self.denseBlocks = lineCount > 1 ? DenseBlockCache() : nil
    }

    public init(_ initial: String = "", multiline: Bool) {
        self.init(multiline ? initial : initial.replacingOccurrences(of: "\n", with: " "))
        self.multiline = multiline
    }

    public var hasSelection: Bool { cursor != anchor }

    public var selectedUTF8Range: Range<Int> {
        min(cursor, anchor)..<max(cursor, anchor)
    }

    public var selectedText: String {
        guard hasSelection else { return "" }
        let r = selectedUTF8Range
        let s = stringIndex(forUTF8Offset: r.lowerBound)
        let e = stringIndex(forUTF8Offset: r.upperBound)
        return String(text[s..<e])
    }

    /// Replaces the entire text and places the caret at the end.
    public mutating func setText(_ newText: String, recordUndo: Bool = false) {
        let value = multiline ? newText : newText.replacingOccurrences(of: "\n", with: " ")
        replaceContents(value, recordUndo: recordUndo)
    }

    private mutating func replaceContents(_ value: String, recordUndo: Bool) {
        let before = recordUndo ? captureUndoBaseline() : nil
        text = value
        let end = value.utf8.count
        cursor = end
        anchor = end
        secondaryCaretsStorage.removeAll()
        marks.removeAll()
        richMarks.removeAll()
        let lineCount = isSecure ? 0 : 1 + value.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        blockStorage = SparseBlocks(count: lineCount)
        softBreaks.removeAll()
        concealedStorage.removeAll()
        replacementStorage.removeAll()
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
        preedit = nil
        if recordUndo {
            recordUndoChange(before: before, kind: .other)
        }
    }

    /// Replaces the entire draft and discards undo/redo history while re-arming `isPristine` and preserving secure mode (`edit.rs:470`, `TextEdit::replace_text`).
    public mutating func replaceText(_ newText: String) {
        replaceContents(newText, recordUndo: false)
        clearHistory()
        editedTag = false
    }

    public mutating func clear() {
        setText("", recordUndo: false)
        clearHistory()
    }

    public mutating func selectAll() {
        breakHistoryGroup()
        anchor = 0
        cursor = textByteCount
        secondaryCaretsStorage.removeAll()
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
    }

    public mutating func collapseSelectionToStart() {
        breakHistoryGroup()
        let pos = min(cursor, anchor)
        cursor = pos
        anchor = pos
        secondaryCaretsStorage.removeAll()
        snapToPills()
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
    }

    public mutating func collapseSelectionToEnd() {
        breakHistoryGroup()
        let pos = max(cursor, anchor)
        cursor = pos
        anchor = pos
        secondaryCaretsStorage.removeAll()
        snapToPills()
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
    }

    public mutating func setCursor(utf8Offset: Int, extendSelection: Bool = false) {
        breakHistoryGroup()
        let prevFocus = cursor
        let snapped = snapToGraphemeBoundary(utf8Offset)
        cursor = snapped
        if !extendSelection {
            anchor = snapped
        }
        secondaryCaretsStorage.removeAll()
        // An app may have replaced `text` under the marks this snaps out of (`46dfcd834`).
        syncRichInvariants()
        snapToPills()
        stepOffRules(from: prevFocus, extend: extendSelection)
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
    }

    /// Moves the caret to `byte` (clamped to a scalar boundary) and collapses the selection
    /// (`TextEdit::set_caret`, delegating to `setSelection`, `b765b9ad2`).
    public mutating func setCaret(_ byte: Int) {
        setSelection(anchor: byte, focus: byte)
    }

    /// Sets selection `(anchor, focus)` directly, clamping to scalar boundaries and clearing extra carets.
    public mutating func setSelection(anchor newAnchor: Int, focus newFocus: Int) {
        breakHistoryGroup()
        let prevFocus = cursor
        anchor = clampScalarBoundary(newAnchor)
        cursor = clampScalarBoundary(newFocus)
        secondaryCaretsStorage.removeAll()
        // An app may have replaced `text` under the marks this snaps out of (`46dfcd834`).
        syncRichInvariants()
        snapToPills()
        snapOffRules(forward: cursor >= prevFocus)
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
    }

    internal mutating func setCursor(_ hit: TextCursorMove, extendSelection: Bool = false) {
        setCursor(utf8Offset: hit.utf8Offset, extendSelection: extendSelection)
        if cursor == hit.utf8Offset { caretAffinity = hit.affinity }
    }

    public mutating func selectWord(atUTF8Offset offset: Int) {
        breakHistoryGroup()
        let snapped = snapToGraphemeBoundary(offset)
        let left = prevWordBoundary(from: snapped == textByteCount ? snapped : nextGraphemeBoundary(from: snapped))
        let right = nextWordBoundary(from: left)
        anchor = left
        cursor = right
        if let rep = replacementRangeAround(snapped) {
            anchor = rep.lowerBound
            cursor = rep.upperBound
        }
        snapToPills()
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
    }

    /// Selects the hard `\n`-delimited paragraph containing `offset`, including its trailing newline
    /// when not the final line (`input_click_tests.rs:164`).
    public mutating func selectHardLine(atUTF8Offset offset: Int) {
        breakHistoryGroup()
        let r = hardLineParagraphRange(atUTF8Offset: offset)
        anchor = r.0
        cursor = r.1
        snapToPills()
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
    }

    internal func wordUnitRange(atUTF8Offset offset: Int) -> (Int, Int) {
        SelectionMath.unitRange(in: text, at: snapToGraphemeBoundary(offset), unit: .word)
    }

    internal func hardLineParagraphRange(atUTF8Offset offset: Int) -> (Int, Int) {
        let lineIdx = lineIndexOfUTF8(offset)
        let lineRange = lineRangeUTF8(of: lineIdx)
        let textCount = textByteCount
        let end = (lineRange.upperBound < textCount) ? lineRange.upperBound + 1 : lineRange.upperBound
        return (lineRange.lowerBound, end)
    }

    /// Inserts `inserted` at the current caret (or every active caret in multi-caret mode).
    public mutating func insert(_ inserted: String) {
        insert(inserted, kind: .other, userInput: false)
    }

    /// Apply an insertion originating from typing, IME, paste or a custom input handler.
    public mutating func insertUser(_ inserted: String) {
        insert(inserted, kind: .other)
    }

    internal mutating func insert(_ inserted: String, kind: EditKind, userInput: Bool = true) {
        insertSanitized(sanitizeInput(inserted), kind: kind, userInput: userInput, typed: false)
    }

    /// A single typed scalar can start its own substitution undo step.
    /// Pasted text and programmatic insertions bypass this path.
    private mutating func insertComposedText(_ inserted: String) {
        let clean = sanitizeInput(inserted)
        guard !clean.isEmpty else { return }
        let kind: EditKind = clean.utf8.contains(10) || clean.utf8.contains(13) ? .lineBreak : .text
        insertSanitized(clean, kind: kind, userInput: true, typed: true)
    }

    private mutating func insertSanitized(_ filtered: String, kind: EditKind, userInput: Bool, typed: Bool) {
        if !secondaryCaretsStorage.isEmpty && !isSecure {
            multiInsert(filtered, kind: kind, userInput: userInput)
            return
        }
        let rawRange = (isHiddenMultiline && isPristine)
            ? (0..<textByteCount)
            : selectedUTF8Range
        let covered = coverPills(rawRange.lowerBound, rawRange.upperBound)
        let range = covered.0..<covered.1
        let inserting = !filtered.isEmpty
        let fitted = fit(replacing: range, with: filtered, userInput: userInput)
        // Full: a key or paste cut to nothing changes nothing (a selection stays), and one that
        // adds nothing over no selection is no edit (`replace.rs`, upstream `ff7554370`).
        if fitted.isEmpty && (inserting || range.isEmpty) && maxLen != nil {
            return
        }
        guard !fitted.isEmpty || !range.isEmpty else { return }
        let insertedMarks: [RichMark] = typingStyle.takeAt(anchor: anchor, cursor: cursor)
            ?? replacementMarks(for: range)
        let before = captureUndoBaseline()
        let newLen = fitted.utf8.count
        applyRichReplace(range: range, replacement: fitted, insertedMarks: insertedMarks, newLineBlock: nil, markNewLinesSoft: false)
        adjustMarks(replacedRange: range, newLength: newLen)
        let newCursor = range.lowerBound + newLen
        cursor = newCursor
        anchor = newCursor
        caretColumn = .free
        caretAffinity = .downstream
        preedit = nil
        recordUndoChange(before: before, kind: kind)
        markEdited()
        if typed && !isSecure && substitutions().any() && newLen == filtered.utf8.count,
           let scalar = filtered.unicodeScalars.first, scalar.utf8.count == newLen {
            substituteAfterTyping(scalar, at: range.lowerBound)
        }
    }

    /// Deletes backward (or the active selection, or previous word when `word == true`).
    /// For un-selected clusters, deletes one scalar (so accents/Vowel signs peel cleanly) unless CR LF or emoji sequence.
    public mutating func backspace(word: Bool = false) {
        backspace(word: word, line: false, kind: .other)
    }

    internal mutating func backspace(word: Bool, line: Bool, kind: EditKind) {
        if hasSelection || (isHiddenMultiline && isPristine) {
            insert("", kind: kind)
            return
        }
        if !line && !word && !isSecure {
            syncRichInvariants()
            let lineIdx = lineIndexOfUTF8(cursor)
            let lineRange = lineRangeUTF8(of: lineIdx)
            let blk = lineIdx < blockStorage.count ? blockStorage[lineIdx] : .paragraph
            let isSoft = softBreaks.contains(lineIdx)
            if cursor == lineRange.lowerBound && !isSoft && blk != .paragraph {
                switch blk {
                case .bullet(let lvl):
                    setBlock(lvl > 0 ? .bullet(lvl - 1) : .paragraph)
                    return
                case .numbered(let lvl):
                    setBlock(lvl > 0 ? .numbered(lvl - 1) : .paragraph)
                    return
                case .quote, .code:
                    if cursor == 0 || lineRange.isEmpty {
                        setBlock(.paragraph)
                        return
                    }
                case .heading:
                    setBlock(.paragraph)
                    return
                case .rule:
                    backspaceOnRule()
                    return
                case .paragraph:
                    break
                }
            }
        }
        guard cursor > 0 else { return }
        let target: Int
        if line {
            target = (isSecure && !isRevealed) ? 0 : lineStart(for: cursor)
        } else if let pillStart = pillBefore(cursor) {
            target = pillStart
        } else if !word && hasDisplayTransforms {
            target = displayBackspaceFrom(cursor)
        } else {
            target = word ? prevWordBoundary(from: cursor) : prevBackspaceBoundary(from: cursor)
        }
        let covered = coverPills(target, cursor)
        let range = covered.0..<covered.1
        let before = captureUndoBaseline()
        applyRichReplace(range: range, replacement: "", insertedMarks: [], newLineBlock: nil, markNewLinesSoft: false)
        adjustMarks(replacedRange: range, newLength: 0)
        cursor = snapToGraphemeBoundary(range.lowerBound)
        anchor = cursor
        caretColumn = .free
        caretAffinity = .downstream
        recordUndoChange(before: before, kind: kind)
        markEdited()
    }

    /// Deletes one extended grapheme cluster forward (or the active selection, or next word when `word == true`).
    public mutating func deleteForward(word: Bool = false) {
        deleteForward(word: word, kind: .other)
    }

    internal mutating func deleteForward(word: Bool, kind: EditKind, platform: KeyPlatform = .current) {
        if hasSelection || (isHiddenMultiline && isPristine) {
            insert("", kind: kind)
            return
        }
        guard cursor < textByteCount else { return }
        let target: Int
        if let pillEnd = pillAfter(cursor) {
            target = pillEnd
        } else if !word && hasDisplayTransforms {
            target = displayDeleteTo(cursor)
        } else {
            target = word ? nextWord(cursor, platform: platform) : nextGraphemeBoundary(from: cursor)
        }
        let covered = coverPills(cursor, target)
        let range = covered.0..<covered.1
        let before = captureUndoBaseline()
        applyRichReplace(range: range, replacement: "", insertedMarks: [], newLineBlock: nil, markNewLinesSoft: false)
        adjustMarks(replacedRange: range, newLength: 0)
        cursor = snapToGraphemeBoundary(range.lowerBound)
        anchor = cursor
        caretColumn = .free
        caretAffinity = .downstream
        recordUndoChange(before: before, kind: kind)
        markEdited()
    }

    public mutating func moveLeft(extend: Bool = false, word: Bool = false, toLineBoundary: Bool = false) {
        if !extend && hasSelection && !word && !toLineBoundary {
            collapseSelectionToStart()
            return
        }
        let nextPos: Int
        if toLineBoundary {
            nextPos = lineStart(for: cursor)
        } else if word {
            nextPos = prevWordBoundary(from: cursor)
        } else if let pillStart = pillBefore(cursor) {
            nextPos = pillStart
        } else if hasDisplayTransforms {
            nextPos = prevVisibleChar(cursor)
        } else {
            nextPos = prevGraphemeBoundary(from: cursor)
        }
        setCursor(utf8Offset: nextPos, extendSelection: extend)
    }

    public mutating func moveRight(extend: Bool = false, word: Bool = false, toLineBoundary: Bool = false,
                                   platform: KeyPlatform = .current) {
        if !extend && hasSelection && !word && !toLineBoundary {
            collapseSelectionToEnd()
            return
        }
        let nextPos: Int
        if toLineBoundary {
            nextPos = lineEnd(for: cursor)
        } else if word {
            nextPos = nextWord(cursor, platform: platform)
        } else if let pillEnd = pillAfter(cursor) {
            nextPos = pillEnd
        } else if hasDisplayTransforms {
            nextPos = nextVisibleChar(cursor)
        } else {
            nextPos = nextGraphemeBoundary(from: cursor)
        }
        setCursor(utf8Offset: nextPos, extendSelection: extend)
    }

    internal mutating func moveVerticalKey(down: Bool, extend: Bool, layout: ShapedText?, textSystem: TextSystem?, pixelScale: Float) {
        if let layout {
            moveLine(delta: down ? 1 : -1, in: layout, textSystem: textSystem ?? TextSystem(), pixelScale: pixelScale, extend: extend)
        } else if down {
            moveDown(extend: extend)
        } else {
            moveUp(extend: extend)
        }
    }

    internal mutating func moveToLineEdge(end: Bool, extend: Bool, layout: ShapedText?, textSystem: TextSystem?) {
        if let layout, layout.cursorLineCount > 0 {
            lineEdge(end: end, in: layout, textSystem: textSystem ?? TextSystem(), extend: extend)
        } else if hasDisplayTransforms {
            setCursor(utf8Offset: displayLineEdge(end: end), extendSelection: extend)
        } else {
            setCursor(utf8Offset: end ? lineEnd(for: cursor) : lineStart(for: cursor), extendSelection: extend)
        }
    }

    public mutating func moveUp(extend: Bool = false) {
        guard multiline else {
            setCursor(utf8Offset: 0, extendSelection: extend)
            return
        }
        let curLineStart = lineStart(for: cursor)
        guard curLineStart > 0 else {
            setCursor(utf8Offset: 0, extendSelection: extend)
            return
        }
        let colChars = graphemeCount(from: curLineStart, to: cursor)
        let prevLineEnd = curLineStart - 1
        let prevLineStart = lineStart(for: prevLineEnd)
        let target = utf8Offset(from: prevLineStart, advancingGraphemes: colChars, limit: prevLineEnd)
        setCursor(utf8Offset: target, extendSelection: extend)
    }

    public mutating func moveDown(extend: Bool = false) {
        guard multiline else {
            setCursor(utf8Offset: textByteCount, extendSelection: extend)
            return
        }
        let curLineStart = lineStart(for: cursor)
        let curLineEnd = lineEnd(for: cursor)
        guard curLineEnd < textByteCount else {
            setCursor(utf8Offset: textByteCount, extendSelection: extend)
            return
        }
        let colChars = graphemeCount(from: curLineStart, to: cursor)
        let nextLineStart = curLineEnd + 1
        let nextLineEnd = lineEnd(for: nextLineStart)
        let target = utf8Offset(from: nextLineStart, advancingGraphemes: colChars, limit: nextLineEnd)
        setCursor(utf8Offset: target, extendSelection: extend)
    }

    public func copy() -> String? {
        guard !isSecure && hasAnySelection else { return nil }
        return selectedAll()
    }

    public mutating func cut() -> String? {
        guard !isSecure && hasAnySelection else { return nil }
        let out = selectedAll()
        insert("")
        return out
    }

    public mutating func paste(_ pasted: String) {
        let s = sanitizeInput(pasted)
        if !secondaryCaretsStorage.isEmpty && !isSecure {
            multiPaste(s)
        } else {
            // Normalize only once. A lone CR before a CRLF is significant.
            insertSanitized(s, kind: .other, userInput: true, typed: false)
        }
    }

    /// Replaces any revealed secret with bullet masks and hides the field again (`TextEdit::conceal`).
    public mutating func conceal() {
        isRevealed = false
        guard isSecure else { return }
        text = displayString
        let end = textByteCount
        cursor = end
        anchor = end
        marks.removeAll()
        richMarks.removeAll()
        blockStorage = SparseBlocks(count: 0)
        softBreaks.removeAll()
        typingStyle = .inherited
        preedit = nil
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private var isRecordingHistory: Bool {
        !isSecure && !undoGroupState.isOpen
    }

    /// Whether an edit can be recovered from either history stack.
    public var hasHistory: Bool { !undoStack.isEmpty || !redoStack.isEmpty }

    /// Drops the undo and redo stacks while keeping the document and selection (`history.rs:153`).
    public mutating func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        historyBytes = 0
        historyTrimAfterBytes = 0
        historyRun = .closed
        if undoGroupState.isOpen {
            syncRichInvariants()
            undoGroupState = isSecure ? .unrecorded : .open(makeSnapshot())
        }
    }

    /// Ends the current typing coalescing run (on pointer selection, focus change, or non-typing command).
    public mutating func breakHistoryGroup() {
        historyRun = .closed
    }

    /// Runs `body`, coalescing all document mutations inside it into one undo step (`history.rs:259`).
    public mutating func undoGroup<R>(_ body: (inout TextEdit) -> R) -> R {
        if undoGroupState.isOpen {
            return body(&self)
        }
        syncRichInvariants()
        breakHistoryGroup()
        undoGroupState = isSecure ? .unrecorded : .open(makeSnapshot())
        let result = body(&self)
        let baseline: Snapshot?
        switch undoGroupState {
        case .open(let snap): baseline = snap
        case .closed, .unrecorded: baseline = nil
        }
        undoGroupState = .closed
        syncRichInvariants()
        breakHistoryGroup()
        recordUndoChange(before: baseline, kind: .other)
        return result
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard isRecordingHistory else { return false }
        breakHistoryGroup()
        if preedit != nil {
            cancelPreedit()
            return true
        }
        guard let change = undoStack.popLast() else { return false }
        // Public model text may have been replaced by the app. Never restore stale history.
        if !change.leadsTo(text, after: true) {
            undoStack.removeAll()
            redoStack.removeAll()
            historyBytes = 0
            historyTrimAfterBytes = 0
            return false
        }
        restoreChange((change.at, change.inserted.utf8.count, change.removed), change.before, shifts: change.shifts, reverse: true)
        redoStack.append(change)
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard isRecordingHistory else { return false }
        breakHistoryGroup()
        if preedit != nil {
            cancelPreedit()
            return true
        }
        guard let change = redoStack.popLast() else { return false }
        if !change.leadsTo(text, after: false) {
            undoStack.removeAll()
            redoStack.removeAll()
            historyBytes = 0
            historyTrimAfterBytes = 0
            return false
        }
        restoreChange((change.at, change.removed.utf8.count, change.inserted), change.after, shifts: change.shifts, reverse: false)
        undoStack.append(change)
        return true
    }

    /// Text bytes `at..<at + len` become `with`, and the rest of the document `meta` (`history::restore`).
    private mutating func restoreChange(
        _ edit: (at: Int, len: Int, with: String),
        _ meta: HistoryMeta,
        shifts: [TransformShift] = [],
        reverse: Bool = false
    ) {
        HistoryText.replace(&text, edit.at, edit.len, with: edit.with)
        // Rebase surviving display transforms before `syncRichInvariants` snaps carets (888cd328d).
        resetTransformShiftLog()
        shiftDisplayTransformsForRestore((edit.at, edit.len, edit.with.utf8.count), shifts, reverse: reverse)
        cursor = meta.cursor
        anchor = meta.anchor
        secondaryCaretsStorage = meta.secondary.map { SecondaryCaret(anchor: $0.anchor, focus: $0.focus) }
        marks = meta.marks
        richMarks = meta.richMarks
        blockStorage = meta.blocks
        softBreaks = meta.softBreaks
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
        preedit = nil
        preeditClauses.removeAll()
        syncRichInvariants()
    }

    internal func makeSnapshot() -> Snapshot {
        Snapshot(
            text: text,
            cursor: cursor,
            anchor: anchor,
            secondary: secondaryCaretPairs(),
            marks: marks,
            richMarks: richMarks,
            blocks: blockStorage,
            softBreaks: softBreaks,
            shiftGeneration: transformShiftGeneration,
            shiftStart: transformShiftLog.count
        )
    }

    internal func captureUndoBaseline() -> Snapshot? {
        isRecordingHistory ? makeSnapshot() : nil
    }

    private static func stepHistory(
        run: inout HistoryRun,
        kind: EditKind,
        intoEmpty: Bool
    ) -> HistoryRecord {
        let record: HistoryRecord
        let next: HistoryRun
        switch (run, kind) {
        case (_, .other):
            (record, next) = (.push, .closed)
        case (_, .deleteRun), (.closed, .delete), (.inserting, .delete):
            (record, next) = (.push, .deleting)
        case (.deleting, .delete):
            (record, next) = (.join, .deleting)
        case (.closed, .text), (.closed, .lineBreak):
            (record, next) = (.push, .inserting)
        case (.inserting, .text), (.inserting, .lineBreak), (.deleting, .text), (.deleting, .lineBreak):
            (record, next) = (.join, .inserting)
        }
        run = (kind == .text && intoEmpty) ? .closed : next
        return record
    }

    internal mutating func recordUndoChange(before: Snapshot?, kind: EditKind = .other, amending: Bool = false) {
        // The raw text shifts this step made, for rebasing display transforms on undo/redo
        // (`record_change_with_shifts`, 888cd328d). An open undo group keeps collecting them.
        let rawShifts = before.map { transformShifts(since: $0) } ?? []
        if !undoGroupState.isOpen { resetTransformShiftLog() }
        guard let before, isRecordingHistory else { return }
        // What the edit left, read in place: copying a long document to compare it costs more
        // than the edit.
        let after = HistoryMeta(
            anchor: anchor,
            cursor: cursor,
            secondary: secondaryCaretPairs(),
            marks: marks,
            richMarks: richMarks,
            blocks: blockStorage,
            softBreaks: softBreaks
        )
        // Bytes, as upstream compares (`before.text.as_str() == self.text`): Swift's `==` takes
        // canonically equivalent texts (NFC é and NFD e + U+0301) as one.
        if HistoryText.sameBytes(before.text, text) && before.marks == after.marks && before.richMarks == after.richMarks
            && before.blocks == after.blocks && before.softBreaks == after.softBreaks {
            return
        }
        let change = HistoryChange.toText(before, text, after: after, rawShifts: rawShifts)

        // A formatter amends the latest step without ending the typing run.
        // Rejecting the entire step removes its history entry as well.
        if amending, redoStack.isEmpty, var last = undoStack.last, last.leadsTo(before.text, after: true) {
            subtractHistoryCost(last.byteCost)
            if last.amend(mid: before.text, next: change) {
                undoStack[undoStack.count - 1] = last
                historyBytes += last.byteCost
                trimHistory()
            } else {
                undoStack.removeLast()
                historyRun = .closed
            }
            return
        }

        // Public model text may have been replaced by the app: a history that doesn't lead to
        // the document this edit started from is dropped.
        let leads: Bool
        if let c = redoStack.last {
            leads = c.leadsTo(before.text, after: false)
        } else if let c = undoStack.last {
            leads = c.leadsTo(before.text, after: true)
        } else {
            leads = true
        }
        if !leads {
            undoStack.removeAll()
            redoStack.removeAll()
            historyBytes = 0
            historyTrimAfterBytes = 0
            historyRun = .closed
        }

        if !redoStack.isEmpty {
            let redoCost = redoStack.reduce(0) { $0 + $1.byteCost }
            subtractHistoryCost(redoCost)
            redoStack.removeAll()
        }

        let rec = Self.stepHistory(
            run: &historyRun,
            kind: kind,
            intoEmpty: isRichEnabled && before.text.isEmpty
        )
        let allCollapsed = before.anchor == before.cursor
            && before.secondary.allSatisfy { $0.anchor == $0.focus }
        if rec == .join,
           allCollapsed,
           let last = undoStack.last,
           last.after == change.before,
           last.leadsTo(before.text, after: true) {
            let idx = undoStack.count - 1
            undoStack[idx].join(mid: before.text, next: change)
            let replacement = undoStack[idx]
            if replacement.after.unsharedCost(with: last.after) == 0,
               last.after.unsharedCost(with: replacement.after) == 0,
               replacement.textByteCost >= last.textByteCost {
                historyBytes += replacement.textByteCost - last.textByteCost
            } else {
                subtractHistoryCost(last.byteCost)
                historyBytes += replacement.byteCost
            }
        } else {
            historyBytes += change.byteCost
            undoStack.append(change)
        }

        trimHistory()
    }

    private mutating func subtractHistoryCost(_ bytes: Int) {
        historyBytes = max(0, historyBytes - bytes)
        historyTrimAfterBytes = max(0, historyTrimAfterBytes - bytes)
    }

    internal var uniqueHistoryBytes: Int {
        var seen: Set<UInt> = []
        var total = 0
        for step in redoStack { total += step.uniqueCost(&seen) }
        for step in undoStack { total += step.uniqueCost(&seen) }
        return total
    }

    /// Fast-path the sum of step sizes until it can exceed the remaining
    /// unique memory budget. Evict only when distinct buffers no longer fit.
    private mutating func trimHistory() {
        while undoStack.count > Self.maxHistorySteps {
            subtractHistoryCost(undoStack.removeFirst().byteCost)
        }
        guard undoStack.count > 1, historyBytes > Self.maxHistoryBytes,
              historyBytes > historyTrimAfterBytes else { return }
        var seen: Set<UInt> = []
        var total = 0
        for step in redoStack { total += step.uniqueCost(&seen) }
        for index in undoStack.indices.reversed() {
            let extra = undoStack[index].uniqueCost(&seen)
            if index < undoStack.count - 1 && total + extra > Self.maxHistoryBytes {
                for step in undoStack[...index] { historyBytes -= step.byteCost }
                undoStack.removeFirst(index + 1)
                break
            }
            total += extra
        }
        historyTrimAfterBytes = historyBytes + max(0, Self.maxHistoryBytes - total)
    }

    internal mutating func pushUndoSnapshot(_ before: Snapshot, kind: EditKind = .other) {
        recordUndoChange(before: before, kind: kind)
    }

    // MARK: - Persistent Undo/Redo JSON History (crates/rune/src/edit/history.rs, #880, #990)

    /// What a stored history looks like (`TextEdit::history_json`): version 2, each step a change;
    /// version 1 stored the document before and after each step, and still reads (`#990`).
    internal static let historyFormatVersion = 2

    /// Number of recorded undo and redo steps (`edit.history_len()`, `#880`).
    public func historyLen() -> (undo: Int, redo: Int) {
        (undoStack.count, redoStack.count)
    }

    /// The undo and redo history as JSON, for an app to keep past a restart and give back with
    /// `restoreHistoryJson`: the document's text as it is, and the newest steps, at most `maxSteps`
    /// of them and about `maxBytes` of changes between them (each step the text it replaced and the
    /// selection, marks and blocks either side). The newest undo step is always there, however
    /// large. `nil` for a secure field, which records nothing, and for an empty history.
    public func historyJson(maxSteps: Int, maxBytes: Int) -> Data? {
        guard !isSecure, (!undoStack.isEmpty || !redoStack.isEmpty) else {
            return nil
        }
        var steps = 0
        var bytes = 0
        func fits(_ c: HistoryChange) -> Bool {
            steps += 1
            bytes += c.jsonByteCost
            return steps <= maxSteps && bytes <= maxBytes
        }
        // The newest undo step first: it's the way back from what was done last.
        let newest: [String: Any]? = undoStack.last.map { c in _ = fits(c); return Self.historyChangeJSON(c) }
        var redoReversed: [Any] = []
        for c in redoStack.reversed() {
            guard fits(c) else { break }
            redoReversed.append(Self.historyChangeJSON(c))
        }
        var undoReversed: [Any] = []
        for c in undoStack.dropLast().reversed() {
            guard fits(c) else { break }
            undoReversed.append(Self.historyChangeJSON(c))
        }
        var undo: [Any] = Array(undoReversed.reversed())
        if let newest { undo.append(newest) }
        let payload: [String: Any] = [
            "v": Self.historyFormatVersion,
            "d": text,
            "undo": undo,
            "redo": Array(redoReversed.reversed()),
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    /// String convenience for `historyJson(maxSteps:maxBytes:)`.
    public func historyJsonString(maxSteps: Int, maxBytes: Int) -> String? {
        guard let data = historyJson(maxSteps: maxSteps, maxBytes: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Takes back a history `historyJson` wrote, when it leads to this document. A history stored
    /// a few keystrokes before the document was (an app stores it less often than the text) gets
    /// one more step, from the document it was stored with to this one, so the first undo goes back
    /// to where the stored history stood. Anything that doesn't fit (a step whose text or offsets
    /// aren't in its document) is left out and the field keeps no history. Reads version 1 too.
    /// Returns whether it was taken.
    @discardableResult
    public mutating func restoreHistoryJson(_ data: Data) -> Bool {
        guard !isSecure, !undoGroupState.isOpen else { return false }
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any] else {
            return false
        }
        let read: (String, [HistoryChange], [HistoryChange])?
        switch Self.historyInt(dict["v"]) {
        case 2: read = Self.historyReadV2(dict)
        case 1: read = Self.historyReadV1(dict)
        default: read = nil
        }
        guard let (doc, readUndo, readRedo) = read else { return false }
        var undo = readUndo
        var redo = readRedo
        guard Self.historyChainHolds(doc, undo: undo, redo: redo) else { return false }

        syncRichInvariants()
        let now = makeSnapshot()
        func same(_ m: HistoryMeta) -> Bool {
            HistoryText.sameBytes(doc, now.text) && m.marks == now.marks && m.richMarks == now.richMarks
                && m.blocks.runs == now.blocks.runs && m.softBreaks == now.softBreaks
        }
        let leadsHere = (undo.last?.after ?? redo.last?.before).map(same) ?? false
        if !leadsHere {
            guard let last = undo.last?.after else { return false }
            if HistoryText.sameBytes(doc, now.text) {
                return false
            }
            redo.removeAll()
            let stored = Snapshot(
                text: doc,
                cursor: last.cursor,
                anchor: last.anchor,
                secondary: last.secondary,
                marks: last.marks,
                richMarks: last.richMarks,
                blocks: last.blocks,
                softBreaks: last.softBreaks
            )
            undo.append(HistoryChange.between(stored, now))
        }

        undoStack = undo
        redoStack = redo
        historyBytes = undo.reduce(0) { $0 + $1.byteCost } + redo.reduce(0) { $0 + $1.byteCost }
        historyTrimAfterBytes = 0
        trimHistory()
        historyRun = .closed
        return true
    }

    /// String convenience for `restoreHistoryJson(_ data:)`.
    @discardableResult
    public mutating func restoreHistoryJson(_ json: String) -> Bool {
        guard let data = json.data(using: .utf8) else { return false }
        return restoreHistoryJson(data)
    }

    // MARK: - IME Preedit

    public mutating func setPreedit(
        _ preeditText: String,
        cursor cursorRange: Range<Int>? = nil,
        clauses: [ImeClause] = []
    ) {
        guard !isSecure else {
            preedit = nil
            preeditClauses.removeAll()
            return
        }
        if preeditText.isEmpty {
            preedit = nil
            preeditClauses.removeAll()
        } else {
            preedit = (preeditText, cursorRange)
            let fits: (ImeClause) -> Bool = { clause in
                let range = clause.utf8Range
                return range.lowerBound < range.upperBound &&
                    SelectionMath.floorCharBoundary(in: preeditText, offset: range.lowerBound) == range.lowerBound &&
                    SelectionMath.floorCharBoundary(in: preeditText, offset: range.upperBound) == range.upperBound
            }
            preeditClauses = clauses.allSatisfy(fits) ? clauses : []
        }
    }

    public mutating func commitPreedit(_ committed: String) {
        preedit = nil
        preeditClauses.removeAll()
        guard !isSecure else { return }
        insertComposedText(committed)
    }

    public mutating func cancelPreedit() {
        preedit = nil
        preeditClauses.removeAll()
    }

    /// Commits any open preedit text if present (`Event::Finish` in `edit/ime.rs`), returning whether committed.
    @discardableResult
    public mutating func finishPreedit() -> Bool {
        guard let active = preedit, !active.text.isEmpty else {
            preedit = nil
            preeditClauses.removeAll()
            return false
        }
        let committed = active.text
        commitPreedit(committed)
        return true
    }

    /// UTF-8 interval of the clause being converted, falling back to a
    /// nonempty selection supplied by an input method without target clauses.
    public func preeditTarget() -> Range<Int>? {
        guard let composition, let bytes = composition.bytes else { return nil }
        return bytes.withUTF8 { raw -> Range<Int>? in
            func fits(_ range: Range<Int>) -> Bool {
                let lo = range.lowerBound, hi = range.upperBound
                return lo >= 0 && lo < hi && hi <= raw.count &&
                    raw[lo] & 0xc0 != 0x80 && (hi == raw.count || raw[hi] & 0xc0 != 0x80)
            }
            if let target = preeditClauses.first(where: { $0.isTarget && fits($0.utf8Range) }) {
                return target.utf8Range
            }
            guard let cursor = composition.cursor, fits(cursor) else { return nil }
            return cursor
        }
    }

    /// Returns effective IME clauses for the active preedit (`Composition::clauses` in `edit/ime.rs`).
    public func effectivePreeditClauses() -> [ImeClause] {
        guard let len = preeditByteCount, len > 0 else { return [] }
        if !preeditClauses.isEmpty { return preeditClauses }
        if let c = preeditTarget() {
            return [
                ImeClause(utf8Range: 0..<c.lowerBound, isTarget: false),
                ImeClause(utf8Range: c.lowerBound..<c.upperBound, isTarget: true),
                ImeClause(utf8Range: c.upperBound..<len, isTarget: false),
            ].filter { !$0.utf8Range.isEmpty }
        }
        return [ImeClause(utf8Range: 0..<len, isTarget: false)]
    }

    /// Publishes surrounding paragraph context (at most `maxContextBytes` per side) for IME reconversion.
    /// Always returns `nil` when `isSecure == true`.
    public func imeTextSnapshot(maxContextBytes: Int = 1024) -> ImeText? {
        guard !isSecure, !isComposing else { return nil }
        return ImeUTF16Bridge.imeTextSlice(
            text: text,
            selectionUTF8: selectedUTF8Range,
            maxContextBytes: maxContextBytes
        )
    }

    /// Single-paragraph reconversion context, distinct from the moving multiline window.
    public func imeText() -> ImeText? { imeTextSnapshot() }

    public mutating func cancelComposition() { cancelPreedit() }

    @discardableResult
    public mutating func finishComposition() -> Bool { finishPreedit() }

    /// Applies an OS `ImeEvent` (`rune::edit::ime::step`).
    @discardableResult
    public mutating func applyIme(_ event: ImeEvent) -> EditOutcome {
        switch event {
        case let .preedit(str, cursorUTF8, clauses):
            setPreedit(str, cursor: cursorUTF8, clauses: clauses)
            return .navigation
        case let .commit(str):
            if isSecure {
                preedit = nil
                preeditClauses.removeAll()
                return .ignored
            }
            let prev = text
            commitPreedit(str)
            return text != prev ? .modified : .navigation
        case let .select(range):
            guard preedit == nil, !isSecure else { return .ignored }
            let start = snapToGraphemeBoundary(range.lowerBound)
            let end = snapToGraphemeBoundary(range.upperBound)
            anchor = start
            cursor = end
            return .navigation
        case .enabled, .disabled:
            return .ignored
        }
    }

    static func preeditCursor(in text: String, anchor: Int, focus: Int) -> Range<Int> {
        let a = SelectionMath.floorCharBoundary(in: text, offset: anchor)
        let b = SelectionMath.floorCharBoundary(in: text, offset: focus)
        return min(a, b)..<max(a, b)
    }

    public enum EditOutcome: Sendable, Equatable {
        case ignored
        case navigation
        case modified
        case submit
        case copy(String)
    }

    /// Returns the inline mark mapped from a formatting shortcut chord (`b`/`i`/`u`) if allowed (`input.rs:274`).
    public func formatChord(_ ev: KeyEvent) -> RichMark? { formatChord(ev, on: .current) }

    public func formatChord(_ ev: KeyEvent, on platform: KeyPlatform) -> RichMark? {
        guard isRichEnabled, !isSecure, ev.editCommandOn(platform) != nil else { return nil }
        let mark: RichMark
        if ev.isCommand("b") {
            mark = .bold
        } else if ev.isCommand("i") {
            mark = .italic
        } else if ev.isCommand("u") {
            mark = .underline
        } else {
            return nil
        }
        return allowsRichMark(mark) ? mark : nil
    }

    private func atEndOfTrailingBlock() -> Bool {
        let n = textByteCount
        return !isSecure
            && multiline
            && preedit == nil
            && ((anchor == n && cursor == n && (blockStorage.last == .code || blockStorage.last == .quote)) || atTrailingRuleStop())
    }

    private mutating func leaveTrailingBlock() {
        let n = textByteCount
        if maxLen != nil && fit(replacing: n..<n, with: "\n").isEmpty {
            return
        }
        syncRichInvariants()
        breakHistoryGroup()
        let before = captureUndoBaseline()
        typingStyle = .inherited
        applyRichReplace(
            range: n..<n,
            replacement: "\n",
            insertedMarks: [],
            newLineBlock: .paragraph,
            markNewLinesSoft: false
        )
        let newCursor = n + 1
        cursor = newCursor
        anchor = newCursor
        caretColumn = .free
        caretAffinity = .downstream
        recordUndoChange(before: before, kind: .other)
    }

    internal mutating func insertNewline(blockForNewLine: Block, soft: Bool) {
        guard !isSecure && multiline else { return }
        syncRichInvariants()
        let covered = coverPills(selectedUTF8Range.lowerBound, selectedUTF8Range.upperBound)
        let range = covered.0..<covered.1
        if maxLen != nil && fit(replacing: range, with: "\n").isEmpty {
            return
        }
        let before = captureUndoBaseline()
        let insertedMarks = typingStyle.takeAt(anchor: anchor, cursor: cursor)
            ?? inheritedRichMarks(at: range.lowerBound)
        applyRichReplace(
            range: range,
            replacement: "\n",
            insertedMarks: insertedMarks,
            newLineBlock: blockForNewLine,
            markNewLinesSoft: soft
        )
        adjustMarks(replacedRange: range, newLength: 1)
        let newCursor = range.lowerBound + 1
        cursor = newCursor
        anchor = newCursor
        caretColumn = .free
        caretAffinity = .downstream
        recordUndoChange(before: before, kind: .lineBreak)
        if substitutions().textReplacement {
            substituteAfterTyping("\n", at: range.lowerBound)
        }
    }

    /// Processes a keyboard `KeyEvent`, returning how the editor responded.
    public mutating func handleKey(_ ev: KeyEvent) -> EditOutcome {
        handleKey(ev, layout: nil)
    }

    /// Processes a keyboard event using the field's shaped lines for visual navigation.
    public mutating func handleKey(_ ev: KeyEvent, layout: ShapedText?) -> EditOutcome {
        handleKeyInner(ev, layout: layout, textSystem: nil, pixelScale: 1, readOnly: false)
    }

    /// Processes a keyboard event in read-only mode: keeps navigation, `Shift` selection,
    /// `Cmd/Ctrl+A`, `Cmd/Ctrl+C`, and `Escape` blur while refusing every mutating key
    /// (`TextEdit::key_in_read_only`).
    public mutating func handleKeyReadOnly(
        _ ev: KeyEvent,
        layout: ShapedText? = nil,
        textSystem: TextSystem? = nil,
        pixelScale: Float = 1
    ) -> EditOutcome {
        handleKeyInner(ev, layout: layout, textSystem: textSystem, pixelScale: pixelScale, readOnly: true)
    }

    /// Upstream-parity alias for `handleKeyReadOnly(_:layout:textSystem:pixelScale:)`.
    public mutating func keyInReadOnly(
        _ ev: KeyEvent,
        layout: ShapedText? = nil,
        textSystem: TextSystem? = nil,
        pixelScale: Float = 1
    ) -> EditOutcome {
        handleKeyInner(ev, layout: layout, textSystem: textSystem, pixelScale: pixelScale, readOnly: true)
    }

    internal mutating func handleKey(_ ev: KeyEvent, layout: ShapedText?, textSystem: TextSystem?, pixelScale: Float) -> EditOutcome {
        handleKeyInner(ev, layout: layout, textSystem: textSystem, pixelScale: pixelScale, readOnly: false)
    }

    @discardableResult
    public mutating func keyInOn(_ ev: KeyEvent, layout: ShapedText? = nil, platform: KeyPlatform) -> EditOutcome {
        handleKeyInner(ev, layout: layout, textSystem: nil, pixelScale: 1, readOnly: false, platform: platform)
    }

    @discardableResult
    public mutating func keyInReadOnlyOn(_ ev: KeyEvent, layout: ShapedText? = nil, platform: KeyPlatform) -> EditOutcome {
        handleKeyInner(ev, layout: layout, textSystem: nil, pixelScale: 1, readOnly: true, platform: platform)
    }

    internal mutating func handleKeyInner(
        _ ev: KeyEvent,
        layout: ShapedText?,
        textSystem: TextSystem?,
        pixelScale: Float,
        readOnly: Bool,
        platform: KeyPlatform = .current
    ) -> EditOutcome {
        didRequestBlur = false
        if case .modifier = ev.key { return .ignored }
        let shift = ev.mods.shift
        let alt = ev.mods.alt
        let savedColumn = caretColumn

        if isHiddenMultiline {
            switch ev.key {
            case .arrowLeft, .arrowRight, .arrowUp, .arrowDown, .home, .end:
                cursor = textByteCount
                anchor = shift ? 0 : cursor
                return .navigation
            default:
                break
            }
        }

        if ev.key == .enter && returnInsertsNewline && multiline && !isSecure {
            guard preedit == nil && !readOnly else { return .ignored }
            let held = ChordBits.held(ev.mods, platform: platform)
            if held == ChordBits.primary { return .submit }
            if held & ~(ChordBits.shift | ChordBits.alt) != 0 { return .ignored }
        }

        if let ctrlLetter = ev.controlBindingOn(platform) {
            switch ctrlLetter {
            case "a", "e", "b", "f", "p", "n":
                if isHiddenMultiline {
                    cursor = textByteCount
                    anchor = shift ? 0 : cursor
                    return .navigation
                }
                switch ctrlLetter {
                case "a", "e", "b", "f":
                    let right = ctrlLetter == "e" || ctrlLetter == "f"
                    let line = ctrlLetter == "a" || ctrlLetter == "e"
                    let arrow = KeyEvent(key: right ? .arrowRight : .arrowLeft, mods: Mods(shift: shift, cmd: line))
                    return handleKeyInner(arrow, layout: layout, textSystem: textSystem, pixelScale: pixelScale, readOnly: readOnly, platform: platform)
                default:
                    if !secondaryCaretsStorage.isEmpty {
                        let navEv = KeyEvent(key: ctrlLetter == "n" ? .arrowDown : .arrowUp, mods: Mods(shift: shift))
                        multiNavigate(navEv, layout: layout, textSystem: textSystem, pixelScale: pixelScale, primaryCol: savedColumn, platform: platform)
                    } else {
                        moveVerticalKey(down: ctrlLetter == "n", extend: shift, layout: layout, textSystem: textSystem, pixelScale: pixelScale)
                    }
                }
                return .navigation
            case "d":
                guard !readOnly else { return .ignored }
                let before = text
                if !secondaryCaretsStorage.isEmpty {
                    multiDelete(word: false)
                } else {
                    deleteForward(word: false, kind: .delete)
                }
                return text != before ? .modified : .navigation
            case "h":
                guard !readOnly else { return .ignored }
                let beforeText = text
                let beforeBlocks = blockStorage
                if !secondaryCaretsStorage.isEmpty {
                    multiBackspace(word: false, line: false)
                } else {
                    backspace(word: false, line: false, kind: .delete)
                }
                return (text != beforeText || blockStorage != beforeBlocks) ? .modified : .navigation
            case "k":
                guard !readOnly else { return .ignored }
                var discarded = ""
                return applyCommand(.deleteToEndOfLine, layout: layout, killBuffer: &discarded,
                                    platform: platform, textSystem: textSystem, pixelScale: pixelScale)
            default:
                break
            }
        }

        if let command = ev.editCommandOn(platform) {
            breakHistoryGroup()
            switch command {
            case "a":
                selectAll()
                return .navigation
            case "z" where !readOnly:
                return (shift ? redo() : undo()) ? .modified : .ignored
            case "y" where !readOnly && !platform.isMac:
                return redo() ? .modified : .ignored
            case "b", "i", "u":
                guard !readOnly, let mark = formatChord(ev, on: platform) else { return .ignored }
                toggleMark(mark)
                return .modified
            case "c":
                return copy().map(EditOutcome.copy) ?? .ignored
            case "x" where !readOnly:
                return cut().map(EditOutcome.copy) ?? .ignored
            default: return .ignored
            }
        }
        if ev.isCommandChordOn(platform) || ev.isWindowMenuChordOn(platform) { return .ignored }

        if !secondaryCaretsStorage.isEmpty {
            switch ev.key {
            case .arrowLeft, .arrowRight, .arrowUp, .arrowDown, .home, .end:
                breakHistoryGroup()
                multiNavigate(ev, layout: layout, textSystem: textSystem, pixelScale: pixelScale, primaryCol: savedColumn, platform: platform)
                return .navigation
            default:
                break
            }
        }

        if !shift && hasSelection && (ev.key == .arrowLeft || ev.key == .arrowRight) {
            collapseHorizontalSelection(right: ev.key == .arrowRight, layout: layout,
                                        textSystem: textSystem, pixelScale: pixelScale)
            return .navigation
        }

        // Native Ctrl is both the physical word modifier and the shortcut modifier on Windows and Linux.
        // A script can send cmd without Ctrl to request the same line command as an Apple keyboard.
        if ev.mods.isTextLineCommand(on: platform) {
            switch ev.key {
            case .arrowLeft, .arrowRight:
                moveToLineEdge(end: ev.key == .arrowRight, extend: shift, layout: layout, textSystem: textSystem)
                return .navigation
            case .arrowUp:
                setCursor(utf8Offset: 0, extendSelection: shift)
                return .navigation
            case .arrowDown:
                setCursor(utf8Offset: textByteCount, extendSelection: shift)
                return .navigation
            case .backspace:
                guard !readOnly else { return .ignored }
                if !secondaryCaretsStorage.isEmpty {
                    let before = text
                    multiBackspace(word: false, line: true)
                    return text != before ? .modified : .ignored
                }
                let start = lineStart(for: cursor)
                if start < cursor || hasSelection {
                    backspace(word: false, line: true, kind: .deleteRun)
                    return .modified
                }
                return .ignored
            case .delete:
                guard !readOnly else { return .ignored }
                let end = lineEnd(for: cursor)
                if cursor < end || hasSelection {
                    let before = captureUndoBaseline()
                    let r = hasSelection ? selectedUTF8Range : cursor..<end
                    let covered = coverPills(r.lowerBound, r.upperBound)
                    let range = covered.0..<covered.1
                    applyRichReplace(range: range, replacement: "", insertedMarks: [], newLineBlock: nil, markNewLinesSoft: false)
                    adjustMarks(replacedRange: range, newLength: 0)
                    cursor = snapToGraphemeBoundary(range.lowerBound)
                    anchor = cursor
                    recordUndoChange(before: before, kind: .deleteRun)
                    markEdited()
                    return .modified
                }
                return .ignored
            default:
                break
            }
        }

        switch ev.key {
        case .text, .space, .backspace, .delete, .enter:
            break
        default:
            breakHistoryGroup()
        }

        let word = alt || (ev.mods.ctrl && !platform.isMac)
        switch ev.key {
        case .backspace:
            guard !readOnly else { return .ignored }
            let beforeText = text
            let beforeBlocks = blockStorage
            if !secondaryCaretsStorage.isEmpty {
                multiBackspace(word: word, line: false)
            } else {
                backspace(word: word, line: false, kind: word ? .deleteRun : .delete)
            }
            return (text != beforeText || blockStorage != beforeBlocks) ? .modified : .navigation

        case .delete:
            guard !readOnly else { return .ignored }
            let before = text
            if !secondaryCaretsStorage.isEmpty {
                multiDelete(word: word, platform: platform)
            } else {
                deleteForward(word: word, kind: word ? .deleteRun : .delete, platform: platform)
            }
            return text != before ? .modified : .navigation

        case .arrowLeft, .arrowRight:
            let right = ev.key == .arrowRight
            if !readOnly && right && !shift && !alt && !ev.mods.ctrl && atEndOfTrailingBlock() {
                leaveTrailingBlock()
                return .modified
            }
            if let (nextPos, aff) = visualStep(layout: layout, right: right, word: word, platform: platform) {
                setCursor(utf8Offset: nextPos, extendSelection: shift)
                caretAffinity = aff
            } else if right {
                moveRight(extend: shift, word: word, platform: platform)
            } else {
                moveLeft(extend: shift, word: word)
            }
            return .navigation

        case .arrowUp, .arrowDown:
            let down = ev.key == .arrowDown
            if !readOnly && down && !shift && !alt && !ev.mods.ctrl && atEndOfTrailingBlock() {
                leaveTrailingBlock()
                return .modified
            }
            moveVerticalKey(down: down, extend: shift, layout: layout, textSystem: textSystem, pixelScale: pixelScale)
            return .navigation

        case .home, .end:
            let end = ev.key == .end
            if homeEndIsDoc(ev.mods, macos: platform.isMac, lineHomeEnd: lineHomeEnd) {
                setCursor(utf8Offset: end ? textByteCount : 0, extendSelection: shift)
            } else {
                moveToLineEdge(end: end, extend: shift, layout: layout, textSystem: textSystem)
            }
            return .navigation

        case .enter:
            if preedit != nil || readOnly {
                return .ignored
            }
            if !multiline {
                return .submit
            }
            if isSecure {
                if ev.mods.ctrl || ev.mods.cmd {
                    return .submit
                }
                insert("\n", kind: .lineBreak)
                return .modified
            }
            if !secondaryCaretsStorage.isEmpty {
                if shift || alt || returnInsertsNewline {
                    multiInsert("\n", kind: .lineBreak)
                    return .modified
                }
                return .submit
            }
            syncRichInvariants()
            let r = selectedUTF8Range
            let lineIdx = lineIndexOfUTF8(r.lowerBound)
            let blk = lineIdx < blockStorage.count ? blockStorage[lineIdx] : .paragraph
            let lineRange = lineRangeUTF8(of: lineIdx)
            if shift && isRichEnabled {
                // Rules are standalone dividers and always break into a paragraph.
                insertNewline(blockForNewLine: blk == .rule ? .paragraph : blk, soft: blk != .rule)
                return .modified
            }
            if shift || alt {
                insertNewline(blockForNewLine: blk == .rule ? .paragraph : blk, soft: false)
                return .modified
            }
            switch blk {
            case .code:
                let nextNotCode = (lineIdx + 1 >= blockStorage.count) || blockStorage[lineIdx + 1] != .code
                if r.isEmpty && lineRange.isEmpty && nextNotCode {
                    setBlock(.paragraph)
                } else {
                    insertNewline(blockForNewLine: .code, soft: false)
                }
                return .modified
            case .bullet, .numbered, .quote:
                if r.isEmpty && lineRange.isEmpty {
                    setBlock(.paragraph)
                } else {
                    insertNewline(blockForNewLine: blk, soft: false)
                }
                return .modified
            case .heading:
                if r.isEmpty && lineRange.isEmpty {
                    setBlock(.paragraph)
                } else {
                    insertNewline(blockForNewLine: .paragraph, soft: false)
                }
                return .modified
            case .rule:
                insertNewline(blockForNewLine: .paragraph, soft: false)
                return .modified
            case .paragraph:
                if returnInsertsNewline {
                    insertNewline(blockForNewLine: .paragraph, soft: false)
                    return .modified
                }
                return .submit
            }

        case .tab:
            guard !readOnly else { return .ignored }
            if !isSecure && multiline && !ev.mods.cmd && !alt && !ev.mods.ctrl {
                if activeBlock == .code && !shift {
                    insert("\t", kind: .text)
                    return .modified
                }
                if shift {
                    if outdentList() { return .modified }
                } else {
                    if indentList() { return .modified }
                }
            }
            return .ignored

        case .escape:
            if preedit != nil {
                cancelPreedit()
                return .modified
            }
            if clearExtraCarets() {
                return .navigation
            }
            didRequestBlur = true
            return .ignored

        case .space:
            guard !readOnly else { return .ignored }
            if !ev.mods.ctrl {
                insertComposedText(" ")
                return .modified
            }
            return .ignored

        case .text(let s):
            // Physical control keys can also arrive as raw text. A keyboard
            // commit containing a tab, or a multiline return, is valid input.
            guard !readOnly, s.unicodeScalars.contains(where: {
                $0.properties.generalCategory != .control || $0 == "\t"
                    || (multiline && ($0 == "\n" || $0 == "\r"))
            }) else { return .ignored }
            if !ev.mods.ctrl || (!platform.isMac && ev.mods.alt) {
                insertComposedText(s)
                return .modified
            }
            return .ignored

        default:
            return .ignored
        }
    }

    /// Returns `true` for non-Apple AltGr text input (`Ctrl+Alt` carrying a printable `.text`
    /// payload on Windows/Linux without `Cmd`), which must pass through the `primaryCommand`
    /// guard and reach `.text` insertion.
    internal static func isNonAppleAltGrText(_ ev: KeyEvent, on platform: KeyPlatform = .current) -> Bool {
        guard !platform.isMac, ev.mods.ctrl, ev.mods.alt, !ev.mods.cmd else { return false }
        if case .text = ev.key { return true }
        return false
    }

    /// Target UTF-8 byte offset for `Key.home` (`!end`) or `Key.end` (`end`) on `macos`
    /// (`TextEdit::home_end_target`).
    public func homeEndTarget(layout: ShapedText?, end: Bool, mods: Mods, macos: Bool, textSystem: TextSystem? = nil) -> Int {
        if homeEndIsDoc(mods, macos: macos, lineHomeEnd: lineHomeEnd) {
            return end ? textByteCount : 0
        }
        if let layout, layout.cursorLineCount > 0 {
            let ts = textSystem ?? TextSystem()
            return ts.lineEdge(in: layout, utf8Offset: cursor, toEnd: end, affinity: caretAffinity).utf8Offset
        }
        return end ? lineEnd(for: cursor) : lineStart(for: cursor)
    }

    /// Masked display string (`"••••••••••••"` for hidden multi-line, `•` per scalar for hidden single-line).
    public var displayString: String {
        guard isSecure && !isRevealed else { return text }
        if multiline {
            return textByteCount == 0 ? "" : Self.multilineSecureMask
        }
        return String(repeating: "•", count: maskedScalarCount(through: textByteCount))
    }

    // Each non-continuation byte starts one scalar. Count the slots
    // straight from the secure allocation without decoding a hidden value.
    private func maskedScalarCount(through end: Int) -> Int {
        withUTF8 { bytes in
            var count = 0
            for byte in bytes.prefix(end) where byte & 0xc0 != 0x80 { count += 1 }
            return count
        }
    }

    /// UTF-8 byte offset in `displayString` corresponding to `byte` in `text` (`TextEdit::display_index`, `46dfcd834`).
    /// On a hidden single-line secure field, a mid-character byte floors to its scalar start before counting bullets.
    public func displayIndex(forUTF8Offset byte: Int) -> Int {
        if isSecure && !isRevealed {
            if multiline {
                return textByteCount == 0 ? 0 : Self.multilineSecureMask.utf8.count
            }
            return maskedScalarCount(through: clampScalarBoundary(byte)) * "•".utf8.count
        }
        if hasDisplayTransforms {
            return transformModelToDisplay(byte)
        }
        return min(max(0, byte), textByteCount)
    }

    // MARK: - Grapheme & Word Boundary Helpers

    public func snapToGraphemeBoundary(_ utf8Offset: Int) -> Int {
        let clamped = utf8Offset.clamped(to: 0...textByteCount)
        guard clamped > 0, clamped < textByteCount else { return clamped }
        let text = self.text
        let lower = text.graphemeByte(atOrBefore: clamped)
        guard lower < clamped else { return lower }
        let start = text.utf8.index(text.startIndex, offsetBy: lower)
        let upper = text.utf8.distance(from: text.startIndex, to: text.index(after: start))
        return clamped - lower <= upper - clamped ? lower : upper
    }

    public func stringIndex(forUTF8Offset offset: Int) -> String.Index {
        let clamped = snapToGraphemeBoundary(offset)
        return text.utf8.index(text.utf8.startIndex, offsetBy: clamped)
    }

    private func prevGraphemeBoundary(from offset: Int) -> Int {
        let idx = stringIndex(forUTF8Offset: offset)
        guard idx > text.startIndex else { return 0 }
        let prev = text.index(before: idx)
        return text.utf8.distance(from: text.utf8.startIndex, to: prev.samePosition(in: text.utf8)!)
    }

    private func nextGraphemeBoundary(from offset: Int) -> Int {
        let idx = stringIndex(forUTF8Offset: offset)
        guard idx < text.endIndex else { return textByteCount }
        let next = text.index(after: idx)
        return text.utf8.distance(from: text.utf8.startIndex, to: next.samePosition(in: text.utf8)!)
    }

    private func isWordChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    /// Strip hard breaks from single-line input. Tabs and other characters
    /// are part of the value, including in passwords. Multiline input folds
    /// CRLF to LF and secure multiline fields also normalize a lone CR.
    internal func sanitizeInput(_ s: String) -> String {
        Self.sanitizeInput(s, multiline: multiline, isSecure: isSecure)
    }

    internal static func sanitizeInput(_ s: String, multiline: Bool, isSecure: Bool) -> String {
        // CRLF is one Character, but the normalization rules apply to scalars.
        if multiline && !s.utf8.contains(0x0D) { return s }
        var out = ""
        out.reserveCapacity(s.utf8.count)
        if !multiline {
            for scalar in s.unicodeScalars {
                switch scalar {
                case "\n", "\r", "\u{2028}", "\u{2029}": continue
                default: out.unicodeScalars.append(scalar)
                }
            }
        } else {
            var pendingCR = false
            for scalar in s.unicodeScalars {
                if pendingCR && scalar != "\n" { out.unicodeScalars.append(isSecure ? "\n" : "\r") }
                pendingCR = scalar == "\r"
                if !pendingCR { out.unicodeScalars.append(scalar) }
            }
            if pendingCR { out.unicodeScalars.append(isSecure ? "\n" : "\r") }
        }
        return out
    }

    private func prevBackspaceBoundary(from offset: Int) -> Int {
        prevBackspace(in: text, before: snapToGraphemeBoundary(offset))
    }

    private func visualStep(layout: ShapedText?, right: Bool, word: Bool, platform: KeyPlatform) -> (Int, TextAffinity)? {
        guard let shaped = layout else { return nil }
        let arrow: CaretArrow = {
            switch (right, word) {
            case (false, false): return .left
            case (true, false): return .right
            case (false, true): return .wordLeft
            case (true, true): return .wordRight
            }
        }()
        let hidden = isSecure && !isRevealed
        // The layout is of the display text: step there and map back through concealed and
        // replacement transforms (`input.rs::visual_step`, upstream 17b7cc5ac).
        let transformed = hasDisplayTransforms
        let curDisp = transformed ? displayIndex(forUTF8Offset: cursor) : cursor
        guard let (landing, flow) = CaretVisualStepper.visualIn(
            shaped,
            at: curDisp,
            side: caretAffinity,
            arrow: arrow,
            hidden: hidden
        ) else {
            return nil
        }
        switch landing {
        case .at(var j, var side):
            if word && !platform.isMac {
                // Chromium advances through spaces after a word in the
                // current visual direction. A bidi run can reverse it.
                let step: CaretArrow = right ? .right : .left
                while CaretVisualStepper.spaceAhead(shaped, at: j, side: side, right: right),
                      case let (.at(next, nextSide), _)? = CaretVisualStepper.visualIn(
                        shaped, at: j, side: side, arrow: step, hidden: hidden),
                      next != j || nextSide != side {
                    j = next
                    side = nextSide
                }
            }
            if transformed {
                return (modelIndexStepping(j, forward: j >= curDisp), side)
            }
            return (snapToGraphemeBoundary(j), side)
        case .edge:
            let forward = right == (flow == .ltr)
            let nextPos: Int = {
                switch (forward, word) {
                case (true, false):
                    return pillAfter(cursor) ?? (transformed ? nextVisibleChar(cursor) : nextGraphemeBoundary(from: cursor))
                case (true, true):
                    return nextWord(cursor, platform: platform)
                case (false, false):
                    return pillBefore(cursor) ?? (transformed ? prevVisibleChar(cursor) : prevGraphemeBoundary(from: cursor))
                case (false, true):
                    return prevWordBoundary(from: cursor)
                }
            }()
            return (nextPos, .downstream)
        }
    }

    private func prevWordBoundary(from offset: Int) -> Int {
        prevWord(offset)
    }

    private func nextWordBoundary(from offset: Int) -> Int {
        nextWord(offset)
    }

    internal func lineStart(for offset: Int) -> Int {
        var idx = stringIndex(forUTF8Offset: offset)
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            if text[prev].isNewline { break }
            idx = prev
        }
        return text.utf8.distance(from: text.utf8.startIndex, to: idx.samePosition(in: text.utf8)!)
    }

    internal func lineEnd(for offset: Int) -> Int {
        var idx = stringIndex(forUTF8Offset: offset)
        while idx < text.endIndex && !text[idx].isNewline {
            idx = text.index(after: idx)
        }
        return text.utf8.distance(from: text.utf8.startIndex, to: idx.samePosition(in: text.utf8)!)
    }

    private func graphemeCount(from startUTF8: Int, to endUTF8: Int) -> Int {
        guard endUTF8 > startUTF8 else { return 0 }
        let s = stringIndex(forUTF8Offset: startUTF8)
        let e = stringIndex(forUTF8Offset: endUTF8)
        return text.distance(from: s, to: e)
    }

    private func utf8Offset(from startUTF8: Int, advancingGraphemes count: Int, limit limitUTF8: Int) -> Int {
        var idx = stringIndex(forUTF8Offset: startUTF8)
        let limitIdx = stringIndex(forUTF8Offset: limitUTF8)
        var remaining = count
        while remaining > 0 && idx < limitIdx {
            idx = text.index(after: idx)
            remaining -= 1
        }
        return text.utf8.distance(from: text.utf8.startIndex, to: idx.samePosition(in: text.utf8)!)
    }

    internal mutating func adjustMarks(replacedRange: Range<Int>, newLength: Int) {
        guard !marks.isEmpty else { return }
        let delta = newLength - replacedRange.count
        var updated: [TextMark] = []
        updated.reserveCapacity(marks.count)
        for var m in marks {
            if m.utf8Range.upperBound <= replacedRange.lowerBound {
                updated.append(m)
            } else if m.utf8Range.lowerBound >= replacedRange.upperBound {
                m.utf8Range = (m.utf8Range.lowerBound + delta)..<(m.utf8Range.upperBound + delta)
                updated.append(m)
            } else {
                let newLo = min(m.utf8Range.lowerBound, replacedRange.lowerBound)
                let tail = max(0, m.utf8Range.upperBound - replacedRange.upperBound)
                let newHi = newLo + max(0, min(m.utf8Range.upperBound, replacedRange.lowerBound) - newLo) + newLength + tail
                if newHi > newLo {
                    m.utf8Range = newLo..<newHi
                    updated.append(m)
                }
            }
        }
        marks = updated
    }

    internal mutating func setSelectionRaw(anchor newAnchor: Int, cursor newCursor: Int) {
        self.anchor = newAnchor
        self.cursor = newCursor
    }

    internal func lineRangeUTF8(of lineIndex: Int) -> Range<Int> {
        let start = lineStart(for: 0) // keep helper structure clear
        _ = start
        var cur = 0
        var lineLo = 0
        for (i, b) in text.utf8.enumerated() {
            if b == 0x0A {
                if cur == lineIndex { return lineLo..<i }
                lineLo = i + 1
                cur += 1
            }
        }
        if cur == lineIndex { return lineLo..<textByteCount }
        return textByteCount..<textByteCount
    }

    internal func lineIndexOfUTF8(_ byteOffset: Int) -> Int {
        let clamped = min(max(0, byteOffset), textByteCount)
        var count = 0
        var i = 0
        for b in text.utf8 {
            if i >= clamped { break }
            if b == 0x0A { count += 1 }
            i += 1
        }
        return count
    }
    internal func lineStartUTF8(for offset: Int) -> Int {
        lineStart(for: offset)
    }

    internal func prevBackspaceUTF8(from offset: Int) -> Int {
        prevBackspaceBoundary(from: offset)
    }

    internal func nextGraphemeUTF8(from offset: Int) -> Int {
        nextGraphemeBoundary(from: offset)
    }

    internal func prevGraphemeUTF8(from offset: Int) -> Int {
        prevGraphemeBoundary(from: offset)
    }

    internal mutating func setTextStorageRaw(_ newText: String) {
        self.text = newText
    }
}

// MARK: - Spellcheck Integration on TextEdit

extension TextEdit {
    /// Returns UTF-8 byte ranges of misspelled words when `spellcheckEnabled` is true and `!isSecure`.
    public func misspelledUTF8Ranges(using checker: SpellChecker = .shared) -> [Range<Int>] {
        guard spellcheckEnabled && !isSecure else { return [] }
        return checker.misspelledUTF8Ranges(in: text)
    }

    /// Returns `(range, word, suggestions)` if `offset` lies within a misspelled word.
    public func spellingSuggestions(
        atUTF8Offset offset: Int,
        using checker: SpellChecker = .shared
    ) -> (range: Range<Int>, word: String, suggestions: [String])? {
        let ranges = misspelledUTF8Ranges(using: checker)
        guard let hit = ranges.first(where: { $0.contains(offset) || $0.upperBound == offset }) else {
            return nil
        }
        let lo = stringIndex(forUTF8Offset: hit.lowerBound)
        let hi = stringIndex(forUTF8Offset: hit.upperBound)
        let word = String(text[lo..<hi])
        return (hit, word, checker.suggestions(for: word))
    }

    /// Replaces `range` (e.g. a misspelled word) with `replacement` while recording an undo snapshot.
    public mutating func replaceUTF8Range(_ range: Range<Int>, with replacement: String) {
        let lo = max(0, min(textByteCount, range.lowerBound))
        let hi = max(lo, min(textByteCount, range.upperBound))
        let before = captureUndoBaseline()
        let startIdx = stringIndex(forUTF8Offset: lo)
        let endIdx = stringIndex(forUTF8Offset: hi)
        text.replaceSubrange(startIdx..<endIdx, with: replacement)
        noteTextReplace(lo, hi, replacement.utf8.count)
        let newCursor = lo + replacement.utf8.count
        cursor = newCursor
        anchor = newCursor
        adjustMarks(replacedRange: lo..<hi, newLength: replacement.utf8.count)
        recordUndoChange(before: before, kind: .other)
    }
}

extension TextEdit: CustomDebugStringConvertible {
    public var debugDescription: String {
        if isSecure {
            return "TextEdit(text: \"[redacted]\", anchor: [redacted], cursor: [redacted], marks: \(marks.count), blocks: \(blockStorage.count), isSecure: \(isSecure), isRevealed: \(isRevealed))"
        }
        let sec = secondaryCaretsStorage.isEmpty ? "" : ", secondary: \(secondaryCaretsStorage.map(\.asCaret))"
        return "TextEdit(text: \(String(reflecting: text)), anchor: \(anchor), cursor: \(cursor)\(sec), marks: \(marks.count), blocks: \(blockStorage.count), isSecure: \(isSecure), isRevealed: \(isRevealed))"
    }
}
