import Foundation

/// Categories of performance incidents detected by `IncidentDetector` (`crates/rune-perf/src/incident.rs`).
public enum IncidentKind: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case longFrames = "long-frames"
    case stall = "frame-stall"
    case memoryGrowth = "memory-growth"
    case fdGrowth = "fd-growth"
}

/// A detected performance incident record.
public struct Incident: Sendable, Equatable, Codable {
    public var schema: Int
    public var kind: IncidentKind
    public var window: UInt64
    public var source: UInt64?
    public var severity: Double
    public var timestampMs: UInt64
    public var message: String
    public var evidence: [String: String]

    public init(
        schema: Int = 1,
        kind: IncidentKind,
        window: UInt64 = 0,
        source: UInt64? = nil,
        severity: Double,
        timestampMs: UInt64,
        message: String = "",
        evidence: [String: String] = [:]
    ) {
        self.schema = schema
        self.kind = kind
        self.window = window
        self.source = source
        self.severity = severity
        self.timestampMs = timestampMs
        self.message = message
        self.evidence = evidence
    }
}

/// Summary statistics for a `PerfIncidentStore`.
public struct IncidentStoreStats: Sendable, Equatable, Codable {
    public var totalCount: Int
    public var byKind: [IncidentKind: Int]
    public var oldestTimestampMs: UInt64?
    public var newestTimestampMs: UInt64?
    public var fileSizeBytes: UInt64

    public init(
        totalCount: Int = 0,
        byKind: [IncidentKind: Int] = [:],
        oldestTimestampMs: UInt64? = nil,
        newestTimestampMs: UInt64? = nil,
        fileSizeBytes: UInt64 = 0
    ) {
        self.totalCount = totalCount
        self.byKind = byKind
        self.oldestTimestampMs = oldestTimestampMs
        self.newestTimestampMs = newestTimestampMs
        self.fileSizeBytes = fileSizeBytes
    }
}

/// Warning-only incident detector with rate-limiting and deduplication (`crates/rune-perf/src/incident.rs`).
public final class IncidentDetector: @unchecked Sendable {
    public static let globalCooldownMs: UInt64 = 2_000
    public static let sameKeyCooldownMs: UInt64 = 60_000
    public static let severityEscalationFactor: Double = 1.25
    public static let defaultSlowFrameMs: Double = 1000.0 / 60.0
    public static let defaultStallMs: Double = 250.0

    private struct SentRecord {
        var kind: IncidentKind
        var window: UInt64
        var source: UInt64?
        var atMs: UInt64
        var severity: Double
    }

    struct MinuteFloor {
        var minute: UInt64
        var memory: UInt64?
        var fds: UInt32?
    }

    private let lock = NSLock()
    private var sent: [SentRecord] = []
    private var floors: [MinuteFloor] = []
    private var lastSentMs: UInt64?
    public private(set) var suppressedCount: UInt64 = 0

    public init() {}

    /// Evaluate a frame sample against recent samples for stall or sustained long-frame incidents.
    public func detectFrame(
        sample: FrameSample,
        recent: [FrameSample],
        windowId: UInt64 = 0,
        sourceId: UInt64? = nil,
        slowThresholdMs: Double = IncidentDetector.defaultSlowFrameMs,
        stallThresholdMs: Double = IncidentDetector.defaultStallMs
    ) -> Incident? {
        detectRecentFrame(sample: sample, recent: recent, windowId: windowId, sourceId: sourceId,
                          slowThresholdMs: slowThresholdMs, stallThresholdMs: stallThresholdMs)
    }

    func detectRecentFrame<C: BidirectionalCollection>(
        sample: FrameSample,
        recent: C,
        windowId: UInt64,
        sourceId: UInt64?,
        slowThresholdMs: Double = IncidentDetector.defaultSlowFrameMs,
        stallThresholdMs: Double = IncidentDetector.defaultStallMs
    ) -> Incident? where C.Element == FrameSample {
        guard let work = sample.workMs else { return nil }
        let kind: IncidentKind
        if work >= stallThresholdMs {
            kind = .stall
        } else if work >= slowThresholdMs {
            var slowCount = recent.last == sample ? 0 : 1
            for previous in recent.reversed() {
                if sample.timestampMs >= previous.timestampMs,
                   sample.timestampMs - previous.timestampMs > 1_000 { break }
                if previous.window == windowId && previous.source == sourceId,
                   let work = previous.workMs, work >= slowThresholdMs {
                    slowCount += 1
                    if slowCount == 3 { break }
                }
            }
            guard slowCount >= 3 else { return nil }
            kind = .longFrames
        } else {
            return nil
        }

        return Incident(
            kind: kind,
            window: windowId,
            source: sourceId,
            severity: work,
            timestampMs: sample.timestampMs,
            message: "\(kind.rawValue): \(String(format: "%.2f", work)) ms",
            evidence: [
                "work_ms": String(format: "%.3f", work),
                "confidence": "measured work; cause unknown",
                "next_measurement": "capture update/compositor phases for this window and source",
            ]
        )
    }

    /// Evaluate process usage across 5 completed minute floors for monotonic memory or FD growth.
    public func detectProcess(nowMs: UInt64, usage: ProcessUsage) -> [Incident] {
        lock.lock()
        defer { lock.unlock() }

        let minute = nowMs / 60_000
        let footprint = usage.footprintBytes
        let fds = usage.openFDs

        if let last = floors.last, minute > last.minute + 1 {
            floors.removeAll()
        }

        if let lastIdx = floors.indices.last, floors[lastIdx].minute == minute {
            if let curMem = floors[lastIdx].memory, let newMem = footprint {
                floors[lastIdx].memory = min(curMem, newMem)
            } else {
                floors[lastIdx].memory = nil
            }
            if let curFd = floors[lastIdx].fds, let newFd = fds {
                floors[lastIdx].fds = min(curFd, newFd)
            } else {
                floors[lastIdx].fds = nil
            }
        } else {
            if floors.count == 6 {
                floors.removeFirst()
            }
            floors.append(MinuteFloor(minute: minute, memory: footprint, fds: fds))
        }

        guard floors.count >= 6 else { return [] }

        var out: [Incident] = []
        func growth(_ kind: IncidentKind, minimum: UInt64, unit: String, key: String) {
            var values = SIMD8<UInt64>.zero
            for i in 0..<5 {
                let floor = floors[i]
                let reading = kind == .memoryGrowth ? floor.memory : floor.fds.map(UInt64.init)
                guard let value = reading, i == 0 || value > values[i - 1] else { return }
                values[i] = value
            }
            let delta = values[4] - values[0]
            guard delta >= minimum && Double(delta) >= Double(values[0]) * 0.2 else { return }
            out.append(Incident(
                kind: kind,
                window: 0,
                source: nil,
                severity: Double(values[4]),
                timestampMs: nowMs,
                message: "\(kind.rawValue): +\(delta) \(unit) over 5m",
                evidence: [
                    "minute_floors": (0..<5).map { String(values[$0]) }.joined(separator: ","),
                    key: "\(delta)",
                    "confidence": "suspected growth, not a proven leak",
                    "next_measurement": "repeat view open/close cycles; check whether footprint and descriptors plateau",
                ]
            ))
        }
        growth(.memoryGrowth, minimum: 64 << 20, unit: "bytes", key: "growth_bytes")
        growth(.fdGrowth, minimum: 32, unit: "fds", key: "growth_fds")

        return out
    }

    /// Rate-limiting and deduplication admission check.
    /// Rejects if within 2s of any sent incident, or if EITHER within 60s of the same
    /// `(kind, window, source)` OR severity did not escalate by at least 1.25x (`incident.rs:86-91`).
    public func admit(nowMs: UInt64, incident: Incident) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let oldIndex = sent.firstIndex {
            $0.kind == incident.kind && $0.window == incident.window && $0.source == incident.source
        }
        if let last = lastSentMs {
            let globalElapsed = nowMs >= last ? (nowMs - last) : 0
            if globalElapsed < Self.globalCooldownMs {
                suppressedCount += 1
                return false
            }
        }
        if let oldIndex {
            let old = sent[oldIndex]
            let keyElapsed = nowMs >= old.atMs ? (nowMs - old.atMs) : 0
            let withinCooldown = keyElapsed < Self.sameKeyCooldownMs
            let notEscalated = incident.severity < old.severity * Self.severityEscalationFactor
            if withinCooldown || notEscalated {
                suppressedCount += 1
                return false
            }
            sent.remove(at: oldIndex)
        }

        if sent.count == 64 {
            sent.removeFirst()
        }
        sent.append(SentRecord(
            kind: incident.kind,
            window: incident.window,
            source: incident.source,
            atMs: nowMs,
            severity: incident.severity
        ))
        lastSentMs = nowMs
        return true
    }
}

/// Persistent NDJSON/JSONL store for performance incidents with rotation and size/age pruning
/// (`crates/rune-perf/src/store.rs`).
public final class PerfIncidentStore: @unchecked Sendable {
    public let directory: URL
    public let logFileURL: URL
    public let rotatedLogFileURL: URL
    public let maxLogBytes: UInt64
    public let maxAgeMs: UInt64?
    public let maxEntries: Int?

    #if !os(WASI)
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    #endif

    public init(
        directory: URL,
        fileName: String = "perf-incidents.jsonl",
        maxLogBytes: UInt64 = 4 << 20,
        maxAgeMs: UInt64? = nil,
        maxEntries: Int? = nil
    ) {
        self.directory = directory
        self.logFileURL = directory.appendingPathComponent(fileName)
        self.rotatedLogFileURL = directory.appendingPathComponent("\(fileName).1")
        self.maxLogBytes = max(maxLogBytes, 256)
        self.maxAgeMs = maxAgeMs
        self.maxEntries = maxEntries

        #if !os(WASI)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
        #endif
    }

    #if os(WASI)
    public func append(_ incident: Incident) throws {
        throw PerfRecorderError.localFilesUnsupported
    }

    public func readAll() throws -> [Incident] {
        throw PerfRecorderError.localFilesUnsupported
    }

    @discardableResult
    public func prune(nowMs: UInt64) throws -> Int {
        throw PerfRecorderError.localFilesUnsupported
    }

    public func summaryStats() throws -> IncidentStoreStats {
        throw PerfRecorderError.localFilesUnsupported
    }
    #else
    /// Append an incident as a single JSONL line, rotating to `.1` if `maxLogBytes` would be exceeded.
    public func append(_ incident: Incident) throws {
        lock.lock()
        defer { lock.unlock() }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var lineData = try encoder.encode(incident)
        lineData.append(0x0A) // '\n'

        let currentSize = fileSize(at: logFileURL)
        if currentSize > 0 && currentSize + UInt64(lineData.count) > maxLogBytes {
            if FileManager.default.fileExists(atPath: rotatedLogFileURL.path) {
                try FileManager.default.removeItem(at: rotatedLogFileURL)
            }
            try FileManager.default.moveItem(at: logFileURL, to: rotatedLogFileURL)
        }

        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            guard FileManager.default.createFile(atPath: logFileURL.path, contents: nil) else {
                throw PerfRecorderError.io("could not create performance log at \(logFileURL.path)")
            }
        }
        let handle = try FileHandle(forWritingTo: logFileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: lineData)
    }

    /// Read all incidents currently stored in the active JSONL log.
    public func readAll() throws -> [Incident] {
        lock.lock()
        defer { lock.unlock() }
        return try readAllUnlocked()
    }

    /// Prune incidents older than `maxAgeMs` and/or beyond `maxEntries`. Returns the number of removed entries.
    @discardableResult
    public func prune(nowMs: UInt64) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        var items = try readAllUnlocked()
        let before = items.count

        if let maxAgeMs {
            items.removeAll { nowMs >= $0.timestampMs && (nowMs - $0.timestampMs) > maxAgeMs }
        }
        if let maxEntries, items.count > maxEntries {
            items = Array(items.suffix(max(maxEntries, 0)))
        }

        let removed = before - items.count
        if removed > 0 {
            try rewriteUnlocked(items)
        }
        return removed
    }

    /// Compute summary statistics over the active JSONL log.
    public func summaryStats() throws -> IncidentStoreStats {
        lock.lock()
        defer { lock.unlock() }

        let items = try readAllUnlocked()
        var byKind: [IncidentKind: Int] = [:]
        var oldest: UInt64?
        var newest: UInt64?
        for item in items {
            byKind[item.kind, default: 0] += 1
            oldest = oldest.map { min($0, item.timestampMs) } ?? item.timestampMs
            newest = newest.map { max($0, item.timestampMs) } ?? item.timestampMs
        }
        return IncidentStoreStats(
            totalCount: items.count,
            byKind: byKind,
            oldestTimestampMs: oldest,
            newestTimestampMs: newest,
            fileSizeBytes: fileSize(at: logFileURL)
        )
    }

    private func readAllUnlocked() throws -> [Incident] {
        guard FileManager.default.fileExists(atPath: logFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: logFileURL)
        guard let text = String(data: data, encoding: .utf8) else {
            return []
        }
        var out: [Incident] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if let lineData = line.data(using: .utf8),
               let item = try? decoder.decode(Incident.self, from: lineData) {
                out.append(item)
            }
        }
        return out
    }

    private func rewriteUnlocked(_ items: [Incident]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var data = Data()
        for item in items {
            var line = try encoder.encode(item)
            line.append(0x0A)
            data.append(line)
        }
        let tmp = directory.appendingPathComponent(".\(logFileURL.lastPathComponent).tmp")
        try data.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: logFileURL.path) {
            try FileManager.default.removeItem(at: logFileURL)
        }
        try FileManager.default.moveItem(at: tmp, to: logFileURL)
    }

    private func fileSize(at url: URL) -> UInt64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber else {
            return 0
        }
        return num.uint64Value
    }
    #endif
}
