/// The average tab uses the last drawn frame. The spike tab must follow
/// exactly the sample selected for the waterfall, even after ring eviction.
struct PublishedHostSpans {
    let hasTable: Bool
    let avgSpans: [PerfSpanEntry]
    let avgTopSystem: (name: String, us: UInt32)?
    let spikeSpans: [PerfSpanEntry]
    let spikeTopSystem: (name: String, us: UInt32)?

    init?(_ monitor: WindowMonitor, snapshot: WindowSnapshot) {
        let table = monitor.hostSpanTable
        let average: HostSpanSummary?
        if case .available(let summary) = snapshot.lastDrawnHostAttribution ?? monitor.lastHostAttribution {
            average = summary
        } else { average = nil }
        let spike: HostSpanSummary?
        switch (snapshot.heldPeak, snapshot.worst) {
        case (.none, .some): spike = snapshot.worstHostSpans
        case (.some, .none): spike = snapshot.heldPeakHostSpans
        case let (.some(held), .some(worst)):
            let h = held.work?.panelMs ?? -1, w = worst.work?.panelMs ?? -1
            spike = h > w || (h == w && held.stages != nil) ? snapshot.heldPeakHostSpans : snapshot.worstHostSpans
        case (.none, .none): spike = nil
        }
        guard !table.isEmpty || average != nil || spike != nil else { return nil }
        hasTable = !table.isEmpty
        avgSpans = average.map { .init(PerfSpanEntry.fromHostSummary($0, table: table)) } ?? []
        spikeSpans = spike.map { .init(PerfSpanEntry.fromHostSummary($0, table: table)) } ?? []
        avgTopSystem = average.flatMap { sample in sample.topSystem.map { ($0, sample.topSystemUs) } }
        spikeTopSystem = spike.flatMap { sample in sample.topSystem.map { ($0, sample.topSystemUs) } }
    }
}
