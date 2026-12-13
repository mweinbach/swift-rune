// crates/rune/src/runtime/cx/shader_status.rs

/// Compilation status in the current window's renderer. A never-requested
/// shader and a shader waiting on a new device both report `.pending`.
public enum ShaderStatus: UInt8, Sendable, Equatable, Hashable, Codable {
    case pending = 0, ready, failed

    public var isPending: Bool { self == .pending }
    public var isReady: Bool { self == .ready }
    public var isFailed: Bool { self == .failed }
}

/// Owned by one runtime and shared with its view contexts. Each shader has
/// its own memo cell, so changing one shader cannot invalidate a sibling.
final class ShaderStatusStore {
    private var settled: [UInt64: ShaderStatus] = [:]
    private var signals: [(hash: UInt64, dependency: ViewReadDependency)] = []
    private var observed: [UInt64] = []
    private var measuredAt: UInt64?

    func get(_ hash: UInt64) -> ShaderStatus { settled[hash] ?? .pending }

    func read(_ hash: UInt64) -> ShaderStatus {
        if let signal = signals.first(where: { $0.hash == hash }) {
            signal.dependency.record()
        } else {
            let signal = ViewReadDependency()
            signals.append((hash, signal))
            signal.record()
        }
        measuredAt = nil
        return get(hash)
    }

    func watchList(in cache: MemoCache, at commit: UInt64) -> [UInt64] {
        guard !signals.isEmpty, measuredAt != commit else { return observed }
        observed.removeAll(keepingCapacity: true)
        signals.removeAll { !$0.dependency.observed(in: cache) }
        for signal in signals { observed.append(signal.hash) }
        measuredAt = commit
        return observed
    }

    /// Reports whether the change invalidated an active top-level, memo,
    /// or region dependency. Out-of-view replies still update the store.
    func set(_ hash: UInt64, status: ShaderStatus, in cache: MemoCache) -> Bool {
        guard status != get(hash) else { return false }
        if status.isPending { settled.removeValue(forKey: hash) }
        else { settled[hash] = status }
        return signals.first(where: { $0.hash == hash })?.dependency.changed(in: cache) ?? false
    }

    func clear(in cache: MemoCache) -> Bool {
        guard !settled.isEmpty else { return false }
        var changed = false
        for (hash, dependency) in signals where settled[hash] != nil {
            if dependency.changed(in: cache) { changed = true }
        }
        settled.removeAll(keepingCapacity: true)
        return changed
    }
}

extension Cx {
    /// Watch a shader by content, including its entry point and source language.
    public func shaderStatus(_ spec: ShaderSpec) -> ShaderStatus {
        envState.shaderStatuses?.read(spec.contentHash) ?? .pending
    }

    public func isShaderReady(_ spec: ShaderSpec) -> Bool { shaderStatus(spec).isReady }
}

extension Runtime {
    /// Inspect the last known state without adding a view dependency.
    public func shaderStatus(_ spec: ShaderSpec) -> ShaderStatus {
        shaderStatuses.get(spec.contentHash)
    }

    public func isShaderReady(_ spec: ShaderSpec) -> Bool { shaderStatus(spec).isReady }

    /// Deliver a host completion. Changes to shaders that the current view
    /// does not read are visible to future views without waking this one.
    public func setShaderStatus(_ spec: ShaderSpec, _ status: ShaderStatus) {
        if syncShaderStatusesFrom({ _, report in report(spec.contentHash, status) }) { waker.wake() }
    }

    /// Renderers can report any number of completions during a single turn.
    /// A renderer already on the draw path owns scheduling the next frame.
    @discardableResult
    func syncShaderStatusesFrom(_ sync: ([UInt64], (UInt64, ShaderStatus) -> Void) -> Void) -> Bool {
        let reads = shaderStatuses.watchList(in: memo, at: commitCount)
        var changed = false
        sync(reads) { hash, status in
            if self.shaderStatuses.set(hash, status: status, in: self.memo) { changed = true }
        }
        if changed { markNeedsCommit() }
        return changed
    }

    func clearShaderStatuses() {
        _ = shaderStatuses.clear(in: memo)
    }

    @discardableResult
    func resetShaderStatuses() -> Bool {
        guard shaderStatuses.clear(in: memo) else { return false }
        markNeedsCommit()
        return true
    }
}
