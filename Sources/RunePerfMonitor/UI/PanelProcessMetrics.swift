public enum ProcessStatus: String, Hashable, Sendable {
    case unsupported, waiting, available

    public static var initial: Self {
        #if os(WASI)
        .unsupported
        #else
        .waiting
        #endif
    }
}

public struct MemoryPoint: Equatable, Sendable {
    public var atMs: Double
    public var footprintBytes: UInt64?
    public var footprintPeakBytes: UInt64?
    public var residentBytes: UInt64?
    public var residentPeakBytes: UInt64?
    public var privateCommitBytes: UInt64?
    public var anonymousResidentBytes: UInt64?
    public var heapLiveBytes: Int64?
    public var fds: UInt32?
    public var cpuSecs: Double?

    public init(atMs: Double = 0, footprintBytes: UInt64? = nil, footprintPeakBytes: UInt64? = nil,
                residentBytes: UInt64? = nil, residentPeakBytes: UInt64? = nil, privateCommitBytes: UInt64? = nil,
                anonymousResidentBytes: UInt64? = nil, heapLiveBytes: Int64? = nil, fds: UInt32? = nil,
                cpuSecs: Double? = nil) {
        self.atMs = atMs
        self.footprintBytes = footprintBytes
        self.footprintPeakBytes = footprintPeakBytes
        self.residentBytes = residentBytes
        self.residentPeakBytes = residentPeakBytes
        self.privateCommitBytes = privateCommitBytes
        self.anonymousResidentBytes = anonymousResidentBytes
        self.heapLiveBytes = heapLiveBytes
        self.fds = fds
        self.cpuSecs = cpuSecs
    }

    init(_ sample: MemorySample, origin: Double) {
        let usage = sample.usage
        self.init(atMs: panelOffsetMs(sample.at, origin: origin),
                  footprintBytes: usage.footprint, footprintPeakBytes: usage.footprintPeak,
                  residentBytes: usage.resident, residentPeakBytes: usage.residentPeak,
                  privateCommitBytes: usage.privateCommit, anonymousResidentBytes: usage.anonymousResident,
                  heapLiveBytes: sample.heapLiveBytes, fds: usage.fds, cpuSecs: usage.cpuTime?.monitorSeconds)
    }
}

public struct ProcessMetrics: Equatable, Sendable {
    public var revision: UInt64
    public var status: ProcessStatus
    public var samples: [MemoryPoint]
    public var rssSlopeBytesPerSec: Double?
    public var lastRestReclaimAtMs: Double?
    public var lastRestDropBytes: MonitorDelta?

    public init(revision: UInt64 = 0, status: ProcessStatus = .initial, samples: [MemoryPoint] = [],
                rssSlopeBytesPerSec: Double? = nil, lastRestReclaimAtMs: Double? = nil,
                lastRestDropBytes: MonitorDelta? = nil) {
        self.revision = revision
        self.status = status
        self.samples = samples
        self.rssSlopeBytesPerSec = rssSlopeBytesPerSec
        self.lastRestReclaimAtMs = lastRestReclaimAtMs
        self.lastRestDropBytes = lastRestDropBytes
    }

    public static func fromHistory(_ history: ProcessHistory, origin: Double? = nil, revision: UInt64) -> Self {
        guard ProcessStatus.initial != .unsupported, let first = history.samples.first else {
            return Self(revision: revision)
        }
        let start = origin ?? first.at
        let time = history.lastRestReclaim.map {
            $0.at >= start ? panelOffsetMs($0.at, origin: start) : -panelOffsetMs(start, origin: $0.at)
        }
        return Self(revision: revision, status: .available,
                    samples: history.samples.map { MemoryPoint($0, origin: start) },
                    rssSlopeBytesPerSec: history.rssBytesPerSecond, lastRestReclaimAtMs: time,
                    lastRestDropBytes: history.lastRestRssDropBytes)
    }

    public var latest: MemoryPoint? { samples.last }
    public var slopeMbPerSec: Double? {
        guard let b = rssSlopeBytesPerSec, b.isFinite else { return nil }
        return b / 1_048_576
    }
    public var restDropMb: Int64? {
        lastRestDropBytes.map { Int64(($0.doubleValue / 1_048_576).rounded()) }
    }
}

public enum PrimaryMemoryKind: Hashable, Sendable { case footprint, privateWs, rss }

public struct PrimaryMemory: Hashable, Sendable {
    public let kind: PrimaryMemoryKind
    public let label: String
    public let bytes: UInt64?
    public let peakLabel: String
    public let peakBytes: UInt64?
    public let rssBytes: UInt64?
    public let sharedBytes: UInt64?
    public let commitBytes: UInt64?
    public let anonBytes: UInt64?
    public let heapBytes: Int64?
    public let secondaryLabel: String
    public let secondaryBytes: UInt64?
}

public func primaryMemory(_ sample: MemoryPoint, isWindows: Bool) -> PrimaryMemory {
    let rss = sample.residentBytes
    if let footprint = sample.footprintBytes {
        return PrimaryMemory(kind: .footprint, label: "Footprint", bytes: footprint,
                             peakLabel: "Peak", peakBytes: sample.footprintPeakBytes,
                             rssBytes: rss, sharedBytes: nil, commitBytes: nil, anonBytes: nil,
                             heapBytes: sample.heapLiveBytes, secondaryLabel: "RSS", secondaryBytes: rss)
    }
    let anon = sample.anonymousResidentBytes
    if isWindows, let anon {
        let shared: UInt64? = rss.flatMap { $0 >= anon ? $0 - anon : nil }
        return PrimaryMemory(kind: .privateWs, label: "Private WS", bytes: anon,
                             peakLabel: "RSS peak", peakBytes: sample.residentPeakBytes, rssBytes: rss,
                             sharedBytes: shared, commitBytes: sample.privateCommitBytes, anonBytes: anon,
                             heapBytes: sample.heapLiveBytes, secondaryLabel: "RSS", secondaryBytes: rss)
    }
    let commit = sample.privateCommitBytes
    let shared = anon.flatMap { privateBytes in
        rss.flatMap { $0 >= privateBytes ? $0 - privateBytes : nil }
    }
    return PrimaryMemory(kind: .rss, label: "RSS", bytes: rss, peakLabel: "Peak", peakBytes: sample.residentPeakBytes,
                         rssBytes: rss, sharedBytes: shared, commitBytes: commit, anonBytes: anon,
                         heapBytes: sample.heapLiveBytes, secondaryLabel: commit == nil && anon != nil ? "Anon RSS" : "Commit",
                         secondaryBytes: commit ?? anon)
}

public struct MemoryBreakdown: Equatable, Sendable {
    public let primaryBytes: UInt64
    public let heapBytes: UInt64
    public let nonHeapBytes: UInt64
    public let heapPct: UInt32
    public let overheadPct: UInt32
    public let heapFrac: Float
}

public func memoryBreakdown(_ primary: PrimaryMemory) -> MemoryBreakdown? {
    guard let bytes = primary.bytes, bytes > 0, let raw = primary.heapBytes,
          let heap = UInt64(exactly: raw), heap <= bytes else { return nil }
    let fraction = Double(heap) / Double(bytes)
    let percent = UInt32((fraction * 100).rounded())
    return .init(primaryBytes: bytes, heapBytes: heap, nonHeapBytes: bytes - heap,
                 heapPct: percent, overheadPct: 100 - percent, heapFrac: Float(fraction))
}

public func isHeapExceedingPrimary(_ primary: PrimaryMemory) -> Bool {
    guard let bytes = primary.bytes, let amount = primary.heapBytes, amount >= 0 else { return false }
    return UInt64(amount) > bytes
}
