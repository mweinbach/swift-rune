import Rune

extension CaptureExport {
    static func rankedContributors(_ frames: [ExportFrame], names: [String]) -> ([TopHostSpan], [TopSystem]) {
        var hosts = [UInt16: TopHostSpan]()
        var systems = [UInt8: TopSystem]()
        for frame in frames where frame.hostValid {
            for entry in frame.hostSpans {
                let key = UInt16(entry.stageIdx) << 8 | UInt16(entry.spanId)
                var total = hosts[key] ?? TopHostSpan(stageIdx: entry.stageIdx, spanId: entry.spanId)
                total.totalUs = total.totalUs.addingClamped(UInt64(entry.us))
                total.maxUs = max(total.maxUs, entry.us)
                if frame.isBreach { total.breachTotalUs = total.breachTotalUs.addingClamped(UInt64(entry.us)) }
                total.count = total.count.addingClamped(1)
                hosts[key] = total
            }
            if let name = frame.topSystem(from: names) {
                var total = systems[frame.topSystemIdx] ?? TopSystem(name: name)
                total.totalUs = total.totalUs.addingClamped(UInt64(frame.topSystemUs))
                total.maxUs = max(total.maxUs, frame.topSystemUs)
                total.count = total.count.addingClamped(1)
                systems[frame.topSystemIdx] = total
            }
        }
        let rankedHosts = hosts.values.sorted { left, right in
            if left.totalUs != right.totalUs { return left.totalUs > right.totalUs }
            if left.maxUs != right.maxUs { return left.maxUs > right.maxUs }
            if left.breachTotalUs != right.breachTotalUs { return left.breachTotalUs > right.breachTotalUs }
            return (left.stageIdx, left.spanId) < (right.stageIdx, right.spanId)
        }
        let rankedSystems = systems.values.sorted { left, right in
            if left.maxUs != right.maxUs { return left.maxUs > right.maxUs }
            if left.totalUs != right.totalUs { return left.totalUs > right.totalUs }
            return left.name.utf8.lexicographicallyPrecedes(right.name.utf8)
        }
        return (Array(rankedHosts.prefix(exportTopSpans)), Array(rankedSystems.prefix(8)))
    }

    /// Merge overlapping sources by sequence. The rolling export may have
    /// evicted the held peak while the plot still has its exact measurements.
    static func collectSpikes(_ source: MonitorExportSource, names: inout [String]) -> [ExportFrame] {
        let limit = 16
        var spikes = [ExportFrame]()
        spikes.reserveCapacity(limit)
        func add(_ frame: ExportFrame, pin: Bool = false) {
            if let existing = spikes.firstIndex(where: { $0.seq == frame.seq }) {
                // A breach synthesized from the plot may precede an evicted
                // held peak with a late GPU query. Keep the richer exact frame.
                let previous = spikes[existing]
                if !previous.hostValid && (frame.hostValid ||
                    (!previous.hasGpuStats && frame.hasGpuStats) ||
                    (previous.gpuUs == nil && frame.gpuUs != nil)) {
                    spikes[existing] = frame
                }
                return
            }
            let index = spikes.firstIndex {
                if frame.workUs == $0.workUs { return frame.seq > $0.seq }
                if let ours = frame.workUs { return $0.workUs.map { ours > $0 } ?? true }
                return false
            } ?? spikes.count
            if index >= limit {
                if pin { spikes[limit - 1] = frame }
                return
            }
            if spikes.count == limit { spikes.removeLast() }
            spikes.insert(frame, at: index)
        }
        func find(_ sample: FrameSample) -> ExportFrame {
            source.frames.last(where: { $0.seq == sample.seq }) ??
                ExportFrame(sample, epoch: source.epoch, budget: source.config.workBudget)
        }
        for frame in source.frames.reversed() where frame.isBreach { add(frame) }
        for sample in source.snapshot.recentBreaches { add(find(sample)) }
        if let peak = source.snapshot.heldPeak {
            if var original = source.heldPeak, original.seq == peak.seq {
                original.setTopSystem(source.heldPeakTopSystem, in: &names)
                add(original, pin: true)
            } else {
                add(find(peak), pin: true)
            }
        }
        return spikes
    }
}

private extension ExportFrame {
    init(_ sample: FrameSample, epoch: Double?, budget: Duration) {
        self.init(seq: sample.seq, atUs: epoch.map { nanosToUsRound64(elapsedNanos($0, sample.at)) } ?? 0,
                  outcome: .drawn)
        if let duration = sample.work {
            workUs = UInt32(clamping: duration.roundedMicroseconds)
            if duration >= budget { flags |= exportFlagBreach }
        }
        inputToFrameUs = sample.inputToFrame.map { UInt32(clamping: $0.roundedMicroseconds) }
        if let allocation = sample.uiAlloc {
            flags |= exportFlagHasAlloc
            uiAllocBytes = allocation.bytes
            if allocation.requests > UInt32.max { flags |= exportFlagSaturated }
            uiAllocCount = UInt32(clamping: allocation.requests)
        }
        if let stages = sample.stages {
            flags |= exportFlagStageValid
            for i in 0..<exportStageCount {
                if stages[nanos: i] == UInt32.max { flags |= exportFlagSaturated }
                setStageUs(nanosToUsRound(stages[nanos: i]), at: i)
            }
            pacingUs = nanosToUsRound(stages.pacingCalls.monitorNanoseconds)
        }
    }
}
