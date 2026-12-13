import Foundation
import Testing
@testable import Rune

@Suite("Shader validation during GPU startup")
struct ShaderSetupTests {
    @Test func scopesPrioritizeMemoryAndUnwindEvenWhenLinkingThrows() throws {
        let stack = GpuErrorScopeStack()
        let outer = stack.push(.validation)
        let expected = ShaderError(kind: .outOfMemory,
                                   message: "the GPU ran out of memory building Rune's shader: Out of Memory: resources")
        #expect(throws: expected) {
            try stack.checkedSync {
                #expect(stack.capture(.validation, message: "missing binding"))
                #expect(stack.capture(.internal, message: "link"))
                #expect(stack.capture(.outOfMemory, message: "resources"))
                throw SurfaceSetupError.unsupported("driver aborted")
            }
        }
        #expect(stack.depth == 1)
        #expect(stack.pop(outer) == nil)
        #expect(stack.depth == 0)
        #expect(try stack.checkedSync { 42 } == 42)
        let original = SurfaceSetupError.deviceLost("driver lost during build")
        #expect(throws: original) { try stack.checkedSync { throw original } }
        #expect(stack.depth == 0)
    }

    @Test func resolveScopeAfterHandoverWakesCurrentCallbackWithAnswerAlreadyAvailable() throws {
        final class WakeProbe: @unchecked Sendable {
            let lock = NSLock()
            private var events: [String] = []
            func note(_ name: String) { lock.withLock { events.append(name) } }
            var calls: [String] { lock.withLock { events } }
        }
        let log = WakeProbe()
        let wake = Waker { log.note("old") }
        var completed: (@Sendable (String?) -> Void)?
        let slot = UberCheckAnswer.popScopeAnswer(wake: wake) { completed = $0 }
        var check = UberCheck.ready
        var sequence: UInt64 = 0
        check.step(nextSeq: &sequence, event: .started(slot))
        #expect(!check.hasAnswer)
        wake.setCallback {
            log.note(slot.hasAnswer ? "current" : "early")
            wake.setCallback { log.note("next") }
        }
        let finish = try #require(completed)
        finish("missing symbol")
        #expect(log.calls == ["current"])
        #expect(check.hasAnswer)
        let event = try #require(check.pollAnswered())
        #expect(!check.hasAnswer)
        #expect(check.step(nextSeq: &sequence, event: event) == [.fail("missing symbol")])
        #expect(check.failedReason == "missing symbol")
        let immediate = UberCheckAnswer.popScopeAnswer(wake: wake) { $0(nil) }
        #expect(immediate.hasAnswer)
        #expect(immediate.take().error == nil)
        #expect(log.calls == ["current", "next"])
    }

    #if DEBUG
    @Test func refusalOverridesAreScopedAndRestoreTheOuterStateOnThrow() {
        let stop = SurfaceSetupError.unsupported("cancelled")
        #expect(throws: stop) {
            try ShaderRefusal.$classic.withValue(true) {
                #expect(ShaderRefusal.classic && !ShaderRefusal.windfoil)
                ShaderRefusal.withUberShadersRefused(false) {
                    #expect(!ShaderRefusal.classic && !ShaderRefusal.windfoil)
                }
                #expect(ShaderRefusal.classic && !ShaderRefusal.windfoil)
                try ShaderRefusal.withUberShadersRefused(true) {
                    #expect(ShaderRefusal.classic && ShaderRefusal.windfoil)
                    throw stop
                }
            }
        }
        #expect(!ShaderRefusal.classic && !ShaderRefusal.windfoil)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor
    @Test func glShaderRejectionReleasesTheContextBeforeBackendRetry() throws {
        var attempts: [Int] = []
        weak var previous: OffscreenGLContext?
        let result: [UInt8] = try SurfaceSetupPolicy.trySetup(
            instance: 0, policy: .pinned, presented: false,
            makeSurface: { _ in
                #expect(previous == nil)
                let context = try OffscreenGLContext()
                previous = context
                return context
            },
            pick: { instance, _ in instance }, enumerate: { _ in [] },
            describe: { _, _, i in GpuFallbackCandidate(index: i, name: "GL device", backend: "GL") },
            create: { $0 },
            setup: { index, context in
                attempts.append(index)
                let renderer = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
                defer { renderer.close() }
                do {
                    try ShaderRefusal.$classic.withValue(index == 0) { try renderer.prepareFrameProgram() }
                } catch {
                    throw ShaderError(kind: .rejected, message: String(describing: error))
                }
                let outline = ShaderRefusal.$windfoil.withValue(true) { renderer.prepareOutlineText(lcd: false) }
                #expect(!outline.outlines)
                let frame = RenderFrame(width: 3, height: 2, srgbBlend: true, clearColor: SIMD4(0, 1, 0, 1))
                return try context.withFramebuffer(width: 3, height: 2) { try renderer.draw(frame) }.rgba
            },
            fallbackInstance: { _, canWiden, error in
                #expect(!canWiden)
                #expect(error.kind == .shaderRejected)
                #expect(!error.message.isEmpty)
                return (.switchBackend, 1)
            })
        #expect(attempts == [0, 1])
        #expect(result == Array(repeating: [0, 255, 0, 255], count: 6).flatMap { $0 })
        #expect(previous == nil)
    }
    #endif
    #endif
}
