import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Resting window draw reuse")
struct SettledWindowFrameTests {
    private let bounds = SIMD4<Float>(0, 0, 64, 48)
    private func basic() -> RenderFrame {
        RenderFrame(width: 64, height: 48, instances: [RenderInstance(rect: bounds, fill: [1, 1, 1, 1])], marks: [0])
    }

    @Test func replacementAndCompositionModeInvalidateAnIdenticalFrame() throws {
        let frame = basic()
        let surface = PresentedSurface(swap: 1)
        let base = try #require(SettledWindowFrame(frame, scale: 1, surface: surface))
        #expect(base.matchesSurface(.init(swap: 1, corners: -0.0)))
        for other in [PresentedSurface(swap: 2), .init(swap: 1, hasAlpha: true), .init(swap: 1, format: 2),
                      .init(swap: 1, corners: 12), .init(swap: 1, alphaMode: .premultiplied)] {
            #expect(!base.matchesSurface(other))
            #expect(base != SettledWindowFrame(frame, scale: 1, surface: other))
        }
        #expect(base != SettledWindowFrame(frame, scale: 1, windowScale: 2, surface: surface))
        #expect(base != SettledWindowFrame(frame, scale: 2, surface: surface))
        #expect(base != SettledWindowFrame(frame, scale: 1, transparent: true, surface: surface))
        #expect(base != SettledWindowFrame(frame, scale: 1, surface: surface, glyphResets: 1))
        #expect(SettledWindowFrame(frame, scale: 1, composed: true) == nil)
        var invalid = frame
        invalid.marks = [7]
        #expect(SettledWindowFrame(invalid, scale: 1) == nil)
        invalid = frame
        invalid.instances[0].params.y = KIND_EFFECT
        #expect(SettledWindowFrame(invalid, scale: 1) == nil)
        invalid = frame
        invalid.elidedLayers = [(0, 12, 99)]
        #expect(SettledWindowFrame(invalid, scale: 1) == nil)
    }

    @Test func packedFloatsAndAtlasReceipts() throws {
        var frame = basic()
        let packed = Float(bitPattern: 0xffc0_0001)
        frame.instances[0].uv.x = packed
        frame.fadeStops = SIMD2(packed, -0.0)
        frame.imagePages = [RGBA8Atlas(width: 1, height: 1, texels: [1, 2, 3, 4])]
        frame.glyphPages = [R8Atlas(width: 1, height: 1, texels: [200])]
        let base = try #require(SettledWindowFrame(frame, scale: 1))
        var copy = frame
        copy.fadeStops.y = 0
        copy.instances[0].uv.x = packed
        #expect(base == SettledWindowFrame(copy, scale: 1))
        func changed(_ alter: (inout RenderFrame) -> Void) {
            var copy = frame
            alter(&copy)
            #expect(base != SettledWindowFrame(copy, scale: 1))
        }
        changed { $0.instances[0].uv.x = Float(bitPattern: 0xffc0_0002) }
        changed { $0.fadeStops.x = Float(bitPattern: 0xffc0_0002) }
        changed { $0.clearColor.x = 1 }
        changed { $0.srgbBlend = true }
        changed { $0.width += 1 }
        changed { $0.height += 1 }
        changed { $0.glyphRasterized += 1 }
        changed { $0.glyphGeneration += 1 }
        changed { $0.imageRevision += 1 }
        changed { $0.glyphPages[0].texels[0] = 201 }
        changed { $0.imagePages[0].texels[1] = 7 }
        frame.glyphPageRevisions = [12]
        frame.imagePageRevisions = [41]
        let receipted = try #require(SettledWindowFrame(frame, scale: 1))
        frame.imagePages[0].texels[0] = 9
        #expect(receipted != SettledWindowFrame(frame, scale: 1))
    }

    @Test func sharedSurfacePerDrawPlacementFilterAndFrameRevision() throws {
        let surface = NativeSurface()
        try surface.pushBytes(.synthetic(width: 8, height: 8, index: 1), frameId: 7)
        var frame = basic()
        let first = SurfaceDraw(surface: surface, beforeInstance: 0, rect: bounds)
        frame.surfaces = [first, first]
        let base = try #require(SettledWindowFrame(frame, scale: 1))
        func changed(_ alter: (inout SurfaceDraw) -> Void) {
            var copy = frame
            alter(&copy.surfaces[1])
            #expect(base != SettledWindowFrame(copy, scale: 1))
            #expect(base == SettledWindowFrame(frame, scale: 1))
        }
        changed { $0.place = SurfacePlace(anchor: (.start, .end)) }
        changed { $0.imageFilter = .nearest }
        changed { $0.fit = .fill }
        changed { $0.beforeInstance += 1 }
        changed { $0.opacity = 0.5 }
        changed { $0.rect.x += 1 }
        changed { $0.radii.y += 2 }
        changed { $0.clip.z = 13 }
        changed { $0.clipFade.y = 4 }
        changed { $0.fade.w = 1 }
        changed { $0.fadeOrigin.x += 1 }
        try surface.pushBytes(.synthetic(width: 8, height: 8, index: 2), frameId: 7)
        #expect(base != SettledWindowFrame(frame, scale: 1))
        let next = try #require(SettledWindowFrame(frame, scale: 1))
        surface.setMirrored(true)
        #expect(next != SettledWindowFrame(frame, scale: 1))
    }

    @Test func nativePlacementsAndMaterials() throws {
        let first = NativeView()
        let view = NativeViewDraw(id: NodeId(1), view: first, rect: bounds)
        var frame = basic()
        frame.materials = [MaterialDraw(id: 10, material: .menu,
            rect: MotionRect(left: 0, top: 0, right: 64, bottom: 48))]
        let base = try #require(SettledWindowFrame(frame, scale: 1, nativeViews: [view]))
        #expect(base == SettledWindowFrame(frame, scale: 1, nativeViews: [view]))
        #expect(base != SettledWindowFrame(frame, scale: 1))
        let other = NativeViewDraw(id: NodeId(1), view: first, rect: [0, 0, 64, 47])
        #expect(base != SettledWindowFrame(frame, scale: 1, nativeViews: [other]))
        func changed(_ alter: (inout MaterialDraw) -> Void) {
            var copy = frame
            alter(&copy.materials[0])
            #expect(base != SettledWindowFrame(copy, scale: 1, nativeViews: [view]))
        }
        changed { $0.id += 1 }
        changed { $0.material = .sidebar }
        changed { $0.blending = .withinWindow }
        changed { $0.radius = 10 }
        changed { $0.continuous = false }
        changed { $0.opacity = 0.5 }
        changed { $0.rect = MotionRect(left: 1, top: 0, right: 65, bottom: 48) }
    }

    @Test func independentShaderAndFilterState() throws {
        let packed = Float(bitPattern: 0xffc0_0001)
        var frame = basic()
        frame.elementShaders = [ElementShaderDraw(
            layerInstance: 0, spec: ShaderSpec("first"), logicalSize: [64, 48],
            elementRect: bounds, scale: 1, time: 0, params: [[packed, 0, 1, 2]], paramCount: 4)]
        let base = try #require(SettledWindowFrame(frame, scale: 1))
        var copy = frame
        copy.elementShaders[0].params[0].y = -0.0
        #expect(base == SettledWindowFrame(copy, scale: 1))
        func changed(_ alter: (inout ElementShaderDraw) -> Void) {
            var copy = frame
            alter(&copy.elementShaders[0])
            #expect(base != SettledWindowFrame(copy, scale: 1))
        }
        changed { $0.layerInstance = 1 }
        changed { $0.stateHash &+= 1 }
        changed { $0.spec = ShaderSpec("second") }
        changed { $0.paramCount = 3 }
        changed { $0.logicalSize.y += 1 }
        changed { $0.elementRect.w -= 1 }
        changed { $0.scale = 2 }
        changed { $0.time = 1 }
        changed { $0.params[0].x = Float(bitPattern: 0xffc0_0002) }
        frame.filters.layerMasks = [LayerMaskDraw(layerInstance: 0, boxRect: bounds, angle: 0, stops: [(0,0), (1,1)])]
        #expect(base != SettledWindowFrame(frame, scale: 1))
        frame.filters = FrameFilters()
        frame.filters.layerMotionBlurs = [try #require(LayerMotionBlurDraw(
            layerInstance: 0, boxRect: bounds, pivot: [32, 24], offset: [8, 0],
            linear: .zero, maxRadius: 8, smoothShutter: false))]
        #expect(base != SettledWindowFrame(frame, scale: 1))
    }

    @Test func unpacedSurfaceKeepsATimerWithoutForcingAnotherSwap() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(64, 48)) { _, _ in el().sizeFull().bg(.white) }
        runtime.setLiveVisible(true)
        let frame = runtime.renderFrame(at: 0)
        let settled = try #require(runtime.desktopRestingFrame(frame, surface: .init()))
        runtime.wakeAt(0.002)
        #expect(runtime.nextWakeDeadline(after: 0) == 0.002)
        #expect(runtime.desktopRestingFrame(frame, surface: .init()) == settled)
        #expect(runtime.canReuseWindowFrame(frame, wake: .timer))
        #expect(runtime.canReuseWindowFrame(frame, wake: .displayTick))
        #expect(!runtime.canReuseWindowFrame(frame, wake: .redraw))
        #expect(runtime.nextWakeDeadline(after: 0) == 0.002)
    }

    @Test func waitingCallbacksAndVisibilityAlwaysHavePriority() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(64, 48)) { _, _ in
            el().key("root").sizeFull().bg(.white)
        }
        runtime.setLiveVisible(true)
        runtime.setCaptureHosted(true)
        let frame = runtime.renderFrame(at: 0)
        let base = try #require(runtime.restingWindowFrame(frame))
        #expect(runtime.restingAppRuntimeEligible(frame))
        #expect(!runtime.canReuseWindowFrame(frame, wake: .redraw))
        runtime.setLiveVisible(false)
        #expect(!runtime.canReuseWindowFrame(frame, wake: .displayTick))
        #expect(!runtime.restingAppRuntimeEligible(frame))
        #expect(runtime.restingWindowFrame(frame) == nil)
        runtime.setLiveVisible(true)
        runtime.update { _, tx in tx.captureFrame { (_: inout Int, _, _) in } }
        #expect(runtime.restingWindowFrame(frame) == nil)
        #expect(!runtime.canReuseWindowFrame(frame, wake: .displayTick))
        #expect(runtime.takeFrameCaptures().count == 1)
        #expect(runtime.restingWindowFrame(frame) == base)
        runtime.update { _, tx in tx.afterPresented { (_: inout Int, _, _) in } }
        #expect(runtime.restingWindowFrame(frame) == nil)
        #expect(runtime.takeAfterPresented().count == 1)
        runtime.update { _, tx in tx.captureSubtree("root") { (_: inout Int, _, _) in } }
        #expect(runtime.hasPendingSubtreeCaptures)
        #expect(runtime.restingWindowFrame(frame) == nil)
    }

    @Test func visiblePixelsRejectOldFrameBeforeBuild() throws {
        let source = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 0, 0, 255])
        let runtime = Runtime(state: (), viewport: Vec2(64, 48)) { _, _ in
            el().sizeFull().pixels(source)
        }
        runtime.setLiveVisible(true)
        let old = runtime.renderFrame(at: 0)
        let base = try #require(runtime.restingWindowFrame(old))
        source.set(width: 1, height: 1, rgba: [0, 255, 0, 255])
        #expect(!runtime.allShownPixelsCurrent)
        #expect(runtime.restingWindowFrame(old) == nil)
        let changed = runtime.renderFrame(at: 0.1)
        #expect(runtime.allShownPixelsCurrent)
        #expect(runtime.restingWindowFrame(old) == nil)
        #expect(base != runtime.restingWindowFrame(changed))
    }
}
