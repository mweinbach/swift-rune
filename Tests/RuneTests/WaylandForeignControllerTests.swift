import Testing
@testable import Rune

struct WaylandForeignControllerTests {
    private struct Driver: WaylandForeignExporterDriver {
        var unavailable: Set<UInt> = []
        var attempts: [UInt] = []
        var surfaces: [UInt] = []
        var handles: [Int: String] = [:]
        var disarmed: [UInt] = []
        var destroyed: [Int] = []
        var closed: [UInt] = []
        var failed = false

        mutating func openDisplay(_ displayKey: UInt) -> Bool {
            attempts.append(displayKey)
            return !unavailable.contains(displayKey)
        }

        mutating func exportToplevel(displayKey: UInt, surfaceKey: UInt) -> Int? {
            surfaces.append(surfaceKey)
            return surfaces.count
        }

        mutating func takeHandle(displayKey: UInt, exportedId: Int) -> String? {
            handles.removeValue(forKey: exportedId)
        }

        mutating func destroyExported(displayKey: UInt, exportedId: Int, flush: Bool) {
            destroyed.append(exportedId)
        }

        mutating func closeDisplay(_ key: UInt) { closed.append(key) }
        mutating func disarmDisplay(_ key: UInt) { disarmed.append(key) }
        func displayFailed(_ key: UInt) -> Bool { failed }
    }

    @Test func unavailableIsCachedAcrossSurfacesAndClearedForTheNextDisplay() {
        var cache = WaylandForeignDisplayCache(driver: Driver(unavailable: [10]))
        for surface: UInt in [1, 2, 1] {
            cache.windowFocus(displayKey: 10, surfaceKey: surface, focused: true)
            #expect(cache.parentHandle() == nil)
            cache.windowHidden(surfaceKey: surface)
        }
        #expect(cache.driver.attempts == [10])
        #expect(cache.driver.surfaces.isEmpty && !cache.isDisplayDead(10))
        cache.shutdown()
        cache.driver.unavailable.remove(10)
        cache.windowFocus(displayKey: 10, surfaceKey: 2, focused: true)
        #expect(cache.driver.attempts == [10, 10])
        #expect(cache.driver.surfaces == [2])
        cache.shutdown()
        #expect(cache.driver.closed == [10])
    }

    @Test func focusRoutesPerSurfaceAcrossLateRepliesAndReopen() {
        var cache = WaylandForeignDisplayCache(driver: Driver())
        cache.windowFocus(displayKey: 10, surfaceKey: 1, focused: true)
        cache.windowFocus(displayKey: 10, surfaceKey: 2, focused: true)
        cache.windowFocus(displayKey: 10, surfaceKey: 1, focused: false)
        cache.driver.handles[1] = "first"
        #expect(cache.parentHandle() == nil)
        cache.driver.handles[2] = "second"
        #expect(cache.parentHandle() == "second")
        cache.windowFocus(displayKey: 10, surfaceKey: 1, focused: true)
        #expect(cache.parentHandle() == "first")
        cache.windowHidden(surfaceKey: 1)
        cache.driver.handles[1] = "stale"
        cache.windowFocus(displayKey: 10, surfaceKey: 1, focused: true)
        #expect(cache.parentHandle() == nil)
        #expect(cache.driver.attempts == [10])
        #expect(cache.driver.surfaces == [1, 2, 1])
        cache.shutdown()
        #expect(cache.driver.destroyed.sorted() == [1, 2, 3])
        #expect(cache.driver.closed == [10])
    }

    @Test func deadDisplayImmediatelyDisarmsPendingAndCachedRoutes() {
        var cache = WaylandForeignDisplayCache(driver: Driver())
        cache.windowFocus(displayKey: 10, surfaceKey: 1, focused: true)
        cache.windowFocus(displayKey: 10, surfaceKey: 2, focused: true)
        cache.driver.handles[2] = "issued"
        #expect(cache.parentHandle() == "issued")
        cache.markDisplayDead(10)
        cache.markDisplayDead(10)
        #expect(cache.isDisplayDead(10))
        #expect(cache.parentHandle() == nil)
        cache.windowHidden(surfaceKey: 2)
        cache.windowFocus(displayKey: 10, surfaceKey: 3, focused: true)
        #expect(cache.driver.surfaces == [1, 2])
        cache.shutdown()
        #expect(!cache.isDisplayDead(10))
        #expect(cache.cachedDisplayCount == 0 && cache.activeExportCount == 0)
        #expect(cache.driver.disarmed == [10])
        #expect(cache.driver.closed.isEmpty && cache.driver.destroyed.isEmpty)
        cache.windowFocus(displayKey: 10, surfaceKey: 3, focused: true)
        cache.driver.handles[3] = "live-again"
        #expect(cache.parentHandle() == "live-again")
        cache.driver.failed = true
        #expect(cache.parentHandle() == nil)
        #expect(cache.isDisplayDead(10))
        cache.shutdown()
        #expect(cache.driver.disarmed == [10, 10])
    }
}
