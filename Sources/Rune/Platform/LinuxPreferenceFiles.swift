import Foundation
#if os(Linux)
import Dispatch
#endif

#if os(Linux)
/// Performs the first desktop read on a worker. A reader that arrives
/// during an in-flight load sees the default without blocking the host.
final class DesktopPreferenceRead<Value: Sendable & Equatable>: @unchecked Sendable {
    private let condition = NSCondition()
    private let initial: Value
    private var loading = false
    private var answer: Value?
    private var late: [@Sendable () -> Void] = []
    private var publishedLate = false

    init(initial: Value) { self.initial = initial }

    var lateChanged: Bool { condition.withLock { publishedLate } }
    var isStarted: Bool { condition.withLock { loading || answer != nil } }
    var current: Value { condition.withLock { answer ?? initial } }

    func get(wait: TimeInterval = 0.1, read: @escaping @Sendable () -> Value,
             onLate: @escaping @Sendable () -> Void) -> Value {
        if PreferencesLeftToApp.isLeft { return initial }
        condition.lock()
        defer { condition.unlock() }
        if let answer { return answer }
        if !loading {
            loading = true
            DispatchQueue.global(qos: .utility).async { [self] in
                let value = read()
                let notify: [@Sendable () -> Void] = condition.withLock {
                    answer = value
                    loading = false
                    publishedLate = !late.isEmpty && value != initial
                    let notify = publishedLate ? late : []
                    late.removeAll()
                    condition.broadcast()
                    return notify
                }
                for callback in notify { callback() }
            }
            let deadline = Date(timeIntervalSinceNow: max(0, wait))
            while loading && condition.wait(until: deadline) {}
            if let answer { return answer }
        }
        late.append(onLate)
        return initial
    }
}
#endif

/// File-based preferences used when the Settings portal has no answer.
/// KDE and GTK files are read once, never on the event-loop thread.
struct LinuxPreferenceFiles: Sendable, Equatable {
    var kde = false
    var kdeDark: Bool?
    var gtkDark: Bool?
    var animationDisabled: Bool?
    var doubleClickMS: Int64?
    var transparencyReduced: Bool?
    var cursorBlinkMS: UInt32?
    var kwinLayout: LinuxTitlebar.ButtonLayout?
    var gtkLayout: LinuxTitlebar.ButtonLayout?

    #if os(Linux)
    static let shared = DesktopPreferenceRead(initial: LinuxPreferenceFiles())
    #endif

    init() {}

    private static func first(_ section: String, key: String, in contents: String) -> String? {
        let body = contents.first == "\u{feff}" ? contents.dropFirst() : contents[...]
        var inside = false
        for raw in body.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";") else { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                inside = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces) == section
            } else if inside, let eq = line.firstIndex(of: "="),
                      line[..<eq].trimmingCharacters(in: .whitespaces) == key {
                return line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func reducedMotion(_ contents: String) -> Bool? {
        for raw in contents.split(whereSeparator: \.isNewline) {
            guard let eq = raw.firstIndex(of: "="),
                  raw[..<eq].trimmingCharacters(in: .whitespaces) == "AnimationDurationFactor",
                  let factor = Double(raw[raw.index(after: eq)...].trimmingCharacters(in: .whitespaces)) else { continue }
            return factor == 0
        }
        return nil
    }

    static func doubleClick(_ contents: String) -> Int64? {
        guard let raw = first("KDE", key: "DoubleClickInterval", in: contents), let value = Int64(raw),
              value > 0 else { return nil }
        return min(5000, max(50, value))
    }

    static func reducedTransparency(_ contents: String) -> Bool? {
        switch first("Plugins", key: "blurEnabled", in: contents)?.lowercased() {
        case "0", "false": true
        case "1", "true": false
        default: nil
        }
    }

    init(kde: Bool, kdeglobals: String?, kwinrc: String?, gtk: [String]) {
        self.kde = kde
        if let kdeglobals {
            kdeDark = LinuxColorScheme.parseKdeGlobalsDark(kdeglobals)
            doubleClickMS = Self.doubleClick(kdeglobals)
            cursorBlinkMS = CaretBlink.parseKdeGlobalsCursorBlinkMs(kdeglobals)
            if kde { animationDisabled = Self.reducedMotion(kdeglobals) }
        }
        if let kwinrc {
            kwinLayout = LinuxTitlebar.parseKwinrcButtonLayout(kwinrc)
            if kde { transparencyReduced = Self.reducedTransparency(kwinrc) }
        }
        for text in gtk {
            if gtkLayout == nil { gtkLayout = LinuxTitlebar.parseGTKSettingsIniButtonLayout(text) }
            if gtkDark == nil { gtkDark = LinuxColorScheme.parseGtkSettingsIniDark(text) }
        }
    }

    #if os(Linux)
    static func load(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        guard !PreferencesLeftToApp.isLeft else { return Self() }
        let dir: String
        if let path = env["XDG_CONFIG_HOME"], !path.isEmpty { dir = path }
        else if let home = env["HOME"], !home.isEmpty { dir = home + "/.config" }
        else { return Self() }
        func read(_ name: String) -> String? {
            guard let data = try? ImageCache.readRegularFile(dir + "/" + name, maxBytes: 1 << 20) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        let kde = env["XDG_CURRENT_DESKTOP"]?.split(separator: ":").contains { $0.lowercased() == "kde" } == true
        return Self(kde: kde, kdeglobals: read("kdeglobals"), kwinrc: read("kwinrc"),
                    gtk: ["gtk-4.0/settings.ini", "gtk-3.0/settings.ini"].compactMap(read))
    }
    #endif
}
