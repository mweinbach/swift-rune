/// A DXGI sample can refer to a different vertical refresh than the QPC
/// sample it contains. Never extrapolate between them without a plausible
/// display period and a nearby, unambiguous counter.
struct DXGIFrameStatistics: Equatable {
    var presentCount: UInt32
    var presentRefreshCount: UInt32
    var syncRefreshCount: UInt32
    var syncQPCTime: Int64

    static func nanoseconds(_ ticks: UInt64, frequency: UInt64) -> UInt64? {
        let product = ticks.multipliedFullWidth(by: 1_000_000_000)
        guard product.high < frequency else { return nil }
        return frequency.dividingFullWidth(product).quotient
    }

    private static func syncDelta(now: Int64, frequency: Int64, clock: Int64) -> Int64? {
        guard frequency > 0, now > 0, clock > 0 else { return nil }
        let distance = clock - now
        guard let nanos = nanoseconds(distance.magnitude, frequency: UInt64(frequency)),
              nanos <= 60_000_000_000 else { return nil }
        return distance < 0 ? -Int64(nanos) : Int64(nanos)
    }

    static func qpcToInstant(now: Double, qpc: Int64, frequency: Int64, sync: Int64) -> Double? {
        guard let delta = syncDelta(now: qpc, frequency: frequency, clock: sync) else { return nil }
        let at = now + Double(delta) * 1e-9
        return at.isFinite && at >= 0 ? at : nil
    }

    func presentedAt(now: Double, qpc: Int64, frequency: Int64, refreshHz: Double?) -> Double? {
        if presentRefreshCount == syncRefreshCount {
            return Self.qpcToInstant(now: now, qpc: qpc, frequency: frequency, sync: syncQPCTime)
        }
        let refreshes = Int32(bitPattern: presentRefreshCount &- syncRefreshCount)
        guard refreshes.magnitude <= 64,
              !(presentRefreshCount == 0 && refreshes < 0), !(syncRefreshCount == 0 && refreshes > 0),
              let hz = refreshHz, hz.isFinite, (10...1000).contains(hz),
              let delta = Self.syncDelta(now: qpc, frequency: frequency, clock: syncQPCTime) else { return nil }
        let offset = Int64((Double(refreshes) * 1_000_000_000 / hz).rounded())
        let total = delta + offset
        guard total <= 0, total >= -60_000_000_000 else { return nil }
        if offset <= 0,
           let syncNS = Self.nanoseconds(UInt64(syncQPCTime), frequency: UInt64(frequency)),
           syncNS <= offset.magnitude { return nil }
        let at = now + Double(total) * 1e-9
        return at.isFinite && at >= 0 ? at : nil
    }
}

struct DXGIPresentTracker {
    enum Read: Equatable {
        case sample(DXGIFrameStatistics)
        case pending
        case unsupported
    }
    enum Action: Equatable { case keepWaiting, completed, stopWaiting }
    struct Completion: Equatable {
        let sequence: UInt64
        let presentedAt: Double?
    }
    private enum State {
        case idle
        case waiting(submitted: Double, nextPoll: Double)
        case unsupported
    }

    static let settleTimeout: Double = 0.150
    private static let countWindow: UInt32 = 1024
    private var state = State.idle
    private var lastSubmitted: (raw: UInt32, sequence: UInt64)?
    private var lastSample: UInt64?

    var nextDeadline: Double? {
        if case .waiting(_, let deadline) = state { deadline } else { nil }
    }
    var isUnsupported: Bool { if case .unsupported = state { true } else { false } }

    static func pollInterval(_ refreshHz: Double?) -> Double {
        guard let hz = refreshHz, hz.isFinite, hz > 0 else { return 0.008 }
        return min(8_000_000, max(4_000_000, (500_000_000 / hz).rounded())) * 1e-9
    }

    mutating func record(_ raw: UInt32?, at now: Double, refreshHz: Double?) -> UInt64? {
        guard !isUnsupported, let raw else { return nil }
        let next: UInt64
        if let lastSubmitted {
            let delta = raw &- lastSubmitted.raw
            guard delta > 0, delta <= Self.countWindow,
                  UInt64.max - UInt64(delta) >= lastSubmitted.sequence else { return nil }
            next = lastSubmitted.sequence + UInt64(delta)
        } else {
            guard raw > 0 else { return nil }
            next = UInt64(raw)
        }
        lastSubmitted = (raw, next)
        state = .waiting(submitted: now, nextPoll: now + Self.pollInterval(refreshHz))
        return next
    }

    private func unwrap(_ stats: DXGIFrameStatistics) -> UInt64? {
        guard stats.syncQPCTime > 0, let lastSubmitted,
              stats.presentCount != 0 || lastSubmitted.sequence > UInt32.max else { return nil }
        let delta = Int32(bitPattern: stats.presentCount &- lastSubmitted.raw)
        guard delta.magnitude <= Self.countWindow else { return nil }
        let distance = UInt64(delta.magnitude)
        if delta <= 0 {
            return distance <= lastSubmitted.sequence ? lastSubmitted.sequence - distance : nil
        }
        return distance <= UInt64.max - lastSubmitted.sequence ? lastSubmitted.sequence + distance : nil
    }

    mutating func poll(
        _ read: Read, at now: Double, qpc: Int64, frequency: Int64, refreshHz: Double?,
        pending: [UInt64], into completions: inout [Completion]
    ) -> Action {
        if pending.isEmpty { clearWaiting(); return .keepWaiting }
        if isUnsupported { return .stopWaiting }
        switch read {
        case .unsupported:
            state = .unsupported
            return .stopWaiting
        case .sample(let stats):
            if let seq = unwrap(stats), lastSample.map({ seq >= $0 }) ?? true,
               pending.contains(where: { $0 <= seq }) {
                let stamp = stats.presentedAt(now: now, qpc: qpc, frequency: frequency, refreshHz: refreshHz)
                var allResolved = true
                for token in pending {
                    if token <= seq {
                        completions.append(Completion(sequence: token, presentedAt: token == seq ? stamp : nil))
                    } else {
                        allResolved = false
                    }
                }
                lastSample = seq
                if allResolved { state = .idle }
                else if case .waiting(let last, _) = state {
                    state = .waiting(submitted: last, nextPoll: min(now + Self.pollInterval(refreshHz),
                                                                    last + Self.settleTimeout))
                }
                return .completed
            }
        case .pending: break
        }
        if case let .waiting(last, next) = state {
            let expiry = last + Self.settleTimeout
            if now >= expiry { state = .idle; return .stopWaiting }
            if now >= next {
                state = .waiting(submitted: last, nextPoll: min(now + Self.pollInterval(refreshHz), expiry))
            }
        }
        return .keepWaiting
    }

    mutating func clearWaiting() {
        if case .waiting = state { state = .idle }
    }
    mutating func reset() { self = Self() }
}
