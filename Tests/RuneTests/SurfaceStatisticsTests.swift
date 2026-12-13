import Foundation
import Testing
@testable import Rune

@Suite("Surface configuration, counters and pacing guard")
struct SurfaceStatisticsTests {
    @Test func configurationPublishesImmediatelyThenRollsAndExpires() throws {
        let start = ProcessInfo.processInfo.systemUptime
        let meter = SurfaceMeter(name: "main", now: start)
        let rt = Runtime(state: 0, viewport: Vec2(16, 12), pixelScale: 1) { _, _ in el() }
        #expect(rt.surfaceStats() == nil)
        rt.surfaceMeter = meter
        #expect(rt.surfaceStats()?.totals.configures == 0)
        meter.configured()
        meter.configured()
        let immediate = try #require(rt.surfaceStats())
        #expect(immediate.totals.configures == 2)
        #expect(immediate.rates.configures == 0)
        #expect(immediate.summary().contains("2 configures"))
        #expect(meter.tick(now: start + 1) == nil)
        #expect(rt.surfaceStats()?.rates.configures == 2)
        for _ in 0..<60 { meter.redraw(paced: true); meter.presented() }
        #expect(meter.tick(now: start + 2) == nil)
        let steady = try #require(rt.surfaceStats())
        #expect(steady.rates.configures == 0)
        #expect(steady.rates.presents == 60)
        #expect(steady.aged(at: start + 4).rates.presents == 60)
        #expect(steady.aged(at: start + 4.01).rates == SurfaceCounts())
        #expect(steady.aged(at: start + 5).totals.configures == 2)
    }

    @Test func countsOnlyChangesOrRecreatedDrawableExtents() {
        let meter = SurfaceMeter(name: "layer", now: 0)
        meter.noteDrawableExtent(width: 0, height: 50)
        meter.noteDrawableExtent(width: 300, height: 50)
        meter.noteDrawableExtent(width: 300, height: 50)
        meter.noteDrawableExtent(width: 300, height: 60)
        meter.noteDrawableExtent(width: 300, height: 60, recreated: true)
        meter.failed(.unconfigured)
        meter.tick(now: 2)
        #expect(meter.totalsSnapshot() == SurfaceCounts(outdated: 1, configures: 3))
        #expect(meter.currentStats().rates == SurfaceCounts(outdated: 1, configures: 2))
        #expect(meter.currentStats().summary() ==
                "layer: 0 redraws/s (0 unpaced), 0 presents/s, 1 failed acquires/s (occluded 0, timeout 0, outdated 1), 0 skipped/s, 0 loop turns/s (0 wakes); totals 0 presents, 1 failed, 0 skipped, 3 configures; pacing: idle")
    }

    @Test func codableReadsExistingSnapshotsAndRoundsAtCounterBounds() throws {
        let original = SurfaceCounts(redraws: 12, unpaced: 3, presents: 9, skipped: 2,
                                     occluded: 1, timeouts: 1, outdated: 1, turns: 15, wakes: 3)
        let old = Data(#"{"redraws":12,"unpaced":3,"presents":9,"skipped":2,"occluded":1,"timeouts":1,"outdated":1,"turns":15,"wakes":3}"#.utf8)
        #expect(try JSONDecoder().decode(SurfaceCounts.self, from: old) == original)
        var updated = original
        updated.configures = .max
        let data = try JSONEncoder().encode(updated)
        #expect(try JSONDecoder().decode(SurfaceCounts.self, from: data) == updated)
        #expect(updated.scaledPerSecond(elapsed: 1).configures == .max)
    }

    /// Independent totals and a consecutive-hot counter check every sequence of
    /// the seven upstream event groups through length five.
    @Test func allSurfaceEventSequences() {
        var count = 1
        var walked = 0
        for length in 1...5 {
            count *= 7
            for sequence in 0..<count {
                var events = sequence
                let meter = SurfaceMeter(name: "main", now: 0, logWarnings: false)
                var snapshot = SurfaceStats(name: "main")
                var base = SurfaceCounts()
                var time: Double = 0
                var waited = false
                var hot = 0
                for index in 0..<length {
                    let event = events % 7
                    events /= 7
                    var seconds: Double = 0
                    switch event {
                    case 0:
                        for _ in 0..<401 { meter.failed(.occluded) }
                        meter.failed(.timeout)
                        meter.failed(.outdated)
                        snapshot.totals.occluded += 401
                        snapshot.totals.timeouts += 1
                        snapshot.totals.outdated += 1
                        seconds = 1
                    case 1:
                        for _ in 0..<401 { meter.redraw(paced: false) }
                        snapshot.totals.redraws += 401
                        snapshot.totals.unpaced += waited ? 400 : 401
                        waited = false
                        seconds = 1
                    case 2:
                        meter.configured()
                        for _ in 0..<60 { meter.redraw(paced: true); meter.presented() }
                        meter.skipped()
                        meter.turn(woke: true, waited: false)
                        snapshot.totals.configures += 1
                        snapshot.totals.redraws += 60
                        snapshot.totals.presents += 60
                        snapshot.totals.skipped += 1
                        snapshot.totals.turns += 1
                        snapshot.totals.wakes += 1
                        waited = false
                        seconds = 1
                    case 3:
                        meter.noteWaited()
                        meter.redraw(paced: false)
                        meter.turn(woke: true, waited: true)
                        meter.redraw(paced: false)
                        meter.turn(woke: false, waited: false)
                        meter.redraw(paced: false)
                        meter.noteWaited()
                        snapshot.totals.redraws += 3
                        snapshot.totals.unpaced += 1
                        snapshot.totals.turns += 2
                        snapshot.totals.wakes += 1
                        waited = true
                    case 4:
                        if meter.tick(now: time + 0.5) != nil { Issue.record("early roll"); return }
                    case 5: seconds = 3
                    default:
                        meter.setPacing(.failed(-6661))
                        snapshot.pacing = .failed(-6661)
                    }
                    if seconds != 0 {
                        time += seconds
                        snapshot.publishedAt = time
                        snapshot.rates = (snapshot.totals - base).scaledPerSecond(elapsed: seconds)
                        base = snapshot.totals
                        hot = snapshot.rates.failedCount > 400 || snapshot.rates.unpaced > 400 ? hot + 1 : 0
                        let warn = hot >= 2 && snapshot.spinWarning == nil
                        if warn {
                            snapshot.spinWarning = "rune: surface has spun for \(hot) s, a bug in Rune: \(snapshot.summary())"
                        }
                        if meter.tick(now: time) != (warn ? snapshot.spinWarning : nil) {
                            Issue.record("spin warning after \(sequence) of length \(length), index \(index)")
                            return
                        }
                    }
                    if meter.currentStats() != snapshot || meter.totalsSnapshot() != snapshot.totals {
                        Issue.record("counters after \(sequence) of length \(length), index \(index)")
                        return
                    }
                }
                walked += 1
            }
        }
        #expect(walked == 19_607)
    }
}

extension SurfaceStatisticsTests {
    @Test func spinDiagnosticPublishesOnceAndCanReadTheOriginatingMeter() throws {
        let key = "spin-win-" + UUID().uuidString
        let meter = SurfaceMeter(name: key, now: 0, logWarnings: false)
        #expect(meter.name == key)
        #expect(SurfaceMeter(name: "").name == nil)

        final class Sink: @unchecked Sendable {
            let lock = NSLock()
            var observed: [(Diagnostic, SurfaceStats)] = []
        }
        let sink = Sink()
        let token = tapDiagnostics { item in
            guard item.window == key else { return }
            let snapshot = meter.currentStats()
            sink.lock.withLock { sink.observed.append((item, snapshot)) }
        }
        defer { withExtendedLifetime(token) {} }
        for second in 1...3 {
            for _ in 0..<1000 {
                meter.redraw(paced: false)
                meter.presented()
            }
            #expect((meter.tick(now: Double(second)) != nil) == (second == 2))
        }
        let observations = sink.lock.withLock { sink.observed }
        #expect(observations.count == 1)
        let (diagnostic, snapshot) = try #require(observations.first)
        #expect(diagnostic.subsystem == .surface)
        #expect(diagnostic.severity == .error)
        #expect(diagnostic.code == .surfaceSpinDetected)
        #expect(diagnostic.window == key)
        #expect(diagnostic.message.contains("surface has spun"))
        #expect(diagnostic.message == snapshot.spinWarning)
        #expect(snapshot.totals.presents == 2000)
    }
}
