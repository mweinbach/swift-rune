#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Testing
@testable import Rune

@Suite("Live subpixel pipeline preparation")
struct OutlinePipelineBuildTests {
    @Test func pollStaysNonblockingAndCaptureCanJoinTheSingleBuild() throws {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let awakened = DispatchSemaphore(value: 0)
        let wake = Waker { awakened.signal() }
        defer { withExtendedLifetime(wake) {} }
        let job = OutlinePipelineBuild<Int>(wake: wake) {
            started.signal()
            release.wait()
            return 63
        }
        #expect(started.wait(timeout: .now() + 5) == .success)
        #expect(job.take() == nil)
        release.signal()
        let result = try #require(job.take(wait: true))
        #expect(try result.get() == 63)
        #expect(awakened.wait(timeout: .now() + 5) == .success)
        #expect(awakened.wait(timeout: .now()) == .timedOut)
        #expect(job.take() == nil)
    }

    @Test func cancelledBuildDropsBothTheWakeAndItsResult() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let awakened = DispatchSemaphore(value: 0)
        let wake = Waker { awakened.signal() }
        defer { withExtendedLifetime(wake) {} }
        let job = OutlinePipelineBuild<Int>(wake: wake) {
            started.signal()
            release.wait()
            return 41
        }
        #expect(started.wait(timeout: .now() + 5) == .success)
        job.cancel()
        release.signal()
        #expect(job.take(wait: true) == nil)
        #expect(awakened.wait(timeout: .now()) == .timedOut)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test @MainActor func synchronousCaptureDrainsAnyPendingDriverLink() throws {
        try withTestGLTarget { gl, capture in
            let atlas = GlyphAtlas(width: 64, height: 64)
            atlas.withOutlineStore {
                $0.setSupport(.unavailable)
                $0.setMaxTextureRows(1)
            }
            gl.attachText(atlas)
            #expect(atlas.withOutlineStore { $0.support } == .untried)
            #expect(atlas.withOutlineStore { $0.maxTextureRows } == min(gl.gpuLimits.maxTextureDimension2D, OutlineStore.maxRows))
            let awakened = DispatchSemaphore(value: 0)
            let wake = Waker { awakened.signal() }
            defer { withExtendedLifetime(wake) {} }
            #expect(gl.uberShader == "classic")
            let first = gl.prepareOutlineText(lcd: true, wake: wake)
            #expect(first.outlines)
            gl.attachText(atlas)
            #expect(atlas.withOutlineStore { $0.support } == .drawn)
            #expect(gl.uberShader == "windfoil (compiled)")
            if gl.asyncPipelinesPending {
                #expect(!first.lcd)
                #expect(awakened.wait(timeout: .now() + 5) == .success)
                #expect(gl.takeElementShaderRefresh())
                #expect(!gl.takeElementShaderRefresh())
            }
            let final = gl.prepareOutlineText(lcd: true)
            #expect(final.outlines && !gl.asyncPipelinesPending)
            #expect(final.lcd || gl.outlineDiagnostic != nil)
            let frame = try CpuBootOutlineTests.frame(mode: 2, lcd: true, layer: false)
            let output = try capture(frame.width, frame.height) { try gl.draw(frame) }
            var expected = CpuBootTarget(width: frame.width, height: frame.height)
            _ = try CpuBoot.paint(CpuBootScene(frame: frame, lcd: final.lcd), into: &expected, threads: 1)
            let worst = zip(expected.toRGBA8Tight(), output.rgba).reduce(0) {
                max($0, abs(Int($1.0) - Int($1.1)))
            }
            #expect(worst <= 2)
        }
    }

    @Test @MainActor func hotReloadRetiresAPendingLinkAndCanCompileAgain() throws {
        try withTestGLTarget { gl, _ in
            let wake = Waker()
            try gl.prepareFrameProgram()
            #expect(gl.uberShader == "classic")
            let first = gl.prepareOutlineText(lcd: true, wake: wake)
            #expect(first.outlines)
            #expect(gl.uberShader == "windfoil (compiled)")
            try gl.reloadShaders()
            #expect(gl.uberShader == "classic")
            #expect(!gl.asyncPipelinesPending)
            #expect(gl.prepareOutlineText(lcd: true).outlines)
            #expect(!gl.asyncPipelinesPending)
        }
    }

    @Test @MainActor func refusingOnlyLCDKeepsGrayOutlinesAndAvoidsRetry() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        var loads = 0
        let gl = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES) { name in
            let source = try PortableGLRenderer.bundledShader(name)
            guard name == "outline.frag" else { return source }
            loads += 1
            return "#ifdef RUNE_OUTLINE_LCD\n#error intentional LCD failure\n#endif\n" + source
        }
        defer { gl.close() }
        let wake = Waker()
        let first = gl.prepareOutlineText(lcd: true, wake: wake)
        #expect(first.outlines && !first.lcd)
        let drained = gl.prepareOutlineText(lcd: true)
        #expect(drained.outlines && !drained.lcd)
        #expect(!gl.asyncPipelinesPending && gl.outlineDiagnostic != nil)
        #expect(gl.uberShader == "windfoil (compiled)")
        for _ in 0..<3 {
            #expect(!gl.prepareOutlineText(lcd: true, wake: wake).lcd)
        }
        #expect(loads == 2)
        let frame = try CpuBootOutlineTests.frame(mode: 2, lcd: true, layer: false)
        let output = try context.withFramebuffer(width: frame.width, height: frame.height) { try gl.draw(frame) }
        var expected = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame, lcd: false), into: &expected, threads: 1)
        let worst = zip(expected.toRGBA8Tight(), output.rgba).reduce(0) {
            max($0, abs(Int($1.0) - Int($1.1)))
        }
        #expect(worst <= 2)
    }
    #endif
}
#endif
