import Foundation
import RuneMotion

// MARK: - Live-Edit Hot State Inspection & Snapshotting (`src/runtime/hot_state.rs`)

/// Portable UI state snapshot captured across hot reloads or quiet process respawns.
/// Captures both exact element paths and authored `.key(...)` fallbacks so scroll offsets
/// and focus survive parent wrapper insertions during live design edits.
public struct RuntimeUISnapshot: Codable, Sendable, Equatable {
    public struct Point2D: Codable, Sendable, Equatable {
        public var x: Float
        public var y: Float
        public init(_ v: Vec2) { self.x = v.x; self.y = v.y }
        public init(x: Float, y: Float) { self.x = x; self.y = y }
        public var vec2: Vec2 { Vec2(x, y) }
    }

    public var version: Int
    public var scrollOffsetsByPath: [String: Point2D]
    public var scrollOffsetsByKey: [String: Point2D]
    public var pinnedToBottomPaths: [String]
    public var pinnedToBottomKeys: [String]
    public var focusedPath: String?
    public var focusedKey: String?
    public var focusVisible: Bool
    public var zoom: Float
    public var timeScale: Float
    public var systemDark: Bool

    public init(
        version: Int = 1,
        scrollOffsetsByPath: [String: Point2D] = [:],
        scrollOffsetsByKey: [String: Point2D] = [:],
        pinnedToBottomPaths: [String] = [],
        pinnedToBottomKeys: [String] = [],
        focusedPath: String? = nil,
        focusedKey: String? = nil,
        focusVisible: Bool = false,
        zoom: Float = 1.0,
        timeScale: Float = 1.0,
        systemDark: Bool = true
    ) {
        self.version = version
        self.scrollOffsetsByPath = scrollOffsetsByPath
        self.scrollOffsetsByKey = scrollOffsetsByKey
        self.pinnedToBottomPaths = pinnedToBottomPaths
        self.pinnedToBottomKeys = pinnedToBottomKeys
        self.focusedPath = focusedPath
        self.focusedKey = focusedKey
        self.focusVisible = focusVisible
        self.zoom = zoom
        self.timeScale = timeScale
        self.systemDark = systemDark
    }
}

/// Optional codec enabling `App` / `Runtime` state persistence across hot reloads and quiet respawns.
public struct HotStateCodec<State>: @unchecked Sendable {
    public let encode: (State) throws -> Data
    public let decode: (Data, inout State) throws -> Void

    public init(
        encode: @escaping (State) throws -> Data,
        decode: @escaping (Data, inout State) throws -> Void
    ) {
        self.encode = encode
        self.decode = decode
    }

    public static func codable() -> HotStateCodec<State> where State: Codable {
        HotStateCodec(
            encode: { state in
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys]
                return try enc.encode(state)
            },
            decode: { data, state in
                state = try JSONDecoder().decode(State.self, from: data)
            }
        )
    }
}

extension Runtime {
    /// Returns active scrolled node paths paired with their current vertical scroll offset (`Runtime::hot_scrolls`).
    public func hotScrolls() -> [(path: String, offset: Double)] {
        var out: [(path: String, offset: Double)] = []
        for node in flatNodes {
            if let offset = scrollOffsets[node.path] {
                out.append((node.path, Double(offset.y)))
            }
        }
        return out
    }

    /// Returns paths, current frame edges, and velocities for nodes whose frame track is animating (`Runtime::hot_motion`).
    public func hotMotion() -> [(path: String, edges: [Float], velocity: [Float])] {
        let store = scene.store
        var out: [(path: String, edges: [Float], velocity: [Float])] = []
        for node in flatNodes {
            guard store.isAnimating(node.nodeId, Props.FRAME),
                  let rect = store.sample(node.nodeId, Props.FRAME),
                  let vel = store.sampleVelocity(node.nodeId, Props.FRAME) else {
                continue
            }
            out.append((
                node.path,
                [rect.left, rect.top, rect.right, rect.bottom],
                [vel.left, vel.top, vel.right, vel.bottom]
            ))
        }
        return out
    }

    /// Captures scroll offsets (by exact path and authored key fallback), focus, zoom,
    /// time scale, and appearance for restoration across reloads or respawns.
    public func captureUISnapshot() -> RuntimeUISnapshot {
        var byPath: [String: RuntimeUISnapshot.Point2D] = [:]
        var byKey: [String: RuntimeUISnapshot.Point2D] = [:]
        var pinnedKeys: [String] = []

        for (path, offset) in scrollOffsets {
            byPath[path] = RuntimeUISnapshot.Point2D(offset)
        }
        for node in flatNodes {
            if let key = node.key, !key.isEmpty {
                if let offset = scrollOffsets[node.path] {
                    byKey[key] = RuntimeUISnapshot.Point2D(offset)
                }
                if wasPinnedToBottom.contains(node.path) {
                    pinnedKeys.append(key)
                }
            }
        }

        return RuntimeUISnapshot(
            scrollOffsetsByPath: byPath,
            scrollOffsetsByKey: byKey,
            pinnedToBottomPaths: Array(wasPinnedToBottom).sorted(),
            pinnedToBottomKeys: Array(Set(pinnedKeys)).sorted(),
            focusedPath: focusedPath,
            focusedKey: focusedKey,
            focusVisible: focusVisible,
            zoom: cxSettings.zoomState.k,
            timeScale: cxSettings.viewTimeScale,
            systemDark: systemDark
        )
    }

    /// Restores retained UI state from a `RuntimeUISnapshot`. Matches exact paths first,
    /// falling back to authored `.key(...)` matches if a scroll container was reparented.
    public func restoreUISnapshot(_ snapshot: RuntimeUISnapshot, at now: Double? = nil) {
        let t = now ?? currentTime
        systemDark = snapshot.systemDark
        cxSettings.setTimeScale(snapshot.timeScale, at: t)

        // Restore exact paths first.
        for (path, pt) in snapshot.scrollOffsetsByPath {
            scrollOffsets[path] = pt.vec2
        }
        wasPinnedToBottom.formUnion(snapshot.pinnedToBottomPaths)

        // Key-based fallback for reparented scroll containers present in the current tree.
        if !snapshot.scrollOffsetsByKey.isEmpty || !snapshot.pinnedToBottomKeys.isEmpty {
            let pinnedKeySet = Set(snapshot.pinnedToBottomKeys)
            for node in flatNodes {
                guard let key = node.key, !key.isEmpty else { continue }
                if snapshot.scrollOffsetsByPath[node.path] == nil,
                   let pt = snapshot.scrollOffsetsByKey[key] {
                    scrollOffsets[node.path] = pt.vec2
                }
                if pinnedKeySet.contains(key) {
                    wasPinnedToBottom.insert(node.path)
                }
            }
        }

        if let fk = snapshot.focusedKey {
            pendingTxFocusScope = nil
            pendingTxFocusKey = fk
            focusedKey = fk
            focusVisible = snapshot.focusVisible
        } else if let fp = snapshot.focusedPath {
            focusedPath = fp
            focusVisible = snapshot.focusVisible
        }

        pendingSettle = .keepScroll
        dirtyCommit(at: t, external: true, why: CommitWhy.dirty)
        waker.wake()
    }

    /// Encodes `self.state` using `hotStateCodec` if installed.
    public func snapshotStateData() throws -> Data? {
        guard let codec = hotStateCodec else { return nil }
        return try codec.encode(state)
    }

    /// Decodes `data` into `self.state` using `hotStateCodec` if installed.
    @discardableResult
    public func restoreStateData(_ data: Data, at now: Double? = nil) throws -> Bool {
        guard let codec = hotStateCodec else { return false }
        try codec.decode(data, &state)
        let t = now ?? currentTime
        cachedResizeBuild = nil
        stateUnchangedSinceBuild = false
        dirtyCommit(at: t, external: true, why: CommitWhy.dirty)
        waker.wake()
        return true
    }
}

/// Structured error returned by `HotSnapshotIO` when dev-tool writes fail.
public struct HotIOError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
    public init(_ message: String) { self.message = message }
}

/// Dev-tool I/O helpers for `--hot` parking and atomic snapshot publishing
/// (`src/hot.rs::atomic_write` & `publish_snapshot`, commit `8705dbea5`).
/// Failed writes return an error description instead of trapping so a live session keeps running.
public enum HotSnapshotIO {
    /// Writes `data` to `path` by atomic replacement.
    public static func atomicWrite(path: String, data: Data) -> Result<Void, HotIOError> {
        #if os(WASI)
        return .failure(HotIOError("\(path): filesystem writes unsupported on WASI"))
        #else
        let destURL = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: destURL.path, isDirectory: &isDir), isDir.boolValue {
            return .failure(HotIOError("\(path): is a directory"))
        }
        let parent = destURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            // Foundation writes a unique sibling and performs a replacement
            // rename. Existing readers keep seeing the last complete file.
            try data.write(to: destURL, options: .atomic)
            return .success(())
        } catch {
            return .failure(HotIOError("\(path): \(error.localizedDescription)"))
        }
        #endif
    }

    /// Publishes one hot snapshot's PNG and sibling JSON tree through temporary files so readers
    /// never see half-written artifacts. Returns an error string instead of crashing on I/O failure.
    public static func publishSnapshot(
        pngPath: String,
        frame: Frame,
        treeJSON: Data
    ) -> Result<Void, HotIOError> {
        #if os(WASI)
        return .failure(HotIOError("\(pngPath): filesystem writes unsupported on WASI"))
        #else
        let pngURL = URL(fileURLWithPath: pngPath)
        let jsonPath = pngURL.deletingPathExtension().appendingPathExtension("json").path
        guard pngURL.standardizedFileURL.path != URL(fileURLWithPath: jsonPath).standardizedFileURL.path else {
            return .failure(HotIOError("Snapshot and metadata must use different paths"))
        }
        do {
            let data = try frame.pngData()
            if case let .failure(error) = atomicWrite(path: pngPath, data: data) { return .failure(error) }
            return atomicWrite(path: jsonPath, data: treeJSON)
        } catch {
            return .failure(HotIOError("\(pngPath): \(error.localizedDescription)"))
        }
        #endif
    }
}
