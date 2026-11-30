import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Android)
import Android
#elseif os(Windows)
import CRuneWin32
#endif

/// Controls automatic phase timing on the current rendering thread.
/// Set `RUNE_FRAME_PROFILE=1` to capture from process start. The trace CLI enables it too.
public enum FrameProfiling {
    private static let manualOn: UInt = 1
    private static let manualOff: UInt = 2
    private static let manualMask = manualOn | manualOff
    static let budget: UInt = 4
    static let interaction: UInt = 8

    private static let configured: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["RUNE_FRAME_PROFILE"] == "1" || env["RUNE_FRAME_LOG"] != nil { return true }
        #if os(WASI)
        return false
        #else
        return CommandLine.arguments.contains { ["--trace", "--trace-all", "--verbose"].contains($0) }
        #endif
    }()

    #if os(WASI)
    // A WASI Preview 1 instance receives all events on the same thread.
    nonisolated(unsafe) private static var flags: UInt = 0
    #elseif os(Windows)
    private static var flags: UInt {
        get { UInt(rune_win_frame_profile_flags()) }
        set { rune_win_set_frame_profile_flags(UInt32(newValue)) }
    }
    #else
    private static let key: pthread_key_t? = {
        var key = pthread_key_t()
        return pthread_key_create(&key, nil) == 0 ? key : nil
    }()
    private static var flags: UInt {
        get {
            if let key { return UInt(bitPattern: pthread_getspecific(key)) }
            return RuneExecutionContext.locals["rune.frameProfile.flags"] as? UInt ?? 0
        }
        set {
            if let key { pthread_setspecific(key, UnsafeRawPointer(bitPattern: newValue)) }
            else { RuneExecutionContext.locals["rune.frameProfile.flags"] = newValue }
        }
    }
    #endif

    private static func enabled(for flags: UInt) -> Bool {
        flags & manualOn != 0 || (flags & manualOff == 0 && configured)
    }

    /// Enable or disable automatic phase timing for this thread's subsequent frames.
    public static var isEnabled: Bool {
        get { enabled(for: flags) }
        set { flags = (flags & ~manualMask) | (newValue ? manualOn : manualOff) }
    }

    /// Measure a synchronous workload, restoring the thread's previous setting on return.
    public static func withRecording<T>(_ enabled: Bool = true, _ body: () throws -> T) rethrows -> T {
        let previous = flags & manualMask
        isEnabled = enabled
        defer { flags = (flags & ~manualMask) | previous }
        return try body()
    }

    static func armOnFirstRead() {
        let saved = flags
        if saved & manualMask == 0 { flags = saved | manualOn }
    }

    static func observe(_ flag: UInt, _ on: Bool) {
        flags = on ? flags | flag : flags & ~flag
    }

    enum Mode { case off, wallOnly, full }
    @inline(__always) static var automaticMode: Mode {
        let saved = flags
        if enabled(for: saved) { return .full }
        return saved & (budget | interaction) == 0 ? .off : .wallOnly
    }
}

/// JSON-lines frame profiling log (`RUNE_FRAME_LOG`, `frame/profile.rs::Log`, commit `8705dbea5`).
/// Reports open/write/close failures without crashing and caps initial row capacity at 65,536.
public final class FrameProfileLog: @unchecked Sendable {
    public static let maxPreallocatedRows: Int = 65_536

    public struct Row: Sendable, Equatable {
        public var frame: Int
        public var commits: Int
        public var shaped: Int
        public var animating: Bool
        public var totalMs: Double
        public var why: [String]

        public init(
            frame: Int,
            commits: Int = 0,
            shaped: Int = 0,
            animating: Bool = false,
            totalMs: Double = 0,
            why: [String] = []
        ) {
            self.frame = frame
            self.commits = commits
            self.shaped = shaped
            self.animating = animating
            self.totalMs = totalMs
            self.why = why
        }
    }

    public private(set) var rows: [Row] = []
    public private(set) var hasOpenStream: Bool = false
    public private(set) var lastError: String?
    #if !os(WASI)
    private var handle: FileHandle?
    #endif
    private let onError: @Sendable (String) -> Void

    private static func defaultReport(_ message: String) {
        #if !os(WASI)
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
        #endif
    }

    /// Opens `path` for JSON-lines output, or records and reports why it could not and keeps
    /// summary rows in memory (`frame/profile.rs::Log::open`).
    public static func open(
        path: String?,
        frames: Int = 0,
        onError: (@Sendable (String) -> Void)? = nil
    ) -> FrameProfileLog {
        FrameProfileLog(path: path, frames: frames, onError: onError ?? defaultReport)
    }

    private init(path: String?, frames: Int, onError: @escaping @Sendable (String) -> Void) {
        self.onError = onError
        self.rows.reserveCapacity(min(max(0, frames), Self.maxPreallocatedRows))
        guard let path else { return }
        #if !os(WASI)
        let url = URL(fileURLWithPath: path)
        do {
            try Data().write(to: url)
            self.handle = try FileHandle(forWritingTo: url)
            self.hasOpenStream = true
        } catch {
            let msg = "rune: RUNE_FRAME_LOG \(path): \(error.localizedDescription)"
            self.lastError = msg
            onError(msg)
        }
        #else
        let msg = "rune: RUNE_FRAME_LOG \(path): unsupported on WASI"
        self.lastError = msg
        onError(msg)
        #endif
    }

    /// Appends one profiled frame row, disabling disk streaming cleanly if a write fails.
    public func push(_ row: Row) {
        #if !os(WASI)
        if let fh = handle {
            var obj: [String: Any] = [
                "frame": row.frame,
                "total_ms": row.totalMs,
                "commits": row.commits,
                "shaped": row.shaped,
                "animating": row.animating,
            ]
            if row.commits > 0 && !row.why.isEmpty {
                obj["why"] = row.why
            }
            do {
                var data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
                data.append(0x0A)
                try fh.write(contentsOf: data)
            } catch {
                let msg = "rune-frame-profile: the frame log stopped taking writes; keeping the summary only"
                lastError = msg
                onError(msg)
                try? fh.close()
                handle = nil
                hasOpenStream = false
            }
        }
        #endif
        rows.append(row)
    }

    /// Writes a final summary line and closes the log, reporting any I/O error instead of crashing.
    public func finish(summary: [String: Any] = [:]) {
        #if !os(WASI)
        guard let fh = handle else { return }
        handle = nil
        hasOpenStream = false
        do {
            var payload = summary
            payload["summary"] = true
            payload["frames"] = rows.count
            var data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            data.append(0x0A)
            try fh.write(contentsOf: data)
            try fh.close()
        } catch {
            let msg = "rune-frame-profile: could not close the frame log: \(error.localizedDescription)"
            lastError = msg
            onError(msg)
            try? fh.close()
        }
        #endif
    }
}
