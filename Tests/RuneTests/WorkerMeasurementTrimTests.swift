import Testing
@testable import Rune

@Suite("Thread-local measurement cache maintenance")
struct WorkerMeasurementTrimTests {
    @Test func localSweepsRetainOnlyMostRecentMeasurementWindow() throws {
        TextMeasure.rest()
        defer { TextMeasure.rest() }
        let worker = ThreadTextMeasurer.current
        let font = TextStyle(size: 13)
        for index in 0..<255 { _ = TextMeasure.measure("worker item \(index)", style: font) }
        let system = try #require(worker.fallbackStorage)
        #expect(worker.fallbackCalls == 255)
        #expect(system.cachedShapedTextCount == 255)
        _ = TextMeasure.currentFontEpoch
        _ = TextMeasure.activeMeasurer()
        #expect(worker.fallbackCalls == 255)
        _ = TextMeasure.measure("worker item 255", style: font)
        #expect(worker.fallbackCalls == 256)
        #expect(system.cachedShapedTextCount == 65)
        #expect(worker.fallbackStorage === system)
        for index in 256..<512 { _ = TextMeasure.measure("worker item \(index)", style: font) }
        #expect(worker.fallbackCalls == 512)
        #expect(system.cachedShapedTextCount == 65)
        #expect(worker.fallbackStorage === system)
    }

    @Test func lentWindowAndReentrantMeasurementHaveIndependentLifetimes() throws {
        let window = TextSystem()
        TextMeasure.rest()
        defer { TextMeasure.rest() }
        let worker = ThreadTextMeasurer.current
        let font = TextStyle(size: 14)
        TextMeasure.withLentSystem(window) {
            _ = TextMeasure.advance("window", style: font)
            #expect(worker.fallbackCalls == 0 && worker.fallbackStorage == nil)
        }
        worker.withSystem { fallback in
            _ = TextMeasure.measure("nested", style: font)
            #expect(worker.fallbackCalls == 1)
            #expect(worker.fallbackStorage === fallback)
            window.trimUnused()
            #expect(worker.fallbackStorage === fallback)
        }
        #expect(worker.fallbackCalls == 1)
        window.trimUnused()
        #expect(worker.fallbackCalls == 0 && worker.fallbackStorage == nil)
        _ = TextMeasure.measure("after sweep", style: font)
        #expect(worker.fallbackCalls == 1)
        window.rest()
        #expect(worker.fallbackCalls == 0 && worker.fallbackStorage == nil)
    }
}
