import Foundation

/// The Unity LauncherEntry wire format has one numeric progress channel and a separate urgency bit.
internal struct LauncherEntryState: Sendable, Equatable {
    var count: Int64
    var progress: TaskbarProgress
    var urgent: Bool

    static let empty = LauncherEntryState(TaskbarState())

    init(_ taskbar: TaskbarState) {
        count = Int64(taskbar.count)
        progress = taskbar.progress
        urgent = progress == .error
    }

    init(count: Int64, rank: UInt8, urgent: Bool) {
        self.count = max(count, 0)
        switch rank {
        case 0: progress = .none
        case 1: progress = .busy
        case 2: progress = .paused
        default: progress = .error
        }
        self.urgent = urgent || progress == .error
    }

    var rank: UInt8 {
        switch progress {
        case .none: 0
        case .busy: 1
        case .paused: 2
        case .error: 3
        }
    }

    var isEmpty: Bool { count <= 0 && progress == .none && !urgent }

    func merged(_ other: Self) -> Self {
        let (sum, overflow) = max(0, count).addingReportingOverflow(max(0, other.count))
        return Self(count: overflow ? .max : sum, rank: max(rank, other.rank), urgent: urgent || other.urgent)
    }

    var progressFields: (value: Double, visible: Bool) {
        switch progress {
        case .none: (0, false)
        case .busy: (0, true)
        case .paused, .error: (1, true)
        }
    }
}

internal struct LauncherIdentity: Sendable, Hashable {
    let desktopID: String
    private let component: String

    init?(_ raw: String) {
        guard let id = Self.normalize(raw) else { return nil }
        desktopID = id
        let hash = id.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
        let suffix = String(hash, radix: 16)
        component = "e" + String(repeating: "0", count: 16 - suffix.count) + suffix
    }

    var uri: String { "application://" + desktopID + ".desktop" }
    var launcherPath: String { "/com/canonical/unity/launcherentry/" + component }
    var name: String { "dev.rune.TaskbarBadge." + component }
    var peerPath: String { "/dev/rune/TaskbarBadge/" + component }

    /// Window and process identities are bare IDs. A final .desktop component may be part of a DNS name.
    static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return validate(trim(raw))
    }

    /// Only an explicit file override accepts a .desktop extension. Remove it once,
    /// before checking for whitespace left inside the filename.
    static func normalizeOverride(_ raw: String) -> String? {
        var id = trim(raw)
        if id.hasSuffix(".desktop") { id.removeLast(8) }
        return validate(id)
    }

    private static func trim(_ raw: String) -> String {
        var span = raw.unicodeScalars[...]
        while span.first?.properties.isWhitespace == true { span.removeFirst() }
        while span.last?.properties.isWhitespace == true { span.removeLast() }
        return String(span)
    }

    private static func validate(_ id: String) -> String? {
        guard !id.isEmpty, id.utf8.first != 46 else { return nil }
        var dot = false
        for scalar in id.unicodeScalars {
            if scalar == "/" || scalar == "\\" || (scalar == "." && dot)
                || scalar.properties.generalCategory == .control || scalar.properties.isWhitespace {
                return nil
            }
            dot = scalar == "."
        }
        return id
    }

}

internal struct LauncherUpdate: Sendable, Equatable {
    let desktopID: String
    let state: LauncherEntryState
}

/// Combines windows before publishing. Keep contributions even when their desktop file ID
/// has not been configured yet, so setting it after startup publishes a complete snapshot.
internal struct LauncherWindows {
    private struct Window {
        var appID: String?
        var state: LauncherEntryState = .empty
        var desktopID: String?
    }

    private var windows: [UInt64: Window] = [:]
    private var desktopOverride: String?
    private var last: [String: LauncherEntryState] = [:]

    mutating func register(_ id: UInt64, appID: String, process: String?) -> [LauncherUpdate] {
        let next = LauncherIdentity.normalize(appID)
        var record = windows[id] ?? Window()
        guard record.appID != next else { return [] }
        record.appID = next
        return replace(id, record, process: process)
    }

    mutating func set(_ id: UInt64, state: TaskbarState, process: String?) -> [LauncherUpdate] {
        var record = windows[id] ?? Window()
        record.state = LauncherEntryState(state)
        guard !record.state.isEmpty || windows[id] != nil else { return [] }
        return replace(id, record, process: process)
    }

    mutating func setDesktopID(_ id: String, process: String?) -> [LauncherUpdate] {
        let next = LauncherIdentity.normalizeOverride(id)
        guard next != desktopOverride else { return [] }
        desktopOverride = next
        let fallback = next ?? LauncherIdentity.normalize(process)
        var dirty: Set<String> = []
        for (key, record) in windows where record.appID == nil && record.desktopID != fallback {
            if let old = record.desktopID { dirty.insert(old) }
            windows[key]?.desktopID = fallback
            if let fallback { dirty.insert(fallback) }
        }
        return recompute(dirty, process: process)
    }

    mutating func remove(_ id: UInt64, process: String?) -> [LauncherUpdate] {
        guard let old = windows.removeValue(forKey: id)?.desktopID else { return [] }
        return recompute([old], process: process)
    }

    private mutating func replace(_ id: UInt64, _ record: Window, process: String?) -> [LauncherUpdate] {
        let previous = windows[id]
        var record = record
        record.desktopID = record.appID ?? desktopOverride ?? LauncherIdentity.normalize(process)
        windows[id] = record
        guard previous?.state != record.state || previous?.desktopID != record.desktopID else { return [] }
        return recompute(Set([previous?.desktopID, record.desktopID].compactMap { $0 }), process: process)
    }

    private mutating func recompute(_ dirty: Set<String>, process: String?) -> [LauncherUpdate] {
        let fallback = desktopOverride ?? LauncherIdentity.normalize(process)
        var updates: [LauncherUpdate] = []
        for id in dirty.sorted() {
            var combined: LauncherEntryState = .empty
            for record in windows.values where (record.desktopID ?? record.appID ?? fallback) == id {
                combined = combined.merged(record.state)
            }
            guard (last[id] ?? .empty) != combined else { continue }
            last[id] = combined.isEmpty ? nil : combined
            updates.append(LauncherUpdate(desktopID: id, state: combined))
        }
        return updates
    }
}
