// Embedded hosts present separately from the ordinary window event loop.
import Testing
@testable import Rune

@Suite("Post-close trim on embedded surfaces")
struct EmbeddedColdTrimTests {
    private enum Failure: Error { case draw }

    private func makeLayer() throws -> LayerHost<Bool> {
        let spec = AppSpec(size: Vec2(80, 60), state: true) { open, _ in
            el().sizeFull().bg(open ? .black : .white)
        }
        let config = EmbedHostConfig(initialSize: spec.size)
        #if canImport(Metal) && canImport(QuartzCore)
        return try LayerHost(spec: spec, scale: 1, config: config)
        #else
        return LayerHost(spec: spec, scale: 1, config: config)
        #endif
    }

    @Test func failedDrawAndMissingDrawableWaitForTheClosingFrame() throws {
        let host = try makeLayer()
        _ = host.frame(at: 0)
        host.update { open, tx in
            open = false
            tx.instant()
            tx.requestColdTrim()
            tx.requestColdTrim()
        }
        var released = 0
        func attempt(_ time: Double, _ outcome: EmbedPresentation) -> EmbedFrame {
            host.evaluateFrame(at: time, presenter: host, forceRedraw: true, releaseSpare: {
                released += 1
                #expect(!host.runtime.companions.coldTrim)
            }) { _ in
                _ = host.runtime.frame(at: time)
                return outcome
            }
        }

        #expect(!attempt(0.1, .missed(.timeout, stepped: true)).drew)
        #expect(released == 0)
        #expect(host.runtime.companions.coldTrim)
        do {
            _ = try host.evaluateFrame(at: 0.2, presenter: host, forceRedraw: true, releaseSpare: {
                released += 1
            }) { _ in
                _ = host.runtime.frame(at: 0.2)
                throw Failure.draw
            }
            Issue.record("The host swallowed a renderer error")
        } catch Failure.draw {}
        #expect(host.runtime.companions.coldTrim && released == 0)
        #expect(attempt(0.3, .presented).drew)
        #expect(released == 1)
        #expect(attempt(0.4, .presented).drew)
        #expect(released == 1)
    }

    @Test func newChangesWhileSubmittingWaitForTheirOwnPresentation() throws {
        let host = try makeLayer()
        _ = host.frame(at: 0)
        var released = 0
        _ = host.evaluateFrame(at: 0.1, presenter: host, forceRedraw: true, releaseSpare: {
            released += 1
        }) { _ in
            _ = host.runtime.frame(at: 0.1)
            host.update { open, tx in
                open = false
                tx.requestColdTrim()
            }
            return .presented
        }
        #expect(released == 0 && host.runtime.companions.coldTrim)
        #expect(host.frame(at: 0.2).drew)
        #expect(!host.runtime.companions.coldTrim)
    }

    @MainActor @Test func androidDefersOnlyNativeSubmissionsUntilSwap() throws {
        let spec = AppSpec(size: Vec2(80, 60), state: true) { open, _ in
            el().sizeFull().bg(open ? .black : .white)
        }
        let host = AndroidSurfaceHost(spec: spec, clock: { 0.1 })
        defer { host.dispose() }
        let runtime = host.runtime
        runtime.update { open, tx in
            open = false
            tx.requestColdTrim()
        }
        #expect(try host.stepFrame(width: 80, height: 60, density: 1, isDark: false) == .skipped)
        #expect(runtime.companions.coldTrim)
        host.attachToWindow()
        host.setVisible(true)
        host.surfaceCreated(width: 80, height: 60)
        do {
            _ = try host.stepFrame(width: 80, height: 60, density: 1, isDark: false) { _, _ in
                throw Failure.draw
            }
            Issue.record("The surface swallowed a failed draw")
        } catch Failure.draw {}
        #expect(runtime.companions.coldTrim)
        for _ in 0..<2 {
            // A failed EGL swap has no completion callback. The retry must
            // still see the original request.
            _ = try host.stepFrame(width: 80, height: 60, density: 1, isDark: false,
                                   awaitingSwap: true, draw: nil)
            #expect(runtime.companions.coldTrim)
        }
        var released = 0
        runtime.finishEmbeddedColdTrim { released += 1 }
        runtime.finishEmbeddedColdTrim { released += 1 }
        #expect(released == 1)
        runtime.update { _, tx in tx.requestColdTrim() }
        _ = try host.stepFrame(width: 80, height: 60, density: 1, isDark: false)
        #expect(!runtime.companions.coldTrim)
    }
}
