import Testing
@testable import Rune

@Suite struct CrossBoundaryCounterTests {
    @Test func reasonsRefineTheTotalAndBelongToTheSameProducerInterval() throws {
        let reasons = CrossBoundaryCounts(
            layoutRead: 1, scrollportState: 2, exteriorHazard: 3, interiorHazard: 4,
            ancestorHazard: 5, overlayPortal: 6, shadowCheck: 7
        )
        let base = RemountFastPathSnapshot(
            producerID: 42, bounded: 7,
            blockers: .init(crossBoundary: 28, crossBoundaryReasons: reasons, postCheck: 1)
        )
        #expect(base.blockedTotal == 29)
        #expect(base.classifiedTotal == 36)
        var current = base
        current.blockers.crossBoundary += 2
        current.blockers.crossBoundaryReasons.shadowCheck += 1
        current.blockers.crossBoundaryReasons.layoutRead += 1
        let delta = try #require(current.checkedDelta(since: base))
        #expect(delta.blockers.total == 2)
        #expect(delta.blockers.crossBoundaryReasons == .init(layoutRead: 1, shadowCheck: 1))
        current.blockers.crossBoundary = UInt64.max
        #expect(current.blockedTotal == UInt64.max)

        let fields: [WritableKeyPath<CrossBoundaryCounts, UInt64>] = [
            \.layoutRead, \.scrollportState, \.exteriorHazard, \.interiorHazard,
            \.ancestorHazard, \.overlayPortal, \.shadowCheck
        ]
        for field in fields {
            var reset = current
            reset.blockers.crossBoundaryReasons[keyPath: field] = 0
            #expect(!reset.isMonotonic(from: base))
            #expect(reset.checkedDelta(since: base) == nil)
        }
    }
}
