import Foundation
import RuneMotion

// MARK: - Live-Edit Hot State Inspection (`src/runtime/hot_state.rs`)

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
    /// Writes `data` to `path` via a sibling `.tmp` file + atomic replacement.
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
        let tempURL = destURL.deletingPathExtension().appendingPathExtension("tmp")
        do {
            if !parent.path.isEmpty {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try data.write(to: tempURL)
            var destIsDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: destURL.path, isDirectory: &destIsDir) {
                if destIsDir.boolValue {
                    try? FileManager.default.removeItem(at: tempURL)
                    return .failure(HotIOError("\(path): is a directory"))
                }
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destURL)
            return .success(())
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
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
        let tempPNG = pngURL.deletingPathExtension().appendingPathExtension("tmp.png")
        let parent = tempPNG.deletingLastPathComponent()
        do {
            if !parent.path.isEmpty {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try frame.writePNG(to: tempPNG)
            if FileManager.default.fileExists(atPath: pngURL.path) {
                try FileManager.default.removeItem(at: pngURL)
            }
            try FileManager.default.moveItem(at: tempPNG, to: pngURL)
        } catch {
            try? FileManager.default.removeItem(at: tempPNG)
            return .failure(HotIOError("\(pngPath): \(error.localizedDescription)"))
        }
        let jsonPath = pngURL.deletingPathExtension().appendingPathExtension("json").path
        return atomicWrite(path: jsonPath, data: treeJSON)
        #endif
    }
}
