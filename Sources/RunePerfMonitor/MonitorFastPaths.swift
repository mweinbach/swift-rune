import Rune

public struct RemountFastPathsReport: Hashable, Sendable {
    public var observedSamples: UInt64
    public var intervalResets: UInt64
    public var bounded: UInt64
    public var blockers: RemountBlockerCounts

    public init(observedSamples: UInt64 = 0, intervalResets: UInt64 = 0,
                bounded: UInt64 = 0, blockers: RemountBlockerCounts = .init()) {
        self.observedSamples = observedSamples
        self.intervalResets = intervalResets
        self.bounded = bounded
        self.blockers = blockers
    }

    public var blocked: UInt64 { blockers.total }
    public var classified: UInt64 { bounded.addingClamped(blocked) }
    public var boundedRate: Double? { classified == 0 ? nil : Double(bounded) / Double(classified) }
}

public struct UploadFastPathsReport: Hashable, Sendable {
    public var observedSamples: UInt64
    public var intervalResets: UInt64
    public var writeCalls: UInt64
    public var prefixHits: UInt64
    public var prefixFallbacks: UInt64
    public var noCandidateCalls: UInt64
    public var patchedCalls: UInt64
    public var skippedPrefixInstances: UInt64
    public var skippedPrefixBytes: UInt64
    public var scannedInstances: UInt64
    public var scannedBytes: UInt64
    public var comparedInstances: UInt64
    public var proofComparedInstances: UInt64
    public var uploadedSpans: UInt64
    public var uploadedInstances: UInt64
    public var uploadedBytes: UInt64
    public var rejectReasons: UploadRejectCounts

    public init(observedSamples: UInt64 = 0, intervalResets: UInt64 = 0,
                delta: UploadFastPathSnapshot = .init()) {
        self.observedSamples = observedSamples
        self.intervalResets = intervalResets
        writeCalls = delta.writeCalls
        prefixHits = delta.prefixHits
        prefixFallbacks = delta.prefixFallbacks
        noCandidateCalls = delta.noCandidateCalls
        patchedCalls = delta.patchedCalls
        skippedPrefixInstances = delta.skippedPrefixInstances
        skippedPrefixBytes = delta.skippedPrefixBytes
        scannedInstances = delta.scannedInstances
        scannedBytes = delta.scannedBytes
        comparedInstances = delta.comparedInstances
        proofComparedInstances = delta.proofComparedInstances
        uploadedSpans = delta.uploadedSpans
        uploadedInstances = delta.uploadedInstances
        uploadedBytes = delta.uploadedBytes
        rejectReasons = delta.rejectReasons
    }

    public var candidateCalls: UInt64 { prefixHits.addingClamped(prefixFallbacks) }
    public var otherCalls: UInt64 { noCandidateCalls.addingClamped(patchedCalls) }
    public var candidateHitRate: Double? {
        candidateCalls == 0 ? nil : Double(prefixHits) / Double(candidateCalls)
    }
    public var writeCallHitRate: Double? { writeCalls == 0 ? nil : Double(prefixHits) / Double(writeCalls) }
}

/// Damage telemetry covers a contiguous interval of classified GPU frames.
/// The first observed sample establishes a baseline and contributes no deltas.
public struct DamageFastPathsReport: Hashable, Sendable {
    public var observedSamples: UInt64
    public var intervalResets: UInt64
    public var partialFrames: UInt64
    public var wholeFrames: UInt64
    public var damagePctSum: UInt64
    public var wholeReasons: DamageWholeReasons

    public init(observedSamples: UInt64, intervalResets: UInt64, delta: DamageFastPathSnapshot) {
        self.observedSamples = observedSamples
        self.intervalResets = intervalResets
        partialFrames = delta.partialFrames
        wholeFrames = delta.wholeFrames
        damagePctSum = delta.damagePctSum
        wholeReasons = delta.wholeReasons
    }

    public var totalFrames: UInt64 { partialFrames.addingClamped(wholeFrames) }
    public var partialRate: Double? { totalFrames > 0 ? Double(partialFrames) / Double(totalFrames) : nil }
    public var meanDamagePct: Double? { totalFrames > 0 ? Double(damagePctSum) / Double(totalFrames) : nil }
}

public struct FastPathsReport: Hashable, Sendable {
    public var remount: RemountFastPathsReport
    public var upload: UploadFastPathsReport?
    public var damage: DamageFastPathsReport?
    public init(remount: RemountFastPathsReport, upload: UploadFastPathsReport? = nil,
                damage: DamageFastPathsReport? = nil) {
        self.damage = damage
        self.remount = remount
        self.upload = upload
    }
}

/// One observer is allocated only after a producer actually sends samples.
/// A discontinuity can affect one counter family without resetting the other.
final class FastPathObserver {
    private struct Interval<T> {
        var baseline: T
        var latest: T
        var samples: UInt64 = 1

        init(_ sample: T) {
            baseline = sample
            latest = sample
        }

        mutating func record(_ sample: T) {
            latest = sample
            samples = samples.addingClamped(1)
        }
    }

    private struct Live {
        var gateEpoch: UInt64?
        var remount: Interval<RemountFastPathSnapshot>?
        var upload: Interval<UploadFastPathSnapshot>?
        var damage: Interval<DamageFastPathSnapshot>?
        var damageResets: UInt64 = 0
        var remountResets: UInt64 = 0
        var uploadResets: UInt64 = 0

        mutating func observe(_ frame: FrameFastPaths) {
            let gateGap = gateEpoch.map { $0 != frame.gateEpoch } ?? false
            let switched = remount.map { $0.latest.producerID != frame.remount.producerID } ?? false
            gateEpoch = frame.gateEpoch
            if !gateGap && !switched, let next = frame.damage, let previous = damage,
               next.isMonotonic(from: previous.latest) {
                damage?.record(next)
            } else {
                if damage != nil { damageResets = damageResets.addingClamped(1) }
                damage = frame.damage.map(Interval.init)
            }
            if gateGap || switched {
                if remount != nil { remountResets = remountResets.addingClamped(1) }
                if upload != nil { uploadResets = uploadResets.addingClamped(1) }
                remount = Interval(frame.remount)
                upload = frame.upload.map(Interval.init)
                return
            }
            if let current = remount, frame.remount.isMonotonic(from: current.latest) {
                remount?.record(frame.remount)
            } else {
                if remount != nil { remountResets = remountResets.addingClamped(1) }
                remount = Interval(frame.remount)
            }
            if let next = frame.upload, let previous = upload, next.isMonotonic(from: previous.latest) {
                upload?.record(next)
            } else {
                if upload != nil { uploadResets = uploadResets.addingClamped(1) }
                upload = frame.upload.map(Interval.init)
            }
        }

        var report: FastPathsReport? {
            guard let remount else { return nil }
            let difference = remount.latest.checkedDelta(since: remount.baseline)
            let remountReport = RemountFastPathsReport(
                observedSamples: remount.samples,
                intervalResets: remountResets,
                bounded: difference?.bounded ?? 0,
                blockers: difference?.blockers ?? .init()
            )
            return FastPathsReport(remount: remountReport, upload: upload.map { observed in
                UploadFastPathsReport(observedSamples: observed.samples, intervalResets: uploadResets,
                                      delta: observed.latest.checkedDelta(since: observed.baseline) ?? .init())
            }, damage: damage.map { observed in
                DamageFastPathsReport(observedSamples: observed.samples, intervalResets: damageResets,
                                      delta: observed.latest.checkedDelta(since: observed.baseline) ?? .init())
            })
        }
    }

    private enum State {
        case live(Live)
        case frozen(FastPathsReport?)
    }

    static var retainedBytes: Int { MemoryLayout<State>.stride }
    private var state = State.live(Live())

    func observe(_ frame: FrameFastPaths) {
        guard case .live(var live) = state else { return }
        live.observe(frame)
        state = .live(live)
    }

    func freeze() {
        if case .live(let live) = state { state = .frozen(live.report) }
    }

    func resetLive() { state = .live(Live()) }

    var liveReport: FastPathsReport? {
        guard case .live(let live) = state else { return nil }
        return live.report
    }

    var frozenReport: FastPathsReport? {
        guard case .frozen(let report) = state else { return nil }
        return report
    }
}
