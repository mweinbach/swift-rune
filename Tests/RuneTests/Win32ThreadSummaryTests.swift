import Testing
@testable import Rune

@Suite struct Win32ThreadSummaryTests {
    @Test func groupsByNameAndPriorityInFirstObservationOrder() {
        var report = Win32ThreadSummary()
        #expect(report.text.isEmpty)
        report.record("UI", 0)
        report.record(nil, 0)
        report.record("D3D Background Thread", -15)
        report.record("D3D Background Thread", -1)
        report.record("D3D Background Thread", -15)
        report.record("", 0)
        #expect(report.text == "UI (0), ? (0) x2, D3D Background Thread (-15) x2, D3D Background Thread (-1)")
    }
}
