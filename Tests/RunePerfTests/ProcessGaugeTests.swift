import Foundation
import Testing
@testable import RunePerf

@Suite struct ProcessGaugeTests {
    @Test func procwatchQueriesKeepSystemAndLocalMeasurementsSeparate() throws {
        #expect(Procwatch.gaugesEnabled())
        for list in [Procwatch.gauges(), Procwatch.externalGauges()] {
            #expect(list.count <= 64)
            let volumes = list.map(\.bytes)
            #expect(volumes == volumes.sorted(by: >))
        }
        #expect(Procwatch.snapshot(of: -1) == nil)
        #expect(Procwatch.snapshot(of: 0) == nil)
        #if os(macOS)
        let pid = ProcessInfo.processInfo.processIdentifier
        let raw = try #require(Procwatch.snapshot(of: pid))
        #expect(raw.pid == pid)
        #expect(raw.usage.residentBytes > 0)
        #expect(raw.heap == nil && raw.gauges.isEmpty)
        #else
        #expect(Procwatch.snapshot(of: ProcessSampler.currentProcessID) == nil)
        #if !os(WASI)
        #expect(Procwatch.snapshot()?.pid == ProcessSampler.currentProcessID)
        #endif
        #endif
    }

    @Test func rankedReadingsRetainDuplicateLabelsAndSnapshotCountsEveryContributor() throws {
        let registry = GaugeRegistry()
        let texture = MemoryGauge(name: "texture", registry: registry)
        let other = MemoryGauge(name: "texture", registry: registry)
        let first = MemoryGauge(name: "audio", registry: registry)
        let heap = MemoryGauge.heap("scene", registry: registry)
        texture.set(80)
        other.set(25)
        first.set(80)
        heap.set(350)
        #expect(registry.gauges().map(\.name) == ["scene", "audio", "texture", "texture"])
        #expect(registry.externalGauges().map(\.name) == ["audio", "texture", "texture"])
        #expect(registry.externalGauges().map(\.bytes) == [80, 80, 25])
        #expect(registry.sortedValues().map(\.name) == ["scene", "audio", "texture"])
        #expect(registry.externalValues()["texture"] == 25)

        let totals = registry.processSnapshot()
        #expect(totals.values["texture"] == 105)
        let sample = ProcessSnapshot(pid: 1, timestampMs: 0, usage: .init(footprintBytes: 1000),
                                     heap: .init(liveBytes: 400), gauges: totals.values,
                                     heapGaugeNames: totals.heapNames)
        #expect(sample.unaccountedBytes == 415)
        #if !os(WASI)
        let process = ProcessSampler.snapshot(gaugeRegistry: registry)
        #expect(process.gauges == totals.values)
        #expect(process.heapGaugeNames == ["scene"])
        #expect(process.sortedGauges.map(\.bytes) == [350, 80, 80, 25])
        #expect(process.toJSON().contains(#""gauges":{"scene":350,"audio":80,"texture":80,"texture":25}"#))
        #endif
    }

    @Test func heapClassificationAndWireFormatKeepExactGaugeSpellingsThroughCodable() throws {
        let registry = GaugeRegistry()
        let composed = "\u{e9}", decomposed = "e\u{301}"
        MemoryGauge.heap(composed, registry: registry).set(32)
        MemoryGauge(name: decomposed, registry: registry).set(32)
        MemoryGauge(name: composed, registry: registry).set(4)
        let original = ProcessSnapshot(pid: 77, timestampMs: 42, usage: .init(footprintBytes: 100),
            threads: [], heap: .init(liveBytes: 20), sampled: registry.processSnapshot())
        let encoded = try JSONEncoder().encode(original)
        var sample = try JSONDecoder().decode(ProcessSnapshot.self, from: encoded)
        #expect(sample == original)
        #expect(sample.gauges == [composed: 68])
        #expect(sample.unaccountedBytes == 48)
        let rows = sample.sortedGauges.map { Array($0.name.utf8) }
        #expect(rows == [decomposed, composed, composed].map { Array($0.utf8) })
        let expected = "\"gauges\":{\"\(decomposed)\":32,\"\(composed)\":32,\"\(composed)\":4}"
        #expect(sample.toJSON().utf8.contains(Array(expected.utf8)))
        // Editing the public keyed Swift projection supersedes the saved readings.
        sample.gauges = ["external": 17]
        #expect(sample.sortedGauges.map(\.bytes) == [17])
        #expect(sample.unaccountedBytes == 63)
    }

    @Test func namesWithHeapRegistrationsAreExcludedFromTheExternalTotal() {
        let registry = GaugeRegistry()
        MemoryGauge.heap("shared", registry: registry).set(5)
        MemoryGauge(name: "shared", registry: registry).set(7)
        #expect(registry.externalGauges().map(\.bytes) == [7])
        let totals = registry.processSnapshot()
        #expect(totals.heapNames == ["shared"])
        #expect(totals.values == ["shared": 12])
    }

    @Test func independentGaugesWithOneLabelKeepBothMeasurements() {
        let registry = GaugeRegistry()
        let first = MemoryGauge.heap("shared", registry: registry)
        let other = MemoryGauge.heap("shared", registry: registry)
        first.set(9)
        other.set(-5)
        first.set(8)
        registry.register(other)
        #expect(registry.allValues() == ["shared": -5])
        #expect(registry.measurements().map(\.bytes) == [8, -5])
        #expect(registry.measurements().map(\.name) == ["shared", "shared"])
    }

    @Test func resizableLeaseLeavesOtherContributionsIntact() {
        let registry = GaugeRegistry()
        let gauge = MemoryGauge.heap("glyphs", registry: registry)
        let first = MemoryLease.empty(gauge: gauge)
        first.set(0)
        #expect(registry.allValues().isEmpty)
        first.set(75)
        let second = gauge.track(25)
        #expect(gauge.kind == .heap && gauge.bytes == 100)
        first.set(75)
        second.set(10)
        #expect(registry.allValues()["glyphs"] == 85)
        first.release()
        first.set(3)
        #expect(gauge.bytes == 10 && first.bytes == 0)
        second.release()
        #expect(gauge.bytes == 0)
    }

    @Test func heapBreakdownIsNotSubtractedTwice() throws {
        let registry = GaugeRegistry()
        let heap = MemoryGauge.heap("cache", registry: registry)
        let external = MemoryGauge(name: "textures", registry: registry)
        heap.set(275)
        external.set(150)
        let sample = registry.snapshot()
        #expect(sample.heapNames == ["cache"])
        #expect(registry.externalValues() == ["textures": 150])
        let process = ProcessSnapshot(pid: 1, timestampMs: 9, usage: .init(footprintBytes: 1_000),
                                      heap: .init(liveBytes: 500), gauges: sample.values,
                                      heapGaugeNames: sample.heapNames)
        #expect(process.unaccountedBytes == 350)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(process.toJSON().utf8)) as? [String: Any])
        #expect(json["unaccounted"] as? Int == 350)
        #expect(json["gauges"] as? [String: Int64] == ["cache": 275, "textures": 150])
        let bytes = try JSONEncoder().encode(process)
        #expect(try JSONDecoder().decode(ProcessSnapshot.self, from: bytes).unaccountedBytes == 350)
    }

    @Test func releaseRacingResizeIsIdempotent() async {
        let gauge = MemoryGauge(name: "owned", registry: nil)
        gauge.add(512)
        let lease = gauge.track(256)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<256 {
                group.addTask {
                    if index == 111 { lease.release() }
                    else { lease.set(Int64(index)) }
                }
            }
        }
        #expect(gauge.bytes == 512)
    }
}
