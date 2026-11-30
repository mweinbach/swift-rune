import Foundation

// =============================================================================
// Linux Desktop Services, Color Scheme, Settings Portal, Languages, Text Scale,
// Secret Service Credentials, Logind Power, D-Bus Application & Wayland
// GlobalShortcuts Session
// (`platform/{linux_color_scheme,desktop_settings,languages,text_scale}.rs`,
//  `credentials/secret_service.rs`, `power/linux.rs`,
//  `open_url/instance/dbus.rs`, `shortcuts/wayland_session.rs`)
// =============================================================================

// MARK: - Linux Desktop Dark/Light Fallback Readers (`linux_color_scheme.rs`)

public enum LinuxColorScheme {
    /// Returns whether a GTK theme name explicitly denotes a dark variant
    /// (`Adwaita-dark`, `Yaru-dark`, `Adwaita:dark`, `dark`).
    public static func gtkThemeIsDark(_ name: String) -> Bool {
        let trimmed = trimQuotesAndSpaces(name)
        let lower = trimmed.lowercased()
        return lower.hasSuffix("-dark") || lower.hasSuffix(":dark") || lower == "dark"
    }

    /// Resolves GNOME GSettings `org.gnome.desktop.interface` `color-scheme` and optional
    /// `gtk-theme` into `true` (dark), `false` (light), or `nil` (unknown).
    public static func resolveGSettingsDark(colorScheme: String?, gtkTheme: String?) -> Bool? {
        if let raw = colorScheme {
            let value = trimQuotesAndSpaces(raw).lowercased()
            if value == "prefer-dark" { return true }
            if value == "prefer-light" { return false }
            if value == "default" {
                return gtkTheme.map(gtkThemeIsDark) ?? false
            }
        }
        if let theme = gtkTheme, gtkThemeIsDark(theme) {
            return true
        }
        return nil
    }

    /// Parses a GTK `settings.ini` (`gtk-4.0/settings.ini` or `gtk-3.0/settings.ini`) file.
    public static func parseGtkSettingsIniDark(_ rawContents: String) -> Bool? {
        let contents = rawContents.hasPrefix("\u{FEFF}") ? String(rawContents.dropFirst()) : rawContents
        var inSettings = false
        var themeDark: Bool?
        for rawLine in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let sec = line.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                inSettings = sec.caseInsensitiveCompare("Settings") == .orderedSame
                continue
            }
            guard inSettings, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if key.caseInsensitiveCompare("gtk-application-prefer-dark-theme") == .orderedSame {
                let lower = val.lowercased()
                if lower == "1" || lower == "true" || lower == "yes" { return true }
                if lower == "0" || lower == "false" || lower == "no" { return false }
            } else if key.caseInsensitiveCompare("gtk-theme-name") == .orderedSame && gtkThemeIsDark(val) {
                themeDark = true
            }
        }
        return themeDark
    }

    /// Parses KDE's `kdeglobals`: prefers `[Colors:Window] BackgroundNormal=R,G,B` perceptual
    /// luminance (`< 128_000`), falling back to `[General] ColorScheme` name.
    public static func parseKdeGlobalsDark(_ rawContents: String) -> Bool? {
        let contents = rawContents.hasPrefix("\u{FEFF}") ? String(rawContents.dropFirst()) : rawContents
        enum Section { case other, general, colorsWindow }
        var section: Section = .other
        var namedScheme: Bool?
        for rawLine in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let sec = line.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                if sec == "General" { section = .general }
                else if sec == "Colors:Window" { section = .colorsWindow }
                else { section = .other }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            switch section {
            case .colorsWindow where key == "BackgroundNormal":
                if let (r, g, b) = parseRgbTriplet(val) {
                    let luma = 299 * UInt32(r) + 587 * UInt32(g) + 114 * UInt32(b)
                    return luma < 128_000
                }
            case .general where key == "ColorScheme":
                let lower = val.lowercased()
                if lower.contains("dark") { namedScheme = true }
                else if lower.contains("light") { namedScheme = false }
            default:
                break
            }
        }
        return namedScheme
    }

    /// Orders desktop fallback sources: KDE checks `kdeglobals -> gtkIni`, non-KDE checks
    /// `gsettings -> gtkIni -> kdeglobals`.
    public static func resolveColorSchemeFallback(
        isKde: Bool,
        kdeglobals: () -> Bool?,
        gsettings: () -> Bool?,
        gtkIni: () -> Bool?
    ) -> Bool? {
        if isKde {
            return kdeglobals() ?? gtkIni()
        } else {
            return gsettings() ?? gtkIni() ?? kdeglobals()
        }
    }

    private static func trimQuotesAndSpaces(_ s: String) -> String {
        var str = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = str.first, first == "'" || first == "\"" {
            str.removeFirst()
        }
        while let last = str.last, last == "'" || last == "\"" {
            str.removeLast()
        }
        return str
    }

    private static func parseRgbTriplet(_ value: String) -> (UInt8, UInt8, UInt8)? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        guard let r = UInt8(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let g = UInt8(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)),
              let b = UInt8(parts[2].trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        return (r, g, b)
    }
}

// MARK: - XDG Desktop Settings Registry (`desktop_settings.rs`)

public extension DesktopSetting {
    var asBool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var asInt64: Int64? {
        switch self {
        case .int(let x): return x
        case .uint(let x): return x <= UInt64(Int64.max) ? Int64(x) : nil
        default: return nil
        }
    }

    var asDouble: Double? {
        switch self {
        case .int(let x): return Double(x)
        case .uint(let x): return Double(x)
        case .double(let x): return x
        default: return nil
        }
    }

    var asString: String? {
        if case .str(let s) = self { return s }
        return nil
    }
}

/// Thread-safe deduplicating dispatcher for desktop setting watches (`platform/desktop_settings.rs`).
public final class DesktopSettingsRegistry: @unchecked Sendable {
    public static let shared = DesktopSettingsRegistry()

    private struct Entry {
        var namespace: String
        var key: String
        var last: DesktopSetting?
        var onChange: @Sendable (DesktopSetting) -> Void
    }

    private let lock = NSLock()
    private var nextId: UInt64 = 1
    private var watches: [UInt64: Entry] = [:]

    public init() {}

    /// Registers a watch for `(namespace, key)`. Cancelling/deallocating the returned handle unregisters it.
    public func watch(
        namespace: String,
        key: String,
        onChange: @escaping @Sendable (DesktopSetting) -> Void
    ) -> DesktopSettingWatch {
        let id = lock.withLock { () -> UInt64 in
            let assigned = nextId
            nextId &+= 1
            watches[assigned] = Entry(namespace: namespace, key: key, last: nil, onChange: onChange)
            return assigned
        }
        return DesktopSettingWatch(id: id) { [weak self] in
            self?.unwatch(id)
        }
    }

    public func unwatch(_ id: UInt64) {
        lock.withLock { _ = watches.removeValue(forKey: id) }
    }

    /// Delivers a portal setting change to matching watches, deduplicating consecutive equal values.
    public func offer(namespace: String, key: String, value: DesktopSetting) {
        let callbacks: [@Sendable (DesktopSetting) -> Void] = lock.withLock {
            var matched: [@Sendable (DesktopSetting) -> Void] = []
            for id in watches.keys.sorted() {
                guard var entry = watches[id] else { continue }
                if entry.namespace == namespace && entry.key == key && entry.last != value {
                    entry.last = value
                    watches[id] = entry
                    matched.append(entry.onChange)
                }
            }
            return matched
        }
        for cb in callbacks {
            cb(value)
        }
    }

    public var activeWatchCount: Int {
        lock.withLock { watches.count }
    }
}

/// Follows one key of the desktop's settings while the returned `DesktopSettingWatch` lives.
public func desktopSetting(
    namespace: String,
    key: String,
    onChange: @escaping @Sendable (DesktopSetting) -> Void
) -> DesktopSettingWatch {
    DesktopSettingsRegistry.shared.watch(namespace: namespace, key: key, onChange: onChange)
}

// MARK: - Preferred User Languages (`languages.rs`)

public enum PlatformLanguages {
    /// Trims whitespace, drops empty entries, and removes duplicates while keeping preference order.
    public static func normalize<S: Sequence>(_ languages: S) -> [String] where S.Element == String {
        var out: [String] = []
        for raw in languages {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty && !out.contains(tag) {
                out.append(tag)
            }
        }
        return out
    }

    /// Parses a Windows double-NUL-terminated (`REG_MULTI_SZ`) UTF-16 language list.
    public static func parseWideMultiSz(_ units: [UInt16]) -> [String] {
        var segments: [String] = []
        var current: [UInt16] = []
        for u in units {
            if u == 0 {
                if current.isEmpty { break }
                segments.append(String(decoding: current, as: UTF16.self))
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(u)
            }
        }
        if !current.isEmpty {
            segments.append(String(decoding: current, as: UTF16.self))
        }
        return normalize(segments)
    }

    /// Parses POSIX locale variables (`LANGUAGE` colon list, then `LC_ALL`, `LC_MESSAGES`, `LANG`),
    /// stripping `.codeset` / `@modifier`, replacing `_` with `-`, and dropping `C`, `POSIX`, duplicates.
    public static func posixLanguages(env: (String) -> String?) -> [String] {
        var out: [String] = []
        var candidates: [String] = []
        if let list = env("LANGUAGE") {
            candidates.append(contentsOf: list.split(separator: ":", omittingEmptySubsequences: false).map(String.init))
        }
        for name in ["LC_ALL", "LC_MESSAGES", "LANG"] {
            if let v = env(name) {
                candidates.append(v)
            }
        }
        for raw in candidates {
            let cut = raw.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "." || $0 == "@" }.first ?? ""
            let tag = cut.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
            if tag.isEmpty || tag == "C" || tag == "POSIX" || out.contains(tag) { continue }
            out.append(tag)
        }
        return out
    }

    /// Whether a Win32 `WM_SETTINGCHANGE` area string announces a locale/language change.
    public static func isLocaleSettingChangeArea(_ area: String?) -> Bool {
        guard let area else { return false }
        return area.caseInsensitiveCompare("intl") == .orderedSame
    }
}

// MARK: - System Text-Size Scale (`text_scale.rs`)

public enum PlatformTextScale {
    public static let `default`: Float = 1.0
    public static let minScale: Float = 0.25
    public static let maxScale: Float = 5.0
    private static let iosDefaultBodyPoints: Double = 17.0

    /// Sanitizes a positive finite scale factor into `0.25...5.0`.
    public static func sanitize(_ scale: Float) -> Float? {
        guard scale.isFinite, scale > 0 else { return nil }
        return Swift.min(Swift.max(scale, minScale), maxScale)
    }

    public static func fromDouble(_ scale: Double) -> Float? {
        guard scale.isFinite, scale > 0 else { return nil }
        return Swift.min(Swift.max(Float(scale), minScale), maxScale)
    }

    /// Converts Windows `HKCU\Software\Microsoft\Accessibility\TextScaleFactor` DWORD percentage.
    public static func fromWindowsPercent(_ percent: UInt32) -> Float? {
        guard percent > 0 else { return nil }
        return sanitize(Float(percent) / 100.0)
    }

    /// Converts an iOS Dynamic Type body point size into a scale factor relative to 17 pt `Large`.
    public static func fromIOSBodyPoints(_ points: Double) -> Float? {
        fromDouble(points / iosDefaultBodyPoints)
    }

    /// Maps an iOS `UIContentSizeCategory` string to its body scale relative to 17 pt `Large`.
    public static func fromIOSCategory(_ category: String) -> Float? {
        let pt: Double
        switch category {
        case "UICTContentSizeCategoryXS", "UIContentSizeCategoryExtraSmall": pt = 14.0
        case "UICTContentSizeCategoryS", "UIContentSizeCategorySmall": pt = 15.0
        case "UICTContentSizeCategoryM", "UIContentSizeCategoryMedium": pt = 16.0
        case "UICTContentSizeCategoryL", "UIContentSizeCategoryLarge": pt = 17.0
        case "UICTContentSizeCategoryXL", "UIContentSizeCategoryExtraLarge": pt = 19.0
        case "UICTContentSizeCategoryXXL", "UIContentSizeCategoryExtraExtraLarge": pt = 21.0
        case "UICTContentSizeCategoryXXXL", "UIContentSizeCategoryExtraExtraExtraLarge": pt = 23.0
        case "UICTContentSizeCategoryAccessibilityM", "UIContentSizeCategoryAccessibilityMedium": pt = 28.0
        case "UICTContentSizeCategoryAccessibilityL", "UIContentSizeCategoryAccessibilityLarge": pt = 33.0
        case "UICTContentSizeCategoryAccessibilityXL", "UIContentSizeCategoryAccessibilityExtraLarge": pt = 40.0
        case "UICTContentSizeCategoryAccessibilityXXL", "UIContentSizeCategoryAccessibilityExtraExtraLarge": pt = 47.0
        case "UICTContentSizeCategoryAccessibilityXXXL", "UIContentSizeCategoryAccessibilityExtraExtraExtraLarge": pt = 53.0
        default: return nil
        }
        return fromIOSBodyPoints(pt)
    }

    /// Parses a `RUNE_TEXT_SCALE` environment string.
    public static func parseEnv(_ raw: String) -> Float? {
        guard let v = Float(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return sanitize(v)
    }
}

// MARK: - Linux Secret Service Credentials Protocol (`credentials/secret_service.rs`)

/// Minimal seam over freedesktop Secret Service 0.2 D-Bus operations so unlock verification,
/// prompt results, cross-collection tidy-up, and secret zeroing are tested off-screen.
public protocol LinuxSecretServiceOps {
    mutating func searchItems(service: String) throws(CredentialError) -> (unlocked: [String], locked: [String])
    mutating func unlock(objects: [String]) throws(CredentialError) -> (alreadyUnlocked: [String], prompt: String)
    mutating func promptUnlock(prompt: String) throws(CredentialError) -> [String]
    mutating func readAlias(_ alias: String) throws(CredentialError) -> String
    mutating func createCollection(label: String, alias: String) throws(CredentialError) -> (created: String, prompt: String)
    mutating func promptObjectPath(prompt: String) throws(CredentialError) -> String
    mutating func createItem(
        collection: String,
        service: String,
        account: String,
        label: String,
        secret: [UInt8]
    ) throws(CredentialError) -> (created: String, prompt: String)
    mutating func itemModified(item: String) throws(CredentialError) -> UInt64
    mutating func itemAccount(item: String) throws(CredentialError) -> String
    mutating func getSecret(item: String) throws(CredentialError) -> [UInt8]
    mutating func deleteItem(item: String) throws(CredentialError) -> String
    mutating func promptUnit(prompt: String) throws(CredentialError)
}

public enum LinuxSecretService {
    /// `xdg:schema` attribute for every item Rune stores.
    public static let schema = "dev.rune.Credential"
    public static let dbusDest = "org.freedesktop.secrets"
    public static let dbusServicePath = "/org/freedesktop/secrets"
    public static let dbusServiceInterface = "org.freedesktop.Secret.Service"
    public static let rpcTimeout: TimeInterval = 25.0
    public static let promptTimeout: TimeInterval = 300.0

    /// Zeroes `buffer` in place to minimize secret lifetime in memory.
    public static func zeroize(_ buffer: inout [UInt8]) {
        guard !buffer.isEmpty else { return }
        buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<raw.count {
                base.storeBytes(of: UInt8(0), toByteOffset: i, as: UInt8.self)
            }
        }
    }

    /// Unlocks every object path in `objects`; throws `.denied` on partial or refused unlock.
    public static func unlockWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        objects: [String]
    ) throws(CredentialError) {
        guard !objects.isEmpty else { return }
        let (alreadyUnlocked, prompt) = try ops.unlock(objects: objects)
        var unlocked = Set(alreadyUnlocked)
        if prompt != "/" {
            let fromPrompt = try ops.promptUnlock(prompt: prompt)
            unlocked.formUnion(fromPrompt)
        }
        guard objects.allSatisfy({ unlocked.contains($0) }) else {
            throw .denied
        }
    }

    public static func itemsWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        unlock: Bool
    ) throws(CredentialError) -> [String] {
        var (unlocked, locked) = try ops.searchItems(service: service)
        if unlock {
            try unlockWith(ops: &ops, objects: locked)
            unlocked.append(contentsOf: locked)
        }
        return unlocked
    }

    public static func collectionWith<O: LinuxSecretServiceOps>(
        ops: inout O
    ) throws(CredentialError) -> String {
        var path = try ops.readAlias("default")
        if path == "/" {
            let (made, prompt) = try ops.createCollection(label: "Login", alias: "default")
            let fromPrompt: String?
            if prompt == "/" {
                fromPrompt = nil
            } else {
                let p = try ops.promptObjectPath(prompt: prompt)
                fromPrompt = (p != "/") ? p : nil
            }
            if let p = fromPrompt {
                path = p
            } else if made != "/" {
                path = made
            } else {
                path = try ops.readAlias("default")
            }
            if path == "/" {
                throw .denied
            }
        }
        try unlockWith(ops: &ops, objects: [path])
        return path
    }

    private static func deleteWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        keepPath: String?
    ) throws(CredentialError) {
        for item in try itemsWith(ops: &ops, service: service, unlock: keepPath == nil) {
            if keepPath == item { continue }
            let prompt = try ops.deleteItem(item: item)
            if prompt != "/" {
                try ops.promptUnit(prompt: prompt)
            }
        }
    }

    public static func writeWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String,
        secret: [UInt8]
    ) throws(CredentialError) {
        let collection = try collectionWith(ops: &ops)
        let label = account.isEmpty ? service : "\(account) @ \(service)"
        var payload = secret
        defer { zeroize(&payload) }
        let (made, prompt) = try ops.createItem(
            collection: collection,
            service: service,
            account: account,
            label: label,
            secret: payload
        )
        let createdPath: String
        if prompt == "/" {
            createdPath = made
        } else {
            let fromPrompt = try ops.promptObjectPath(prompt: prompt)
            createdPath = (fromPrompt != "/") ? fromPrompt : made
        }
        if createdPath != "/" {
            _ = try? deleteWith(ops: &ops, service: service, keepPath: createdPath)
        }
    }

    public static func readWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String
    ) throws(CredentialError) -> Credential? {
        var newest: (UInt64, String)?
        for path in try itemsWith(ops: &ops, service: service, unlock: true) {
            let modified = try ops.itemModified(item: path)
            if let current = newest {
                if modified > current.0 || (modified == current.0 && path > current.1) {
                    newest = (modified, path)
                }
            } else {
                newest = (modified, path)
            }
        }
        guard let (_, path) = newest else { return nil }
        let account = try ops.itemAccount(item: path)
        let secret = try ops.getSecret(item: path)
        return Credential(account: account, secret: secret)
    }

    public static func deleteAllWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String
    ) throws(CredentialError) {
        try deleteWith(ops: &ops, service: service, keepPath: nil)
    }
}

// MARK: - Linux systemd-logind Power Events (`power.rs`, `power/linux.rs`)

public enum LinuxPowerEvents {
    /// Translates a systemd-logind `PrepareForSleep(bool)` D-Bus signal into a `PowerEvent`.
    public static func mapLogindPrepareForSleep(_ goingToSleep: Bool) -> PowerEvent {
        goingToSleep ? .willSleep : .didWake(user: true)
    }

    /// Deduplicating mapper for systemd-logind session `LockedHint` property updates.
    public static func stepLogindLockedHint(lastLocked: inout Bool?, locked: Bool) -> PowerEvent? {
        if lastLocked == locked { return nil }
        lastLocked = locked
        return locked ? .screenLocked : .screenUnlocked
    }
}

// MARK: - Linux `org.freedesktop.Application` D-Bus Activation (`open_url/instance/dbus.rs`)

public enum LinuxDBusApplication {
    /// Converts a well-known D-Bus application ID (at least 2 dot-separated elements,
    /// none starting with a digit) into its object path (`/` + `.` -> `/` and `-` -> `_`).
    public static func objectPath(for id: String) -> String? {
        guard !id.isEmpty, id.utf8.count <= 255, !id.hasPrefix(".") else { return nil }
        let elements = id.split(separator: ".", omittingEmptySubsequences: false)
        guard elements.count >= 2 else { return nil }
        for elem in elements {
            guard !elem.isEmpty else { return nil }
            if let first = elem.utf8.first, first >= UInt8(ascii: "0") && first <= UInt8(ascii: "9") {
                return nil
            }
            for b in elem.utf8 {
                let ok = (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
                    || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
                    || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
                    || b == UInt8(ascii: "_") || b == UInt8(ascii: "-")
                if !ok { return nil }
            }
        }
        return "/" + id.replacingOccurrences(of: ".", with: "/").replacingOccurrences(of: "-", with: "_")
    }

    /// Extracts the activation token from `platform_data` (`activation-token`, else `desktop-startup-id`).
    public static func extractActivationToken(from platformData: [String: String]) -> String? {
        for key in ["activation-token", "desktop-startup-id"] {
            if let value = platformData[key], !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

// MARK: - Wayland GlobalShortcuts Portal Session State Machine (`shortcuts/wayland_session.rs`)

public enum WaylandShortcutSession {
    public struct PortalShortcut: Sendable, Equatable, Hashable {
        public var id: UInt32
        public var portalId: String
        public var description: String
        public var preferredTrigger: String

        public init(id: UInt32, portalId: String, description: String, preferredTrigger: String) {
            self.id = id
            self.portalId = portalId
            self.description = description
            self.preferredTrigger = preferredTrigger
        }
    }

    public struct BindOutcome<H: Sendable & Equatable>: Sendable, Equatable {
        public var session: H
        public var boundPortalIds: [String]

        public init(session: H, boundPortalIds: [String]) {
            self.session = session
            self.boundPortalIds = boundPortalIds
        }
    }

    public enum QueuedOp<R: Sendable, U: Sendable>: Sendable {
        case register(items: [PortalShortcut], reply: R)
        case unregister(id: UInt32, reply: U)
    }

    public struct PendingRegister<R: Sendable>: Sendable {
        public var entries: [Result<PortalShortcut, ShortcutError>]
        public var reply: R

        public init(entries: [Result<PortalShortcut, ShortcutError>], reply: R) {
            self.entries = entries
            self.reply = reply
        }
    }

    public enum InFlight<R: Sendable, U: Sendable>: Sendable {
        case register(batches: [PendingRegister<R>])
        case unregister(target: [PortalShortcut], replies: [U])
        case restore
    }

    public enum State<H: Sendable & Equatable, R: Sendable, U: Sendable>: Sendable {
        case idle(committed: [PortalShortcut])
        case bound(session: H, committed: [PortalShortcut])
        case binding(
            attempt: AttemptToken,
            committed: [PortalShortcut],
            inFlight: InFlight<R, U>,
            queued: [QueuedOp<R, U>]
        )
        case closed

        public static var initial: State<H, R, U> { .idle(committed: []) }
    }

    public enum Event<H: Sendable & Equatable, R: Sendable, U: Sendable>: Sendable {
        case register(items: [PortalShortcut], reply: R)
        case unregister(id: UInt32, reply: U)
        case bindFinished(attempt: AttemptToken, result: Result<BindOutcome<H>, ShortcutError>)
        case activated(session: H, portalId: String, token: String?)
        case sessionClosed(session: H)
        case shutdown
    }

    public enum Effect<H: Sendable & Equatable, R: Sendable, U: Sendable>: Sendable {
        case closeSession(H)
        case bind(attempt: AttemptToken, shortcuts: [PortalShortcut])
        case cancelBind(AttemptToken)
        case replyRegister(reply: R, results: [Result<Void, ShortcutError>])
        case replyUnregister(reply: U, result: Result<Void, ShortcutError>)
        case activate(id: UInt32, token: String?)
    }

    public static func step<H: Sendable & Equatable, R: Sendable, U: Sendable>(
        seq: inout Seq,
        state: inout State<H, R, U>,
        event: Event<H, R, U>
    ) -> Effects<Effect<H, R, U>> {
        var effects = Effects<Effect<H, R, U>>.none
        switch event {
        case let .register(items, reply):
            switch state {
            case .closed:
                let results: [Result<Void, ShortcutError>] = items.map { _ in .failure(.notRunning) }
                effects.push(.replyRegister(reply: reply, results: results))
            case .binding(let attempt, let committed, let inFlight, var queued):
                queued.append(.register(items: items, reply: reply))
                state = .binding(attempt: attempt, committed: committed, inFlight: inFlight, queued: queued)
            case .idle, .bound:
                _ = startRegisterBatches(
                    seq: &seq, state: &state, rawBatches: [(items, reply)],
                    queued: [], effects: &effects
                )
            }

        case let .unregister(id, reply):
            switch state {
            case .closed:
                effects.push(.replyUnregister(reply: reply, result: .failure(.notRunning)))
            case .binding(let attempt, let committed, let inFlight, var queued):
                queued.append(.unregister(id: id, reply: reply))
                state = .binding(attempt: attempt, committed: committed, inFlight: inFlight, queued: queued)
            case .idle, .bound:
                _ = startUnregisters(
                    seq: &seq, state: &state, ops: [(id, reply)],
                    queued: [], effects: &effects
                )
            }

        case let .bindFinished(attempt, result):
            guard case .binding(let current, var committed, let inFlight, let queued) = state,
                  current == attempt
            else {
                if case .success(let outcome) = result {
                    effects.push(.closeSession(outcome.session))
                }
                return effects
            }
            state = .idle(committed: [])
            var shouldRestore = false
            switch inFlight {
            case .register(let batches):
                switch result {
                case .success(let outcome):
                    let bound = Set(outcome.boundPortalIds)
                    for batch in batches {
                        var results: [Result<Void, ShortcutError>] = []
                        results.reserveCapacity(batch.entries.count)
                        for entry in batch.entries {
                            switch entry {
                            case .success(let shortcut) where bound.contains(shortcut.portalId):
                                committed.append(shortcut)
                                results.append(.success(()))
                            case .success:
                                results.append(.failure(.permissionDenied))
                            case .failure(let err):
                                results.append(.failure(err))
                            }
                        }
                        effects.push(.replyRegister(reply: batch.reply, results: results))
                    }
                    if bound.isEmpty || committed.isEmpty {
                        effects.push(.closeSession(outcome.session))
                        state = .idle(committed: committed)
                    } else {
                        state = .bound(session: outcome.session, committed: committed)
                    }
                case .failure(let err):
                    for batch in batches {
                        let results: [Result<Void, ShortcutError>] = batch.entries.map { entry in
                            switch entry {
                            case .success: return .failure(err)
                            case .failure(let local): return .failure(local)
                            }
                        }
                        effects.push(.replyRegister(reply: batch.reply, results: results))
                    }
                    shouldRestore = !committed.isEmpty
                    state = .idle(committed: committed)
                }

            case .unregister(let target, let replies):
                switch result {
                case .success(let outcome):
                    for reply in replies {
                        effects.push(.replyUnregister(reply: reply, result: .success(())))
                    }
                    if outcome.boundPortalIds.isEmpty || target.isEmpty {
                        effects.push(.closeSession(outcome.session))
                        state = .idle(committed: target)
                    } else {
                        state = .bound(session: outcome.session, committed: target)
                    }
                case .failure(let err):
                    for reply in replies {
                        effects.push(.replyUnregister(reply: reply, result: .failure(err)))
                    }
                    state = .idle(committed: committed)
                }

            case .restore:
                switch result {
                case .success(let outcome):
                    if outcome.boundPortalIds.isEmpty || committed.isEmpty {
                        effects.push(.closeSession(outcome.session))
                        state = .idle(committed: committed)
                    } else {
                        state = .bound(session: outcome.session, committed: committed)
                    }
                case .failure:
                    state = .idle(committed: committed)
                }
            }

            drainQueued(seq: &seq, state: &state, queued: queued, effects: &effects)

            if shouldRestore, case .idle(let restCommitted) = state, !restCommitted.isEmpty {
                let nextAttempt = seq.nextAttempt()
                state = .binding(
                    attempt: nextAttempt,
                    committed: restCommitted,
                    inFlight: .restore,
                    queued: []
                )
                effects.push(.bind(attempt: nextAttempt, shortcuts: restCommitted))
            }

        case let .activated(session, portalId, token):
            if case .bound(let current, let committed) = state,
               current == session,
               let item = committed.first(where: { $0.portalId == portalId }) {
                effects.push(.activate(id: item.id, token: token))
            }

        case let .sessionClosed(session):
            if case .bound(let current, let committed) = state, current == session {
                state = .idle(committed: committed)
            }

        case .shutdown:
            let prev = state
            state = .closed
            switch prev {
            case .idle, .closed:
                break
            case .bound(let session, _):
                effects.push(.closeSession(session))
            case .binding(let attempt, _, let inFlight, let queued):
                effects.push(.cancelBind(attempt))
                failInFlight(inFlight, effects: &effects)
                for op in queued {
                    switch op {
                    case .register(let items, let reply):
                        effects.push(.replyRegister(reply: reply, results: items.map { _ in .failure(.notRunning) }))
                    case .unregister(_, let reply):
                        effects.push(.replyUnregister(reply: reply, result: .failure(.notRunning)))
                    }
                }
            }
        }
        return effects
    }

    private static func failInFlight<H: Sendable & Equatable, R: Sendable, U: Sendable>(
        _ inFlight: InFlight<R, U>,
        effects: inout Effects<Effect<H, R, U>>
    ) {
        switch inFlight {
        case .register(let batches):
            for batch in batches {
                let results: [Result<Void, ShortcutError>] = batch.entries.map { entry in
                    switch entry {
                    case .success: return .failure(.notRunning)
                    case .failure(let local): return .failure(local)
                    }
                }
                effects.push(.replyRegister(reply: batch.reply, results: results))
            }
        case .unregister(_, let replies):
            for reply in replies {
                effects.push(.replyUnregister(reply: reply, result: .failure(.notRunning)))
            }
        case .restore:
            break
        }
    }

    private static func drainQueued<H: Sendable & Equatable, R: Sendable, U: Sendable>(
        seq: inout Seq,
        state: inout State<H, R, U>,
        queued initialQueued: [QueuedOp<R, U>],
        effects: inout Effects<Effect<H, R, U>>
    ) {
        var queued = initialQueued
        while !queued.isEmpty {
            let front = queued.removeFirst()
            switch front {
            case .register(let items, let reply):
                var raw: [([PortalShortcut], R)] = [(items, reply)]
                while let next = queued.first, case .register(let moreItems, let moreReply) = next {
                    queued.removeFirst()
                    raw.append((moreItems, moreReply))
                }
                if let rest = startRegisterBatches(seq: &seq, state: &state, rawBatches: raw, queued: queued, effects: &effects) {
                    queued = rest
                } else {
                    return
                }
            case .unregister(let id, let reply):
                var ops: [(UInt32, U)] = [(id, reply)]
                while let next = queued.first, case .unregister(let moreId, let moreReply) = next {
                    queued.removeFirst()
                    ops.append((moreId, moreReply))
                }
                if let rest = startUnregisters(seq: &seq, state: &state, ops: ops, queued: queued, effects: &effects) {
                    queued = rest
                } else {
                    return
                }
            }
        }
    }

    private static func startRegisterBatches<H: Sendable & Equatable, R: Sendable, U: Sendable>(
        seq: inout Seq,
        state: inout State<H, R, U>,
        rawBatches: [([PortalShortcut], R)],
        queued: [QueuedOp<R, U>],
        effects: inout Effects<Effect<H, R, U>>
    ) -> [QueuedOp<R, U>]? {
        let committed: [PortalShortcut]
        switch state {
        case .idle(let c), .bound(_, let c): committed = c
        default: return queued
        }
        var seenIds = Set(committed.map(\.id))
        var seenPortalIds = Set(committed.map(\.portalId))
        var pendingBatches: [PendingRegister<R>] = []
        var toBind: [PortalShortcut] = []

        for (items, reply) in rawBatches {
            if items.isEmpty {
                effects.push(.replyRegister(reply: reply, results: []))
                continue
            }
            var entries: [Result<PortalShortcut, ShortcutError>] = []
            entries.reserveCapacity(items.count)
            var acceptedAny = false
            for item in items {
                if item.portalId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    entries.append(.failure(.invalidAccelerator("empty portal shortcut id")))
                } else if !seenIds.insert(item.id).inserted || !seenPortalIds.insert(item.portalId).inserted {
                    entries.append(.failure(.conflict(existingId: item.portalId)))
                } else {
                    toBind.append(item)
                    entries.append(.success(item))
                    acceptedAny = true
                }
            }
            if acceptedAny {
                pendingBatches.append(PendingRegister(entries: entries, reply: reply))
            } else {
                let results: [Result<Void, ShortcutError>] = entries.map { e in
                    switch e {
                    case .success: return .success(())
                    case .failure(let err): return .failure(err)
                    }
                }
                effects.push(.replyRegister(reply: reply, results: results))
            }
        }

        if toBind.isEmpty { return queued }

        let oldSession: H?
        let prevCommitted: [PortalShortcut]
        switch state {
        case .idle(let c):
            oldSession = nil
            prevCommitted = c
        case .bound(let s, let c):
            oldSession = s
            prevCommitted = c
        default:
            return queued
        }
        if let s = oldSession {
            effects.push(.closeSession(s))
        }
        var shortcuts = prevCommitted
        shortcuts.append(contentsOf: toBind)
        let attempt = seq.nextAttempt()
        state = .binding(
            attempt: attempt,
            committed: prevCommitted,
            inFlight: .register(batches: pendingBatches),
            queued: queued
        )
        effects.push(.bind(attempt: attempt, shortcuts: shortcuts))
        return nil
    }

    private static func startUnregisters<H: Sendable & Equatable, R: Sendable, U: Sendable>(
        seq: inout Seq,
        state: inout State<H, R, U>,
        ops: [(UInt32, U)],
        queued: [QueuedOp<R, U>],
        effects: inout Effects<Effect<H, R, U>>
    ) -> [QueuedOp<R, U>]? {
        let committed: [PortalShortcut]
        switch state {
        case .idle(let c), .bound(_, let c): committed = c
        default: return queued
        }
        var target = committed
        var removedReplies: [U] = []
        for (id, reply) in ops {
            if let pos = target.firstIndex(where: { $0.id == id }) {
                target.remove(at: pos)
                removedReplies.append(reply)
            } else {
                effects.push(.replyUnregister(reply: reply, result: .failure(.unknownId(String(id)))))
            }
        }
        if removedReplies.isEmpty { return queued }

        switch state {
        case .idle:
            state = .idle(committed: target)
            for reply in removedReplies {
                effects.push(.replyUnregister(reply: reply, result: .success(())))
            }
            return queued
        case .bound(let session, let prevCommitted):
            effects.push(.closeSession(session))
            if target.isEmpty {
                state = .idle(committed: [])
                for reply in removedReplies {
                    effects.push(.replyUnregister(reply: reply, result: .success(())))
                }
                return queued
            } else {
                let attempt = seq.nextAttempt()
                state = .binding(
                    attempt: attempt,
                    committed: prevCommitted,
                    inFlight: .unregister(target: target, replies: removedReplies),
                    queued: queued
                )
                effects.push(.bind(attempt: attempt, shortcuts: target))
                return nil
            }
        default:
            return queued
        }
    }
}
