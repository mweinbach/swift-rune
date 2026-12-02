import Foundation
import Rune
#if os(macOS)
import RuneMac
#endif

/// Serializable handoff envelope saved before a Tier 3 quiet process respawn
/// (e.g., when edits touch `Package.swift`, `Rune` core, C shims, or incompatible non-`Codable` `State`).
public struct HotRespawnEnvelope: Codable, Sendable, Equatable {
    public var version: Int
    public var stateJSON: Data?
    public var uiSnapshot: RuntimeUISnapshot
    public var windowFrame: [Double]?
    public var activeScene: String?
    public var activeStory: String?
    public var timestamp: Double

    public init(
        version: Int = 1,
        stateJSON: Data? = nil,
        uiSnapshot: RuntimeUISnapshot = RuntimeUISnapshot(),
        windowFrame: [Double]? = nil,
        activeScene: String? = nil,
        activeStory: String? = nil,
        timestamp: Double = Date().timeIntervalSinceReferenceDate
    ) {
        self.version = version
        self.stateJSON = stateJSON
        self.uiSnapshot = uiSnapshot
        self.windowFrame = windowFrame
        self.activeScene = activeScene
        self.activeStory = activeStory
        self.timestamp = timestamp
    }
}

/// Manages Tier 3 state-preserving quiet process respawns using `HotSnapshotIO`,
/// `RUNE_HOT_RESTORE`, `MAC_APP_QUIET=1`, and Rune's existing `RelaunchController`.
public enum HotRespawnBridge {
    public static let restoreEnvKey = "RUNE_HOT_RESTORE"
    public static let quietEnvKey = "MAC_APP_QUIET"

    /// Atomically writes `envelope` to `path` via `HotSnapshotIO.atomicWrite`.
    public static func saveEnvelope(_ envelope: HotRespawnEnvelope, to path: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try enc.encode(envelope)
        let res = HotSnapshotIO.atomicWrite(path: path.path, data: data)
        if case .failure(let err) = res {
            throw err
        }
    }

    /// Reads a previously saved `HotRespawnEnvelope` from `path`.
    public static func loadEnvelope(from path: URL) throws -> HotRespawnEnvelope {
        let data = try Data(contentsOf: path)
        return try JSONDecoder().decode(HotRespawnEnvelope.self, from: data)
    }

    /// Checks `RUNE_HOT_RESTORE` in the current process environment, loads the handoff envelope,
    /// and deletes the temporary handoff file so subsequent launches start clean.
    public static func consumeEnvelopeFromEnvironment(
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> HotRespawnEnvelope? {
        guard let rawPath = env[restoreEnvKey], !rawPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: rawPath)
        guard let envelope = try? loadEnvelope(from: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return envelope
    }

    /// Captures state + UI snapshot from `runtime`, writes the restore envelope to a temp file,
    /// and returns the environment variables (`RUNE_HOT_RESTORE` + `MAC_APP_QUIET=1`) to pass
    /// to the respawned process.
    public static func prepareRespawnEnvironment<State>(
        from runtime: Runtime<State>,
        windowFrame: [Double]? = nil,
        activeScene: String? = nil,
        activeStory: String? = nil,
        directory: URL = FileManager.default.temporaryDirectory
    ) throws -> (envelopeURL: URL, environment: [String: String]) {
        let stateData = try? runtime.snapshotStateData()
        let uiSnap = runtime.captureUISnapshot()
        let envPayload = HotRespawnEnvelope(
            stateJSON: stateData,
            uiSnapshot: uiSnap,
            windowFrame: windowFrame,
            activeScene: activeScene,
            activeStory: activeStory
        )
        let file = directory.appendingPathComponent("rune-hot-restore-\(UUID().uuidString).json")
        try saveEnvelope(envPayload, to: file)
        return (file, [
            restoreEnvKey: file.path,
            quietEnvKey: "1",
        ])
    }

    /// Applies a consumed `HotRespawnEnvelope` onto a newly launched `Runtime<State>`.
    public static func applyEnvelope<State>(_ envelope: HotRespawnEnvelope, to runtime: Runtime<State>) {
        if let stateData = envelope.stateJSON {
            _ = try? runtime.restoreStateData(stateData)
        }
        runtime.restoreUISnapshot(envelope.uiSnapshot)
        if let scene = envelope.activeScene {
            _ = runtime.applyScene(scene)
        }
    }
}
