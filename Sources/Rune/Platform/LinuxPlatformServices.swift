import Foundation
@_spi(RuneRuntime) import RuneI18n
#if os(Linux)
import CRuneLinux
import Dispatch
#endif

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
    public static let shared = DesktopSettingsRegistry(native: true)

    private struct Entry {
        var namespace: String
        var key: String
        var last: DesktopSetting?
        var onChange: @Sendable (DesktopSetting) -> Void
    }

    private let lock = NSLock()
    private var nextId: UInt64 = 1
    private var watches: [UInt64: Entry] = [:]
    private let native: Bool
    #if os(Linux)
    private let delivery = DispatchQueue(label: "rune-desktop-settings")
    private var pending: [(id: UInt64, value: DesktopSetting)] = []
    private var dispatching = false
    #endif

    public init() { native = false }
    private init(native: Bool) { self.native = native }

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
        #if os(Linux)
        if native, !namespace.utf8.contains(0), !key.utf8.contains(0) {
            rune_linux_desktop_setting_watch(id, namespace, key) { id, kind, signed, unsigned, real, string in
                let value: DesktopSetting
                switch Int(kind) {
                case RUNE_DESKTOP_BOOL: value = .bool(signed != 0)
                case RUNE_DESKTOP_SIGNED: value = .int(signed)
                case RUNE_DESKTOP_UNSIGNED: value = .uint(unsigned)
                case RUNE_DESKTOP_DOUBLE: value = .double(real)
                case RUNE_DESKTOP_STRING:
                    guard let string else { return }
                    value = .str(String(cString: string))
                default: return
                }
                DesktopSettingsRegistry.shared.enqueue(id: id, value: value)
            }
        }
        #endif
        return DesktopSettingWatch(id: id) { [weak self] in
            self?.unwatch(id)
        }
    }

    public func unwatch(_ id: UInt64) {
        let removed = lock.withLock { watches.removeValue(forKey: id) }
        #if os(Linux)
        if native, let removed, !removed.namespace.utf8.contains(0), !removed.key.utf8.contains(0) {
            rune_linux_desktop_setting_unwatch(id)
        }
        #else
        _ = removed
        #endif
    }

    #if os(Linux)
    /// Keep user callbacks off the D-Bus thread. A callback can cancel
    /// itself or create another watch without re-entering the registry.
    func enqueue(id: UInt64, value: DesktopSetting) {
        let schedule = lock.withLock {
            guard watches[id] != nil else { return false }
            pending.append((id, value))
            guard !dispatching else { return false }
            dispatching = true
            return true
        }
        if schedule { delivery.async { self.drain() } }
    }

    private func drain() {
        while true {
            let batch = lock.withLock { () -> [(id: UInt64, value: DesktopSetting)] in
                guard !pending.isEmpty else {
                    dispatching = false
                    return []
                }
                let count = min(pending.count, 64)
                var latest: [(id: UInt64, value: DesktopSetting)] = []
                for update in pending.prefix(count) {
                    latest.removeAll { $0.id == update.id }
                    latest.append(update)
                }
                pending.removeFirst(count)
                return latest
            }
            if batch.isEmpty { return }
            for (id, value) in batch {
                let callback = lock.withLock { () -> (@Sendable (DesktopSetting) -> Void)? in
                    guard var entry = watches[id], value != entry.last else { return nil }
                    entry.last = value
                    watches[id] = entry
                    return entry.onChange
                }
                callback?(value)
            }
        }
    }
    #endif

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
    public static func normalize<S: Sequence>(_ languages: S) -> [String] where S.Element == String {
        PreferredLanguages.normalize(languages)
    }

    public static func pushTag(_ output: inout [String], _ raw: String) {
        PreferredLanguages.pushTag(&output, raw)
    }

    public static func parseWideMultiSz(_ units: [UInt16]) -> [String] {
        PreferredLanguages.parseWideMultiSZ(units)
    }

    public static func posixLanguages(env: (String) -> String?) -> [String] {
        PreferredLanguages.posixLanguages(env)
    }

    public static func parseBCP47TagList(_ tags: String) -> [String] {
        PreferredLanguages.parseBCP47TagList(tags)
    }

    public static func mergeBCP47TagLists(_ appTags: String, _ systemTags: String) -> [String] {
        PreferredLanguages.mergeBCP47TagLists(appTags, systemTags)
    }

    @discardableResult
    public static func setAndroidLanguagesFromTags(_ tags: String) -> [String] {
        PreferredLanguages.setAndroidLanguagesFromTags(tags)
    }

    public static var androidLanguages: [String]? { PreferredLanguages.androidLanguages }

    static func read() -> [String] {
        #if os(WASI) && RUNE_BROWSER_TEXT
        // A request can precede the first window's preferences packet.
        let languages = normalize(BrowserSpellChecker().preferredLanguages)
        if !languages.isEmpty {
            PreferredLanguages.publish(languages)
            return languages
        }
        #endif
        return RuneI18n.systemLanguages()
    }

    static func publish(_ languages: [String]) {
        #if os(Android) || os(WASI)
        PreferredLanguages.publish(languages)
        #if os(Android)
        // A new Activity can be constructed after Android changes locale in
        // the same process. New windows start with the latest JNI snapshot.
        cache.lock.withLock { cache.snapshot = PreferredLanguages.androidLanguages }
        #endif
        #endif
    }

    /// Defer OS access until a view asks. Updates after the first read are
    /// kept per window so explicit overrides are independent.
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var snapshot: [String]?
        var generation: UInt64 = 0
    }
    private static let cache = Cache()

    static func cached() -> [String] {
        if let snapshot = cache.lock.withLock({ cache.snapshot }) { return snapshot }
        let fresh = read()
        return cache.lock.withLock {
            if let snapshot = cache.snapshot { return snapshot }
            cache.snapshot = fresh
            return fresh
        }
    }

    static var isCached: Bool { cache.lock.withLock { cache.snapshot != nil } }
    static var settingGeneration: UInt64 { cache.lock.withLock { cache.generation } }

    static func notifySettingChange(_ area: [UInt16]?) {
        guard let area, isLocaleSettingChangeArea(String(decoding: area, as: UTF16.self)) else { return }
        cache.lock.withLock { cache.generation &+= 1 }
    }

    /// Whether a Win32 `WM_SETTINGCHANGE` area string announces a locale/language change.
    public static func isLocaleSettingChangeArea(_ area: String?) -> Bool {
        guard let area else { return false }
        return area.caseInsensitiveCompare("intl") == .orderedSame
    }
}

// MARK: - System Text-Size Scale (`text_scale.rs`)

public typealias PlatformTextScale = SystemTextScale

extension SystemTextScale {
    /// Historical name used by the desktop preferences API.
    public static let `default` = defaultScale
}

// MARK: - Linux Secret Service Credentials Protocol (`credentials/secret_service.rs`)

/// Minimal seam over freedesktop Secret Service 0.2 D-Bus operations so unlock verification,
/// prompt results, cross-collection tidy-up, and secret zeroing are tested off-screen.
public protocol LinuxSecretServiceOps {
    mutating func searchItems(service: String) throws(CredentialError) -> (unlocked: [String], locked: [String])
    /// A D-Bus implementation can include the account in the search attributes.
    mutating func searchItems(service: String, account: String?) throws(CredentialError) -> (unlocked: [String], locked: [String])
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
    mutating func deleteItemOutcome(item: String) throws(CredentialError) -> LinuxSecretService.DeleteOutcome
    mutating func promptUnit(prompt: String) throws(CredentialError)
}

public extension LinuxSecretServiceOps {
    /// Keep the original prompt-only implementations source compatible.
    mutating func deleteItemOutcome(item: String) throws(CredentialError) -> LinuxSecretService.DeleteOutcome {
        .deleted(try deleteItem(item: item))
    }

    /// Filter metadata before requesting any unlock, including for older service-only backends.
    mutating func searchItems(service: String, account: String?) throws(CredentialError) -> (unlocked: [String], locked: [String]) {
        let items = try searchItems(service: service)
        guard let account else { return items }
        var unlocked: [String] = []
        var locked: [String] = []
        for path in items.unlocked where try itemAccount(item: path).utf8.elementsEqual(account.utf8) {
            unlocked.append(path)
        }
        for path in items.locked where try itemAccount(item: path).utf8.elementsEqual(account.utf8) {
            locked.append(path)
        }
        return (unlocked, locked)
    }
}

public enum LinuxSecretService {
    /// `xdg:schema` attribute for every item Rune stores.
    public static let schema = "dev.rune.Credential"
    public static let dbusDest = "org.freedesktop.secrets"
    public static let dbusServicePath = "/org/freedesktop/secrets"
    public static let dbusServiceInterface = "org.freedesktop.Secret.Service"
    public static let rpcTimeout: TimeInterval = 25.0
    public static let promptTimeout: TimeInterval = 300.0

    public enum DeleteOutcome: Sendable, Equatable {
        case deleted(String)
        case missing
        case maybeMissing(CredentialError)
    }

    /// Some GDBus daemons report UnknownMethod for an item that disappeared
    /// after SearchItems. Only a second scoped lookup can confirm that race.
    static func deletionError(_ name: String, failure: CredentialError) throws(CredentialError) -> DeleteOutcome {
        switch name {
        case "org.freedesktop.Secret.Error.NoSuchObject", "org.freedesktop.DBus.Error.UnknownObject":
            return .missing
        case "org.freedesktop.DBus.Error.UnknownMethod":
            return .maybeMissing(failure)
        default: throw failure
        }
    }

    /// Zeroes `buffer` in place to minimize secret lifetime in memory.
    public static func zeroize(_ buffer: inout [UInt8]) {
        guard !buffer.isEmpty else { return }
        buffer.withUnsafeMutableBufferPointer { raw in
            if let p = raw.baseAddress { wipeSecret(p, raw.count) }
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
        try itemsWith(ops: &ops, service: service, account: nil, unlock: unlock)
    }

    public static func itemsWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String?,
        unlock: Bool
    ) throws(CredentialError) -> [String] {
        var (unlocked, locked) = try ops.searchItems(service: service, account: account)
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
        account: String?,
        keepPath: String?
    ) throws(CredentialError) -> Bool {
        var deleted = false
        for item in try itemsWith(ops: &ops, service: service, account: account, unlock: keepPath == nil) {
            if keepPath == item { continue }
            switch try ops.deleteItemOutcome(item: item) {
            case .missing: continue
            case .maybeMissing(let error):
                let (open, locked) = try ops.searchItems(service: service, account: account)
                if open.contains(item) || locked.contains(item) { throw error }
            case .deleted(let prompt):
                if prompt != "/" { try ops.promptUnit(prompt: prompt) }
                deleted = true
            }
        }
        return deleted
    }

    public static func writeWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String,
        secret: [UInt8]
    ) throws(CredentialError) {
        try writeScopedWith(ops: &ops, service: service, account: account, secret: secret, tidyAccount: nil)
    }

    /// Replace only the unlocked duplicates of this exact account across collections.
    public static func writeAccountWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String,
        secret: [UInt8]
    ) throws(CredentialError) {
        try writeScopedWith(ops: &ops, service: service, account: account, secret: secret, tidyAccount: account)
    }

    private static func writeScopedWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String,
        secret: [UInt8],
        tidyAccount: String?
    ) throws(CredentialError) {
        let collection = try collectionWith(ops: &ops)
        let label = account.isEmpty ? service : "\(account) @ \(service)"
        var payload = secret.withUnsafeBufferPointer { Array($0) }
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
            _ = try? deleteWith(ops: &ops, service: service, account: tidyAccount, keepPath: createdPath)
        }
    }

    public static func readWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String
    ) throws(CredentialError) -> Credential? {
        try readMatchingWith(ops: &ops, service: service, account: nil)
    }

    public static func readAccountWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String
    ) throws(CredentialError) -> Credential? {
        try readMatchingWith(ops: &ops, service: service, account: account)
    }

    private static func readMatchingWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String?
    ) throws(CredentialError) -> Credential? {
        var newest: (UInt64, String)?
        for path in try itemsWith(ops: &ops, service: service, account: account, unlock: true) {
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
        let storedAccount = try ops.itemAccount(item: path)
        if let account, !storedAccount.utf8.elementsEqual(account.utf8) { return nil }
        var secret = try ops.getSecret(item: path)
        defer { zeroize(&secret) }
        return Credential(account: storedAccount, secret: secret)
    }

    @discardableResult
    public static func deleteAllWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String
    ) throws(CredentialError) -> Bool {
        try deleteWith(ops: &ops, service: service, account: nil, keepPath: nil)
    }

    @discardableResult
    public static func deleteAccountWith<O: LinuxSecretServiceOps>(
        ops: inout O,
        service: String,
        account: String
    ) throws(CredentialError) -> Bool {
        try deleteWith(ops: &ops, service: service, account: account, keepPath: nil)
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
        case bound(session: H, committed: [PortalShortcut], active: [ShortcutId] = [])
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
        case deactivated(session: H, portalId: String)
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
        case deactivate(id: ShortcutId)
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
                    let bound = Set(outcome.boundPortalIds.map(TextUTF8Key.init))
                    for batch in batches {
                        var results: [Result<Void, ShortcutError>] = []
                        results.reserveCapacity(batch.entries.count)
                        for entry in batch.entries {
                            switch entry {
                            case .success(let shortcut) where bound.contains(TextUTF8Key(shortcut.portalId)):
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
            if case .bound(let current, let committed, var active) = state,
               current == session,
               let item = committed.first(where: { $0.portalId.utf8.elementsEqual(portalId.utf8) }) {
                if !active.contains(item.id) { active.append(item.id) }
                state = .bound(session: current, committed: committed, active: active)
                effects.push(.activate(id: item.id, token: token))
            }

        case let .deactivated(session, portalId):
            if case .bound(let current, let committed, var active) = state,
               current == session,
               let item = committed.first(where: { $0.portalId.utf8.elementsEqual(portalId.utf8) }) {
                active.removeAll { $0 == item.id }
                state = .bound(session: current, committed: committed, active: active)
                effects.push(.deactivate(id: item.id))
            }

        case let .sessionClosed(session):
            if case .bound(let current, let committed, let active) = state, current == session {
                for id in active { effects.push(.deactivate(id: id)) }
                state = .idle(committed: committed)
            }

        case .shutdown:
            let prev = state
            state = .closed
            switch prev {
            case .idle, .closed:
                break
            case .bound(let session, _, _):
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
        case .idle(let c), .bound(_, let c, _): committed = c
        default: return queued
        }
        var seenIds = Set(committed.map(\.id))
        var seenPortalIds = Set(committed.map { TextUTF8Key($0.portalId) })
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
                } else if !seenIds.insert(item.id).inserted || !seenPortalIds.insert(TextUTF8Key(item.portalId)).inserted {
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
        case .bound(let s, let c, _):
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
        case .idle(let c), .bound(_, let c, _): committed = c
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
        case .bound(let session, let prevCommitted, _):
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
