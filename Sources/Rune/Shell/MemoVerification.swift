import Foundation

/// Controls debug sampling of memo hits. A sampled hit invokes its builder again in
/// an isolated scope. The cached tree remains the one used for the frame.
public enum MemoVerifyMode: Sendable, Equatable {
    case off
    case warn(every: UInt32)
    case strict(every: UInt32)

    public static let OFF = Self.off
    public static let WARN = Self.warn(every: 1)
    public static let STRICT = Self.strict(every: 1)

    public static func warnEvery(_ n: UInt32) -> Self { .warn(every: max(1, n)) }
    public static func strictEvery(_ n: UInt32) -> Self { .strict(every: max(1, n)) }

    static func parse(_ raw: String) -> Self {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "", "0", "off", "false": return .off
        case "1", "warn", "true", "yes": return .WARN
        case "panic", "strict": return .STRICT
        default: break
        }
        let pair = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if pair.count == 2, let n = UInt32(pair[1].trimmingCharacters(in: .whitespacesAndNewlines)) {
            switch pair[0].trimmingCharacters(in: .whitespacesAndNewlines) {
            case "strict", "panic": return n == 0 ? .off : .strictEvery(n)
            case "warn": return n == 0 ? .off : .warnEvery(n)
            default: break
            }
        }
        if let n = UInt32(value) { return n == 0 ? .off : .warnEvery(n) }
        return .WARN
    }
}

/// Override the debug environment on this UI thread. Runtime-specific settings take precedence.
public func setVerifyMode(_ mode: MemoVerifyMode) {
    #if DEBUG
    MemoThreadVerification.current.override = mode
    #endif
}

public func clearVerifyMode() {
    #if DEBUG
    MemoThreadVerification.current.override = nil
    #endif
}

public func verifyMode() -> MemoVerifyMode {
    #if DEBUG
    MemoThreadVerification.current.mode
    #else
    .off
    #endif
}

public func staleMemoReuses() -> [String] {
    #if DEBUG
    MemoThreadVerification.current.warnings
    #else
    []
    #endif
}

public func clearStaleMemoReuses() {
    #if DEBUG
    MemoThreadVerification.current.warnings.removeAll()
    #endif
}

extension Runtime {
    /// Overrides memo sampling for this runtime only. In release builds this is a no-op.
    public func verifyMemos(_ mode: MemoVerifyMode) {
        #if DEBUG
        memo.verification.setMode(mode)
        #endif
    }

    public func staleMemoReuses() -> [String] {
        #if DEBUG
        memo.verification.warnings
        #else
        []
        #endif
    }

    public func clearStaleMemoReuses() {
        #if DEBUG
        memo.verification.clear()
        #endif
    }
}

#if DEBUG
final class MemoThreadVerification: NSObject {
    static let environment: MemoVerifyMode = {
        #if os(WASI)
        return .off
        #else
        let env = ProcessInfo.processInfo.environment
        return (env["RUNE_VERIFY_MEMO"] ?? env["RUNE_MEMO_AUDIT"]).map(MemoVerifyMode.parse) ?? .off
        #endif
    }()

    static var current: MemoThreadVerification {
        let dictionary = Thread.current.threadDictionary
        let key = "rune.memo.verification"
        if let entry = dictionary[key] as? MemoThreadVerification { return entry }
        let entry = MemoThreadVerification()
        dictionary[key] = entry
        return entry
    }

    var override: MemoVerifyMode?
    var mode: MemoVerifyMode { override ?? Self.environment }
    var warnings: [String] = []
}

final class MemoVerification {
    private let lock = NSLock()
    private var mode: MemoVerifyMode?
    private var hits: UInt64 = 0
    private var messages: [String] = []

    var warnings: [String] { lock.withLock { messages } }
    func clear() { lock.withLock { messages.removeAll() } }
    func setMode(_ mode: MemoVerifyMode) { lock.withLock { self.mode = mode } }

    private func sample(default fallback: MemoVerifyMode) -> Bool? {
        lock.withLock {
            let strict: Bool
            let n: UInt32
            switch mode ?? fallback {
            case .off: return nil
            case .warn(let cadence): n = cadence; strict = false
            case .strict(let cadence): n = cadence; strict = true
            }
            defer { hits &+= 1 }
            return hits % UInt64(max(1, n)) == 0 ? strict : nil
        }
    }

    /// Keep nested memos, geometry reads, tracked reads and cached-slot numbering entirely
    /// out of the real pass. In particular a nested hit must also rebuild from scratch.
    func verify<State>(_ reused: El<State>, id: String, scope: MemoBuildScope, build: () -> El<State>) {
        guard let strict = sample(default: scope.threadVerification.mode) else { return }
        let scratch = MemoBuildScope(cache: scope.cache, envHash: scope.envHash,
                                     geometry: scope.geometry, pass: scope.pass)
        scratch.isVerificationDryRun = true
        scratch.prefixStack = scope.prefixStack + [id]
        scratch.readFrames = [MemoReadSet()]
        scratch.nestedFrames = [[]]
        let tracked = TrackedRecorder.pause()
        let fresh = MemoScope.$current.withValue(scratch, operation: build)
        TrackedRecorder.resume(tracked)
        guard let diff = MemoDifference.first(reused, fresh, state: scope.verificationState as? State) else { return }

        let prefix = "rune: stale memo \(String(reflecting: id)) reused at \(diff.path) (\(diff.kind)"
        let detail = diff.detail.map { ": " + $0 } ?? ""
        let message = "\(prefix)\(detail)). The version matched but the rebuilt subtree differed. Include every input read by the builder in its version."
        let isNew = lock.withLock {
            if messages.contains(where: { $0.hasPrefix(prefix) }) { return false }
            messages.append(message)
            return true
        }
        let local = scope.threadVerification
        if !local.warnings.contains(where: { $0.hasPrefix(prefix) }) { local.warnings.append(message) }
        if strict { preconditionFailure(message) }
        if isNew {
            #if os(WASI)
            print(message)
            #else
            FileHandle.standardError.write(Data((message + "\n").utf8))
            #endif
        }
    }
}
#endif
