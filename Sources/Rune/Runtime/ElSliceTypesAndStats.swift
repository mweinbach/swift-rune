import Foundation

/// Per-frame runtime counters (`rune::runtime::FrameStats`).
public struct FrameStats: Sendable, Equatable {
    /// View commits run since the runtime started (always equals `rebuilds + relayouts + remounts`).
    public var commits: UInt64
    /// Commits that ran the app's `view` function, including any relayout or remount that fell
    /// back to a full rebuild (`FrameStats::rebuilds`, upstream 8a40d5952).
    public var rebuilds: UInt64 = 0
    /// Commits that reused the last tree and only re-ran layout, e.g. a window resize with
    /// unchanged state (`FrameStats::relayouts`).
    public var relayouts: UInt64 = 0
    /// Commits that reused the last tree and only remounted entering `virtualRows` /
    /// `virtualItems` windows without running `view` (`FrameStats::remounts`).
    public var remounts: UInt64 = 0
    public var layoutNodes: Int
    public var glyphs: Int
    public var shaped: UInt32

    public init(
        commits: UInt64 = 0,
        layoutNodes: Int = 0,
        glyphs: Int = 0,
        shaped: UInt32 = 0
    ) {
        self.commits = commits
        self.layoutNodes = layoutNodes
        self.glyphs = glyphs
        self.shaped = shaped
    }

    public init(
        commits: UInt64,
        rebuilds: UInt64,
        relayouts: UInt64,
        remounts: UInt64,
        layoutNodes: Int = 0,
        glyphs: Int = 0,
        shaped: UInt32 = 0
    ) {
        self.init(commits: commits, layoutNodes: layoutNodes, glyphs: glyphs, shaped: shaped)
        self.rebuilds = rebuilds
        self.relayouts = relayouts
        self.remounts = remounts
    }
}

extension AnimSource {
    /// Human-readable labels aligned by bit index (`AnimSource::NAMES`).
    public static let NAMES: [String] = [
        "tracks",
        "growth",
        "scroll",
        "reveal",
        "loop",
        "scale-settle",
        "video",
        "text-flight",
        "live",
        "virtual-fill",
        "text-fill",
    ]
}

internal enum FrameStatsSidecar {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var counters: [ObjectIdentifier: (glyphs: Int, shaped: UInt32)] = [:]
    }

    private static let storage = Storage()

    static func set<State>(_ runtime: Runtime<State>, glyphs: Int, shaped: UInt32) {
        storage.lock.lock()
        storage.counters[ObjectIdentifier(runtime)] = (glyphs, shaped)
        storage.lock.unlock()
    }

    static func get<State>(_ runtime: Runtime<State>) -> (glyphs: Int, shaped: UInt32) {
        storage.lock.lock()
        let out = storage.counters[ObjectIdentifier(runtime)] ?? (0, 0)
        storage.lock.unlock()
        return out
    }

    static func remove<State>(_ runtime: Runtime<State>) {
        storage.lock.lock()
        storage.counters.removeValue(forKey: ObjectIdentifier(runtime))
        storage.lock.unlock()
    }
}

extension Runtime {
    /// Per-frame statistics (`Runtime::stats`).
    public var stats: FrameStats {
        let counts = FrameStatsSidecar.get(self)
        return FrameStats(
            commits: commitCount,
            rebuilds: virtualRemountDiagnostics.rebuilds,
            relayouts: virtualRemountDiagnostics.relayouts,
            remounts: virtualRemountDiagnostics.remounts,
            layoutNodes: flatNodes.count,
            glyphs: counts.glyphs,
            shaped: counts.shaped
        )
    }

    /// Takes and consumes the pending clipboard copy request once (`Runtime::copy_request.take()`).
    @discardableResult
    public func takeCopyRequest() -> String? {
        let out = copyRequest
        copyRequest = nil
        return out
    }

    internal func recordCopy(_ content: ClipboardContent, rich: RichClipboardPayload? = nil) {
        clipboard = content
        richClipboard = rich ?? RichClipboardPayload(content: content)
        clipboardRouting.copies.pendingConcealed = nil
        if boundClipboard != nil {
            writeCopyToBoundClipboard(text: content.text, rich: richClipboard)
            copyRequest = nil
        } else {
            copyRequest = content.text
        }
        recordOwnPills(content)
    }
}
