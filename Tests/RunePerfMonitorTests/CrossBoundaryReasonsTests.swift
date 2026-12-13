import Testing
@testable import RunePerfMonitor

@Suite("Remount blockers by cause")
struct CrossBoundaryReasonsTests {
    @Test func exportUsesIntervalDeltasAndAnySubcounterResetRestartsTheInterval() throws {
        let monitor = try WindowMonitor()
        monitor.setVisible(true)
        monitor.setExportRecording(true)
        func feed(_ seq: UInt64, _ total: UInt64, _ reasons: CrossBoundaryCounts) {
            let remount = RemountFastPathSnapshot(producerID: 1, bounded: 0, blockers: .init(
                crossBoundary: total, crossBoundaryReasons: reasons))
            monitor.observe(.fastPaths(.init(gateEpoch: 1, seq: seq, remount: remount, upload: nil)))
            monitor.draw(Double(seq) * 1_000, seq, 1, 0)
        }
        feed(1, 10, .init(layoutRead: 10))
        var counts = CrossBoundaryCounts(layoutRead: 11, scrollportState: 2, exteriorHazard: 3,
            interiorHazard: 4, ancestorHazard: 5, overlayPortal: 6, shadowCheck: 7)
        feed(2, 38, counts)
        let obj = try monitor.captureExport(at: 0.002, processStatus: "active").jsonObject()
        let remount = try obj.field("fastPaths").field("remount")
        let reasons = try #require(remount["crossBoundaryReasons"] as? [String: Int])
        #expect(reasons == [
            "layoutRead": 1, "scrollportState": 2, "exteriorHazard": 3, "interiorHazard": 4,
            "ancestorHazard": 5, "overlayPortal": 6, "shadowCheck": 7
        ])
        let total = reasons.values.reduce(0, +)
        let blockers = try remount.field("blockers")
        #expect(blockers["crossBoundary"] as? Int == total)
        #expect(remount["blocked"] as? Int == total)

        // The aggregate increases. One counter falling still invalidates the old baseline.
        counts.layoutRead = 13
        counts.shadowCheck = 6
        feed(3, 39, counts)
        counts.shadowCheck += 1
        feed(4, 40, counts)
        let report = try #require(monitor.snapshot(at: 0.004).fastPaths?.remount)
        #expect(report.intervalResets == 1)
        #expect(report.blockers.crossBoundary == 1)
        #expect(report.blockers.crossBoundaryReasons == CrossBoundaryCounts(shadowCheck: 1))
    }
}
