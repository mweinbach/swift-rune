import Testing
@testable import Rune

@Suite("Native drawable acquisition and update timing")
struct WindowDrawAcquisitionTests {
    @Test func waitingForDisplayLinkAndDrawableIsNeitherCPUUpdateNorEncoding() {
        let postAcquire = 1_000.0125
        let syncAt = postAcquire + 0.0001
        let finished = syncAt + 0.001
        let quiet = WindowDrawTiming(postAcquire: postAcquire, syncAt: syncAt, quietStep: 0.0005)
        #expect(abs(quiet.updateMs - 0.6) < 0.000001)
        #expect(abs((finished - quiet.started) * 1_000 - quiet.updateMs - 1) < 0.000001)
        let ordinary = WindowDrawTiming(postAcquire: postAcquire, syncAt: syncAt)
        #expect(ordinary.started == postAcquire)
        #expect(abs(ordinary.updateMs - 0.1) < 0.000001)
        let early = WindowDrawTiming(postAcquire: 1, syncAt: 0.9, quietStep: 2)
        #expect(early.started == 1 && early.updateMs == 2_000)
    }

    @Test func latePixelAndMaterialUpdatesReleaseBeforeReconfiguring() throws {
        final class Ticket {
            let number: Int
            init(_ number: Int) { self.number = number }
        }
        weak var held: Ticket?
        var leases = 0
        var generation = 0
        var releases: [Int] = []
        let result = acquireWindowDrawable(prepare: {
            #expect(leases == 0)
            #expect(held == nil)
            generation += 1
            return true
        }, acquire: {
            let next = Ticket(generation)
            held = next
            leases += 1
            return next
        }, needsReconfiguration: {
            #expect(leases == 1)
            return generation <= 2
        }, release: {
            leases -= 1
            releases.append($0.number)
        })
        let acquired = try result.get()
        #expect(acquired.number == 3 && leases == 1)
        #expect(releases == [1, 2])
        #expect(held === acquired)
    }

    @Test func failureBeforeOrAfterReblendNeverPresentsTheOldTexture() {
        for failsAt in 1...2 {
            var preparations = 0
            var acquisitions = 0
            var drops = 0
            let result = acquireWindowDrawable(prepare: {
                preparations += 1
                return preparations != failsAt
            }, acquire: {
                acquisitions += 1
                return acquisitions
            }, needsReconfiguration: { true }, release: { _ in drops += 1 })
            #expect(result == .failure(.unconfigured))
            #expect(preparations == failsAt)
            #expect(acquisitions == failsAt - 1 && drops == acquisitions)
        }
    }

    @Test func slotTimeoutAfterReconfigurationKeepsOnlyOneDrop() {
        var acquired = 0
        var checks = 0
        var released = 0
        let result = acquireWindowDrawable(prepare: { true }, acquire: {
            acquired += 1
            return acquired == 1 ? 7 : nil
        }, needsReconfiguration: {
            checks += 1
            return true
        }, release: { released += $0 })
        #expect(result == .failure(.timeout))
        #expect(acquired == 2 && checks == 1 && released == 7)
    }

    @Test func staleDrawableSizeIsResynchronizedOnlyAfterTheSurfaceIsReady() {
        func prep(_ size: (UInt32, UInt32), minimized: Bool = false, ready: Bool = true) -> WindowAcquirePrep {
            prepareWindowAcquire(minimized: minimized, innerSize: size, configSize: (800, 600),
                                 surfaceOk: ready, maxDim: 4_096)
        }
        #expect(prep((800, 600)) == .ready)
        #expect(prep((1_024, 768)) == .reconfigure(1_024, 768))
        #expect(prep((1_024, 768), ready: false) == .ready)
        #expect(prep((0, 600), ready: false) == .skipOccluded)
        #expect(prep((1_024, 768), minimized: true) == .skipOccluded)
        #expect(prep((.max, 1_024)) == .ready)
    }
}
