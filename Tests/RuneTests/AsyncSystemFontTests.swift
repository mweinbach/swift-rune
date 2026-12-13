import Foundation
import Testing
@testable import Rune

@Suite("Live-window font fallback scheduling")
struct AsyncSystemFontTests {
    @Test func headlessIsSynchronous() {
        let system = TextSystem()
        let runtime = Runtime(state: 0, viewport: Vec2(220, 100), textSystem: system) { _, _ in text("snow ☃ 漢") }
        #expect(!system.asyncFallbacksEnabled)
        _ = runtime.frame(at: 0)
        #expect(!system.asyncFallbacksReady)
        #expect(!system.followAsyncFallbacks())
    }

    #if !os(WASI)
    private func live() -> Runtime<Int> {
        let family = "RuneAsyncFontProbe-" + UUID().uuidString
        let rt = Runtime(state: 0, viewport: Vec2(300, 120), pixelScale: 1) { _, _ in
            text("probe").font(TextStyle(size: 14, family: .custom(family)))
        }
        rt.enableAsyncSystemFallbacks()
        return rt
    }

    @Test func workerPublishesToLatestWakerAndNextFrameDrains() {
        guard systemFontsEnabled() else { return }
        let rt = live()
        let old = DispatchSemaphore(value: 0)
        let replacement = DispatchSemaphore(value: 0)
        rt.setLiveWaker { old.signal() }
        rt.setLiveWaker { replacement.signal() }
        #expect(rt.textSystem.asyncFallbacksEnabled)
        _ = rt.frame(at: 0)
        #expect(replacement.wait(timeout: .now() + 5) == .success)
        #expect(old.wait(timeout: .now()) == .timedOut)
        #expect(rt.livePending)
        #expect(rt.textSystem.asyncFallbacksReady)
        #expect(rt.hasPendingCommit)
        _ = rt.frame(at: 0.1)
        #expect(!rt.textSystem.asyncFallbacksReady)
        #expect(!rt.hasPendingCommit)
        #expect(!rt.livePending)
        #expect(rt.nextWakeDeadline == nil)
    }

    @Test func readyWorkBlocksRestAndWakesAReplacedHandler() {
        guard systemFontsEnabled() else { return }
        let rt = live()
        let old = DispatchSemaphore(value: 0)
        let current = DispatchSemaphore(value: 0)
        rt.setLiveWaker { old.signal() }
        _ = rt.frame(at: 0)
        #expect(old.wait(timeout: .now() + 5) == .success)
        _ = rt.takeParityLivePending()
        #expect(!rt.livePending)
        #expect(rt.textSystem.asyncFallbacksReady)
        #expect(!rt.rests())
        rt.setLiveWaker { current.signal() }
        #expect(current.wait(timeout: .now() + 1) == .success)
        #expect(rt.livePending)
        _ = rt.frame(at: 0.1)
        #expect(!rt.textSystem.asyncFallbacksReady)
        #expect(!rt.livePending)
    }

    @Test func privateCollectionWithDisabledSystemFontsNeverQueriesHost() {
        let system = TextSystem(config: FontConfig().systemFonts(false))
        let wake = DispatchSemaphore(value: 0)
        system.setAsyncFallbackWaker { wake.signal() }
        _ = system.measure("probe", style: TextStyle(size: 14, family: .custom("Test-private-family")),
                           maxWidth: nil, pixelScale: 1)
        #expect(!system.asyncFallbacksReady)
        #expect(system.asyncSystemFonts.pendingFamilies.isEmpty)
        #expect(wake.wait(timeout: .now()) == .timedOut)
        system.setAsyncFallbackWaker(nil)
        #expect(!system.asyncFallbacksEnabled)
    }
    #endif
}
