import Foundation
import Testing
import Rune
@testable import RunePerfMonitor

@Suite("Hardware GPU performance exports")
struct GpuExportTests {
    private func monitor(capacity: Int = 256) throws -> WindowMonitor {
        let monitor = try WindowMonitor(.init(exportCapacity: capacity))
        monitor.setVisible(true)
        monitor.setExportRecording(true)
        return monitor
    }

    @Test func exactSequenceBackfillAddsOptionalColumnsWithoutInventingCompletion() throws {
        let m = try monitor()
        let cases: [(Double, UInt64, Double, Double, UInt16, UInt8, UInt8)] = [
            (0.001, 1, 1, 0.5, 18, 2, 14), (0.017, 2, 4.5, 2, 95, 5, 100), (0.033, 3, 1.1, 0.4, 12, 1, 6)
        ]
        for (at, seq, update, encode, calls, passes, damage) in cases {
            m.observeEncoded(at: at, seq: seq, outcome: .drawn, updateMs: update, encodeMs: encode,
                             gpuStats: .init(drawCalls: calls, renderPasses: passes, damagePct: damage))
        }
        m.observe(.gpuTime(.init(seq: 2, gpuUs: 3_450)))
        m.observe(.gpuTime(.init(seq: 1, gpuUs: 820)))
        m.observe(.gpuTime(.init(seq: 8, gpuUs: 1)))
        let export = m.captureExport(at: 0.06)
        let object = try export.jsonObject()
        let frames = try object.field("frames")
        let columns = try #require(frames["cols"] as? [String])
        #expect(columns.count == 20)
        #expect(Array(columns.suffix(4)) == ["gpuUs", "drawCalls", "renderPasses", "damagePct"])
        let rows = try frames.rows()
        #expect(rows.count == 3 && rows.allSatisfy { $0.count == columns.count })
        #expect(Array(rows[0].suffix(4)) as? [Int] == [820, 18, 2, 14])
        #expect(Array(rows[1].suffix(4)) as? [Int] == [3_450, 95, 5, 100])
        #expect(rows[2][16] is NSNull && Array(rows[2].suffix(3)) as? [Int] == [12, 1, 6])
        let gpu = try object.field("summary").field("gpu")
        #expect(gpu["samples"] as? Int == 2)
        #expect(gpu["meanMs"] as? Double == 2.135 && gpu["p50Ms"] as? Double == 0.82)
        #expect(gpu["p95Ms"] as? Double == 3.45 && gpu["maxMs"] as? Double == 3.45)
        let spikes = try #require(object["spikes"] as? [MonitorObject])
        #expect(spikes.count == 1 && spikes[0]["seq"] as? Int == 2)
        #expect(spikes[0]["gpuMs"] as? Double == 3.45)
        #expect(spikes[0]["drawCalls"] as? Int == 95 && spikes[0]["renderPasses"] as? Int == 5)
        #expect(spikes[0]["damagePct"] as? Int == 100)
        m.control(.freeze, at: 0.06)
        m.observe(.gpuTime(.init(seq: 3, gpuUs: 840)))
        #expect(m.captureExport(at: 0.08).frames.last?.gpuUs == nil)
    }

    @Test func discardedLateQueryOnlyUpdatesTheMatchingPinnedPeak() throws {
        // Only the held copy can receive sequence 2 after its ring eviction.
        // Rust's plain breach deduplication currently drops this GPU-only
        // enrichment when both copies lack host spans. Keep the measurement.
        let m = try monitor(capacity: 1)
        m.observe(.encoded(.init(updateMs: 9, at: 0.001, seq: 2, gpuStats: .init(drawCalls: 50))))
        m.observe(.encoded(.init(updateMs: 1, at: 0.002, seq: 3)))
        m.observe(.gpuTime(.init(seq: 2, gpuUs: 800)))
        let export = m.captureExport(at: 0.003)
        #expect(export.frames.map(\.seq) == [3])
        #expect(export.spikes.first?.gpuUs == 800 && export.spikes.first?.drawCalls == 50)
        let object = try export.jsonObject()
        #expect(try object.field("frames").rows()[0].count == 16)
        #expect(try object.field("summary")["gpu"] == nil)
        m.observe(.gpuTime(.init(seq: 3, gpuUs: 0)))
        let timedOnly = try m.captureExport(at: 0.004).jsonObject().field("frames").rows()[0]
        #expect(timedOnly[16] as? Int == 0 && timedOnly[17] is NSNull && timedOnly[19] is NSNull)
    }

    @Test func optionalMetadataSurvivesQuotingAndPreservesLegacyJSONWhenAbsent() throws {
        let m = try monitor()
        let baseline = m.captureExport(at: 0)
        #expect(try baseline.jsonObject().field("meta")["gpu"] == nil)
        let adapter = GpuMeta(adapterName: "Screen GPU\n\"fast\"", vendorId: 0x10de, deviceId: 0xff01,
                              backend: "dx12", driver: "Driver", driverInfo: "v1.2",
                              surfaceFormat: "Bgra8UnormSrgb", presentMode: "Fifo",
                              frameLatency: 2, forcesWholeFrames: true)
        var copy = baseline.withGpuMeta(adapter)
        let gpu = try copy.jsonObject().field("meta").field("gpu")
        #expect(copy.gpuMeta == adapter)
        #expect(gpu["adapterName"] as? String == adapter.adapterName)
        #expect(gpu["vendorId"] as? Int == 0x10de && gpu["deviceId"] as? Int == 0xff01)
        #expect(gpu["backend"] as? String == "dx12" && gpu["driverInfo"] as? String == "v1.2")
        #expect(gpu["surfaceFormat"] as? String == adapter.surfaceFormat && gpu["presentMode"] as? String == "Fifo")
        #expect(gpu["frameLatency"] as? Int == 2 && gpu["forcesWholeFrames"] as? Bool == true)
        copy.setGpuMeta(nil)
        #expect(copy.toJSONString() == baseline.toJSONString())
        m.observe(.gpuMeta(adapter))
        m.control(.freeze, at: 0.01)
        m.observe(.gpuMeta(.init()))
        #expect(m.captureExport(at: 0.02).gpuMeta == adapter)
        m.control(.resume, at: 0.03)
        m.setVisible(false)
        m.releaseExportRing()
        #expect(m.captureExport(at: 0.04).gpuMeta == nil)
    }

    @Test func damageCountersUseOneUnbrokenInterval() throws {
        let m = try monitor()
        func feed(_ seq: UInt64, _ value: DamageFastPathSnapshot?, gate: UInt64 = 1) {
            m.observe(.fastPaths(.init(gateEpoch: gate, seq: seq, remount: .init(producerID: 6),
                                      upload: nil, damage: value)))
        }
        let initial = DamageFastPathSnapshot(producerId: 22, partialFrames: 20, wholeFrames: 10, damagePctSum: 900)
        feed(1, initial)
        #expect(m.snapshot(at: 1).fastPaths?.damage?.partialRate == nil)
        var newer = initial
        newer.recordFrame(damagePct: 10, wholeWhy: nil)
        newer.recordFrame(damagePct: 30, wholeWhy: nil)
        for reason in ["most of it changed", "many changed", "surface forces whole", "layer"] {
            newer.recordFrame(damagePct: 100, wholeWhy: reason)
        }
        feed(2, newer)
        let damage = try m.captureExport(at: 2).jsonObject().field("fastPaths").field("damage")
        #expect(damage["observedSamples"] as? Int == 2 && damage["intervalResets"] as? Int == 0)
        #expect(damage["partialFrames"] as? Int == 2 && damage["wholeFrames"] as? Int == 4)
        #expect(damage["totalFrames"] as? Int == 6)
        let rate = try #require(damage["partialRate"] as? Double)
        let mean = try #require(damage["meanDamagePct"] as? Double)
        #expect(abs(rate - 2.0 / 6) < 1e-9 && abs(mean - 440.0 / 6) < 1e-9)
        let reasons = try damage.field("wholeReasons")
        #expect(reasons.count == 10)
        for key in ["mostChanged", "manyChanged", "surfaceForcesWhole", "layerOrEffect"] {
            #expect(reasons[key] as? Int == 1)
        }
        feed(3, nil)
        #expect(m.snapshot(at: 3).fastPaths?.damage == nil)
        feed(4, newer)
        feed(5, initial)
        #expect(m.snapshot(at: 5).fastPaths?.damage?.intervalResets == 2)
        feed(6, initial.withProducer(23))
        feed(7, newer, gate: 2)
        let current = try #require(m.snapshot(at: 7).fastPaths?.damage)
        #expect(current.intervalResets == 4 && current.observedSamples == 1 && current.totalFrames == 0)
    }

    @Test func layerBreakdownIsAbsentMeasuredEmptyOrExact() throws {
        let m = try monitor()
        var window = WindowResidency(deviceEpoch: 9, windowID: 11)
        var pools = LayerSurfacePools()
        pools[.retainedTiled].addEvictable(400, 300)
        pools[.activeMonolithic].addPinned(100, 80)
        pools[.sharedSlabs].addInFlight(200, 152)
        window[.layerSurfaces] = pools.total
        let base = m.captureExport(at: 0)
        #expect(base.withLayerPools(pools).toJSONString() == base.toJSONString())
        let ownerOnly = base.withResidency(window)
        #expect(ownerOnly.withLayerPools(nil).toJSONString() == ownerOnly.toJSONString())
        let measuredZero = try ownerOnly.withLayerPools(.init()).jsonObject()
        #expect(try measuredZero.field("memory").field("residency").field("layerPools").isEmpty)
        let report = base.withResidencySample(.init(residency: window, layerPools: pools))
        let json = report.toJSONString()
        let fields = try report.jsonObject().field("memory").field("residency").field("layerPools")
        #expect(fields.count == 3)
        var start = json.startIndex
        for pool in [LayerSurfaceClass.activeMonolithic, .retainedTiled, .sharedSlabs] {
            let row = try fields.field(pool.rawValue)
            let value = pools[pool]
            #expect(row["allocated"] as? UInt64 == value.allocatedBytes)
            #expect(row["used"] as? UInt64 == value.usedBytes)
            #expect(row["pinned"] as? UInt64 == value.pinnedBytes)
            #expect(row["evictable"] as? UInt64 == value.evictableBytes)
            #expect(row["inFlight"] as? UInt64 == value.inFlightBytes)
            #expect(row["allocations"] as? Int == 1 && row["domain"] == nil)
            let index = try #require(json.range(of: "\"\(pool.rawValue)\"", range: start..<json.endIndex))
            start = index.upperBound
        }
        #expect(report.withResidencySample(.init(residency: window)).toJSONString() == ownerOnly.toJSONString())
    }
}
