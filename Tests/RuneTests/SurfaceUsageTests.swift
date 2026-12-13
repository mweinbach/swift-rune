import Testing
@testable import Rune

@Suite("Automatic Metal drawable read access")
struct SurfaceUsageTests {
    private let all: SurfaceUsage = [.renderAttachment, .copySource, .copyDestination, .textureBinding]
    private let viewport = SIMD2<UInt32>(200, 120)

    private func instance(_ kind: Float, _ value: Float = 0, rect: SIMD4<Float> = SIMD4(20, 20, 60, 40))
        -> RenderInstance {
        var item = RenderInstance()
        item.rect = rect
        item.params = SIMD4(value, kind, 0, 0)
        return item
    }

    @Test func initialUsageOmitsBothCopiesOnlyOnMetal() {
        for bits in 0..<16 {
            let caps = SurfaceUsage(rawValue: UInt8(bits))
            let metal = initialSurfaceUsage(capabilities: caps, metal: true)
            let other = initialSurfaceUsage(capabilities: caps, metal: false)
            #expect(metal == .renderAttachment)
            #expect(other.contains(.renderAttachment))
            #expect(!other.contains(.textureBinding))
            #expect(other.contains(.copySource) == caps.contains(.copySource))
            #expect(other.contains(.copyDestination) == caps.contains(.copyDestination))
        }
    }

    @Test func blurSamplingMarginAndEffectHooksDetermineReadAccess() {
        let rect = instance(KIND_RECT)
        let blur = instance(KIND_BACKDROP_BLUR, 8)
        let edge = instance(KIND_BACKDROP_BLUR, 8, rect: SIMD4(210, 10, 60, 40))
        let far = instance(KIND_BACKDROP_BLUR, 4, rect: SIMD4(500, 500, 60, 40))
        let invalid = instance(KIND_BACKDROP_BLUR, .nan)
        let invalidBox = instance(KIND_BACKDROP_BLUR, 8, rect: SIMD4(.infinity, 0, 10, 10))
        #expect(!instancesNeedBackdropCopy([], viewport: viewport, hasCompositor: true))
        #expect(!instancesNeedBackdropCopy([rect, far, invalid, invalidBox], viewport: viewport, hasCompositor: true))
        #expect(instancesNeedBackdropCopy([rect, blur], viewport: viewport, hasCompositor: false))
        #expect(instancesNeedBackdropCopy([edge], viewport: viewport, hasCompositor: false))
        #expect(!instancesNeedBackdropCopy([blur], viewport: .zero, hasCompositor: true))
        let readEffect = instance(KIND_EFFECT, 1)
        #expect(!instancesNeedBackdropCopy([instance(KIND_EFFECT)], viewport: viewport, hasCompositor: true))
        #expect(!instancesNeedBackdropCopy([readEffect], viewport: viewport, hasCompositor: false))
        #expect(instancesNeedBackdropCopy([readEffect], viewport: viewport, hasCompositor: true))
    }

    @Test func capturesNeedReadsExceptWhenUsingAnIntermediateAlphaPass() {
        for n in 0..<8 {
            let blur = n & 1 != 0, captures = n & 2 != 0, alpha = n & 4 != 0
            let instances = [blur ? instance(KIND_BACKDROP_BLUR, 6) : instance(KIND_RECT)]
            let needed = frameNeedsDrawableCopySrc(instances, viewport: viewport, hasCompositor: false,
                                                   hasPendingCaptures: captures, hasAlphaPass: alpha)
            #expect(needed == (!alpha && (captures || blur)))
        }
    }

    @Test func steadyStateNeverReconfiguresAndCooldownCountsSixtySuccessfulFrames() {
        var state = MetalCopySrc.framebufferOnly
        for _ in 0..<400 {
            #expect(state.step(.preAcquire(needed: false)) == nil)
            #expect(state.step(.postStep(needed: false)) == nil)
            state.notePresented(used: false)
            #expect(state == .framebufferOnly)
        }
        #expect(state.needsPreAcquireCheck && state.needsPostStepCheck && !state.tracksPresented)
        #expect(state.step(.preAcquire(needed: true)) == .enableCopySrc)
        state.notePresented(used: true)
        #expect(state == .active)
        #expect(!state.needsPreAcquireCheck && !state.needsPostStepCheck && state.tracksPresented)
        for i in 1..<60 {
            #expect(state.step(.preAcquire(needed: false)) == nil)
            #expect(state.step(.postStep(needed: false)) == nil)
            state.notePresented(used: false)
            #expect(state == .cooldown(idleFrames: i))
        }
        state.notePresented(used: false)
        #expect(state == .pendingDowngrade)
        #expect(state.hasCopySrc && state.needsPreAcquireCheck && !state.tracksPresented)
        #expect(state.step(.postStep(needed: false)) == nil)
        #expect(state.step(.preAcquire(needed: false)) == .disableCopySrc)
        #expect(!state.hasCopySrc)
    }

    @Test func cooldownResetsAndRenewedDemandCancelsPendingDowngrade() {
        var state = MetalCopySrc.framebufferOnly
        #expect(state.step(.postStep(needed: true)) == .enableCopySrc)
        for event in [MetalCopySrcEvent.preAcquire(needed: true), .postStep(needed: true), .framePresented(used: true)] {
            for idle in [15, 60] {
                for _ in 0..<idle { state.notePresented(used: false) }
                #expect(state.step(event) == nil)
                #expect(state == .active)
                #expect(state.usage == [.renderAttachment, .copySource])
            }
        }
        state.reset()
        #expect(state == .framebufferOnly)
    }

    @Test func configureFailureRollsBackAndUnsupportedStopsRetrying() {
        enum Failure: Error { case device }
        var usage = SurfaceUsage.renderAttachment
        var state = MetalCopySrc.active
        do {
            _ = try state.apply(.enableCopySrc, usage: &usage, supported: { all }) { _ in throw Failure.device }
            Issue.record("Enable failure should reach the caller")
        } catch {}
        #expect(usage == .renderAttachment && state == .framebufferOnly)
        state.step(.preAcquire(needed: true))
        let ok = state.apply(.enableCopySrc, usage: &usage, supported: { [] }) { _ in
            Issue.record("A device without copy support cannot apply that configuration")
        }
        #expect(!ok && state == .unsupported)
        #expect(state.step(.preAcquire(needed: true)) == nil)
        #expect(state.step(.postStep(needed: true)) == nil)
        state.reset()
        state.step(.preAcquire(needed: true))
        _ = state.apply(.enableCopySrc, usage: &usage, supported: { all }) { _ in }
        do {
            _ = try state.apply(.disableCopySrc, usage: &usage, supported: { [] }) { _ in throw Failure.device }
            Issue.record("Disable failure should reach the caller")
        } catch {}
        #expect(usage == [.renderAttachment, .copySource, .textureBinding])
        #expect(state == .active)
    }

    @Test func enablingQueriesTextureBindingOnlyWhenAdvertisedAndDisablingNeverQueries() {
        for caps in [SurfaceUsage.copySource, all] {
            var usage = SurfaceUsage.renderAttachment
            var state = MetalCopySrc.active
            var applied: [SurfaceUsage] = []
            let added = state.apply(.enableCopySrc, usage: &usage, supported: { caps }) { applied.append($0) }
            #expect(added && applied == [usage])
            #expect(usage.contains(.textureBinding) == caps.contains(.textureBinding))
            #expect(usage.contains(.copySource) && !usage.contains(.copyDestination))
            let same = state.apply(.enableCopySrc, usage: &usage, supported: { caps }) { applied.append($0) }
            #expect(!same)
            let removed = state.apply(.disableCopySrc, usage: &usage, supported: {
                Issue.record("Downgrade should not query capabilities")
                return []
            }) { applied.append($0) }
            #expect(removed && applied.count == 2 && usage == .renderAttachment)
        }
    }
}
