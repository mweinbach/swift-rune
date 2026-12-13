import Testing
@testable import RuneStaging

@Suite("Direct shared texture writes")
struct DirectRecordTests {
    @Test func anExternalWriteCountsWithoutStartingABatch() {
        let staging = Staging(backend: InMemoryStagingBackend())
        var expected = staging.stats
        for bytes: UInt64 in [1_024, 64, 28] {
            staging.recordDirectWrite(bytes)
            expected.direct += 1
            expected.writes += 1
            expected.bytes += bytes
            #expect(staging.stats == expected)
            #expect(!staging.busy)
        }
    }
}
