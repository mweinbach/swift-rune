import Foundation

/// Severity increases with the amount of memory the host needs back.
enum MemoryPressure: Int, Comparable, Sendable {
    case normal, warning, critical

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    static func macOS(flags: UInt) -> Self? {
        if flags & 4 != 0 { return .critical }
        if flags & 2 != 0 { return .warning }
        return flags & 1 != 0 ? .normal : nil
    }

    /// Linux PSI averages are percentages of wall time stalled on memory.
    static func psi(_ text: String) -> Self? {
        var some: Float?
        var full: Float?
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let token = fields.dropFirst().first(where: { $0.hasPrefix("avg10=") }),
                  let value = Float(token.dropFirst(6)), value.isFinite, value >= 0 else { continue }
            if fields.first == "some" { some = value }
            if fields.first == "full" { full = value }
        }
        guard some != nil || full != nil else { return nil }
        if (full ?? 0) >= 10 || (some ?? 0) >= 40 { return .critical }
        if (full ?? 0) >= 2 || (some ?? 0) >= 10 { return .warning }
        return .normal
    }

    private static func classify(available: UInt64, total: UInt64) -> Self? {
        guard total != 0 else { return nil }
        // Compare strict percentage thresholds without overflowing or rounding.
        let free = UInt128(available) * 100
        if free < UInt128(total) * 5 { return .critical }
        if free < UInt128(total) * 10 { return .warning }
        return .normal
    }

    static func meminfo(_ text: String) -> Self? {
        var total: UInt64?
        var free: UInt64?
        for line in text.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":"),
                  let token = line[colon...].dropFirst().split(whereSeparator: \.isWhitespace).first,
                  let value = UInt64(token) else { continue }
            switch line[..<colon] {
            case "MemTotal": total = value
            case "MemAvailable": free = value
            default: continue
            }
            if let total, let free { return classify(available: min(free, total), total: total) }
        }
        return nil
    }

    static func cgroupPath(_ text: String) -> String? {
        for line in text.split(separator: "\n") where line.hasPrefix("0::") {
            let path = line.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
            if path.hasPrefix("/"), !path.split(separator: "/").contains("..") { return path }
        }
        return nil
    }

    static func cgroup(current: String, limit: String) -> Self? {
        guard let used = UInt64(current.trimmingCharacters(in: .whitespacesAndNewlines)),
              let maxBytes = UInt64(limit.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return classify(available: maxBytes - min(used, maxBytes), total: maxBytes)
    }
}

/// Warn once on entry and again at a new peak. A short dip below the
/// threshold does not reset a polling session or its warning cooldown.
struct MemoryPressureGate {
    let cooldown: Double
    let recoveryHold: Double
    private(set) var level = MemoryPressure.normal
    private var peak = MemoryPressure.normal
    private var normalSince: Double?
    private var lastWarning: Double?

    init(cooldown: Double = 10, recoveryHold: Double = 5) {
        self.cooldown = cooldown
        self.recoveryHold = recoveryHold
    }

    var lowMemory: Bool { level != .normal }

    mutating func observe(_ sample: MemoryPressure, at now: Double) -> Bool {
        if sample == .normal {
            guard lowMemory else { return false }
            let start = normalSince ?? now
            normalSince = start
            if max(0, now - start) >= recoveryHold {
                level = .normal
                peak = .normal
                normalSince = nil
            }
            return false
        }
        normalSince = nil
        let elevated = lowMemory && sample > peak
        let ready = lastWarning.map { max(0, now - $0) >= cooldown } ?? true
        let fire = (!lowMemory && ready) || elevated
        peak = max(peak, sample)
        level = sample
        if fire { lastWarning = now }
        return fire
    }
}
