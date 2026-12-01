import Foundation
import Testing
import RuneRef
#if canImport(Dispatch)
import Dispatch
#endif
#if canImport(Metal)
@preconcurrency import Metal
#endif
#if canImport(simd)
import simd
#endif
@testable import Rune

@Suite("Sync3086AppCenteredAndGpuComputeTests", .serialized)
struct Sync3086AppCenteredAndGpuComputeTests {
    private struct EmptyState: Sendable, Equatable {}

    private static func makeApp() -> App<EmptyState> {
        App<EmptyState>(
            title: "Settings",
            size: Vec2(540.0, 420.0),
            state: EmptyState()
        ) { _, _ in el() }
    }

    private static func samplePlacement(
        position: (Int32, Int32),
        contentSize: (UInt32, UInt32),
        scale: Double = 1.0,
        maximized: Bool = false,
        minimized: Bool = false,
        fullScreen: Bool = false
    ) -> WindowPlacement {
        WindowPlacement(
            position: position,
            contentSize: contentSize,
            scale: scale,
            maximized: maximized,
            minimized: minimized,
            fullScreen: fullScreen
        )
    }

    // MARK: - 1. App.centered() & AppWindowSpec.centered() (#3055, c52eab594)

    @Test("App.centered() and AppWindowSpec.centered() preserve default, precedence, and WindowCreationPlacement wiring")
    func centeredBuildersPreserveDefaultAndOverridePrecedence() {
        // Default does not opt into initial centering.
        let defaultApp = Self.makeApp()
        #expect(!defaultApp.isCentered)
        #expect(defaultApp.creationPlacement == .automatic)
        #expect(defaultApp.windowOptionsValue.position == nil)
        #expect(defaultApp.logicalPositionValue == nil)
        #expect(defaultApp.initialPlacementValue == nil)

        // App.centered() clears prior physical and logical positions, and survives later
        // windowOptions / configuredOptions without an explicit position.
        var optsWithPos = WindowOptions()
        optsWithPos.position = (10, 20)
        var transparentOpts = WindowOptions()
        transparentOpts.transparent = true
        var borderlessOpts = WindowOptions()
        borderlessOpts.borderless = true

        let centeredApp = Self.makeApp()
            .windowOptions(optsWithPos)
            .logicalPosition((100.0, 200.0))
            .centered()
            .windowOptions(transparentOpts)
            .configuredOptions(borderlessOpts.windows(.default))
        #expect(centeredApp.isCentered)
        #expect(centeredApp.creationPlacement == .centered)
        #expect(centeredApp.windowOptionsValue.position == nil)
        #expect(centeredApp.logicalPositionValue == nil)

        // App -> AppWindowSpec.fromApp preserves centered & WindowCreationPlacement.centered.
        let specFromApp = AppWindowSpec.fromApp("settings", centeredApp)
        #expect(specFromApp.isCentered)
        #expect(specFromApp.creationPlacement == .centered)
        #expect(specFromApp.options.position == nil)

        // Explicit options with position passed to AppWindowSpec(app:options:) supersedes centered.
        var overridePosOpts = WindowOptions()
        overridePosOpts.position = (9, 10)
        let overriddenSpec = AppWindowSpec(app: centeredApp, key: "override", options: overridePosOpts)
        #expect(!overriddenSpec.isCentered)
        #expect(overriddenSpec.creationPlacement == .physical(9, 10))
        #expect(overriddenSpec.options.position?.0 == 9)
        #expect(overriddenSpec.options.position?.1 == 10)

        // Later explicit physical position, logicalPosition, or windowPlacement supersedes centered.
        var laterPosOpts = WindowOptions()
        laterPosOpts.position = (30, 40)
        let phys = Self.makeApp()
            .centered()
            .windowOptions(laterPosOpts)
        #expect(!phys.isCentered)
        #expect(phys.creationPlacement == .physical(30, 40))
        #expect(phys.windowOptionsValue.position?.0 == 30)
        #expect(phys.windowOptionsValue.position?.1 == 40)

        let physConfigured = Self.makeApp()
            .centered()
            .configuredOptions(laterPosOpts.windows(.default))
        #expect(!physConfigured.isCentered)
        #expect(physConfigured.creationPlacement == .physical(30, 40))

        let logical = Self.makeApp()
            .centered()
            .logicalPosition((150.0, 120.0))
        #expect(!logical.isCentered)
        #expect(logical.creationPlacement == .logical(150.0, 120.0))
        #expect(logical.logicalPositionValue?.0 == 150.0)
        #expect(logical.logicalPositionValue?.1 == 120.0)

        let saved = Self.samplePlacement(position: (120, 80), contentSize: (900, 600))
        let restored = Self.makeApp()
            .centered()
            .windowPlacement(saved)
        #expect(!restored.isCentered)
        #expect(restored.creationPlacement == .restored(saved))
        #expect(restored.initialPlacementValue == saved)

        // Calling .centered() after .windowPlacement(saved) overrides the saved position while
        // preserving saved presentation state (e.g. maximized).
        let savedMax = Self.samplePlacement(
            position: (120, 80),
            contentSize: (900, 600),
            maximized: true
        )
        let overrideSaved = Self.makeApp()
            .windowPlacement(savedMax)
            .centered()
        #expect(overrideSaved.isCentered)
        #expect(overrideSaved.creationPlacement == .centered)
        #expect(overrideSaved.openAs == .maximized)

        // AppWindowSpec.centered() mirrors App.centered() and clears options.position.
        var pos56 = WindowOptions()
        pos56.position = (5, 6)
        var nonResizable = WindowOptions()
        nonResizable.resizable = false
        var pos78 = WindowOptions()
        pos78.position = (7, 8)

        let dialogSpec = AppWindowSpec(
            key: "dialog",
            app: AppSpec(title: "Dialog", size: Vec2(480.0, 320.0), state: EmptyState()) { _, _ in el() }
        )
        .options(pos56)
        .centered()
        .options(nonResizable)
        #expect(dialogSpec.isCentered)
        #expect(dialogSpec.creationPlacement == .centered)
        #expect(dialogSpec.options.position == nil)

        let dialogSpecMoved = dialogSpec.options(pos78)
        #expect(!dialogSpecMoved.isCentered)
        #expect(dialogSpecMoved.creationPlacement == .physical(7, 8))
        #expect(dialogSpecMoved.options.position?.0 == 7)
        #expect(dialogSpecMoved.options.position?.1 == 8)

        let dialogSpecLogical = dialogSpec.logicalPosition((64.0, 96.0))
        #expect(!dialogSpecLogical.isCentered)
        #expect(dialogSpecLogical.creationPlacement == .logical(64.0, 96.0))

        let dialogSpecRestored = dialogSpec.windowPlacement(savedMax)
        #expect(!dialogSpecRestored.isCentered)
        #expect(dialogSpecRestored.creationPlacement == .restored(savedMax))
        #expect(dialogSpecRestored.openAs == .maximized)

        let dialogSpecReCentered = dialogSpecRestored.centered()
        #expect(dialogSpecReCentered.isCentered)
        #expect(dialogSpecReCentered.creationPlacement == .centered)
        #expect(dialogSpecReCentered.openAs == .maximized)
    }

    @Test("App and AppWindowSpec preserve logicalPosition precedence, textDisplayPolicy, and onKeyCapture with centered()")
    func centeredPreservesLocalSubpixelOledAndKeyCaptureAPIs() {
        var pos10 = WindowOptions()
        pos10.position = (10, 20)
        var transparent = WindowOptions()
        transparent.transparent = true
        var pos30 = WindowOptions()
        pos30.position = (30, 40)

        let logicalSurvives = Self.makeApp()
            .windowOptions(pos10)
            .logicalPosition((-500.0, -1300.0))
            .windowOptions(transparent)
        #expect(logicalSurvives.windowOptionsValue.position == nil)
        #expect(logicalSurvives.logicalPositionValue?.0 == -500.0)
        #expect(logicalSurvives.logicalPositionValue?.1 == -1300.0)
        #expect(logicalSurvives.creationPlacement == .logical(-500.0, -1300.0))

        let logicalOverridden = logicalSurvives.windowOptions(pos30)
        #expect(logicalOverridden.logicalPositionValue == nil)
        #expect(logicalOverridden.creationPlacement == .physical(30, 40))

        // Local subpixel/OLED textDisplayPolicy + onKeyCapture remain intact alongside centered().
        let policy = TextDisplayPolicy.qdOledSubpixel
        var captureCalled = false
        let app = Self.makeApp()
            .textDisplayPolicy(policy)
            .onKeyCapture { _, _, _ in
                captureCalled = true
                return true
            }
            .centered()
            .fitContentHeight(true)
        #expect(app.isCentered)
        #expect(app.creationPlacement == .centered)
        #expect(app.isFitContentHeight)
        #expect(app.textDisplayPolicyValue == policy)
        #expect(app.onKeyCaptureHook != nil)

        let rt = app.makeRuntime()
        #expect(rt.textDisplayPolicy == policy)
        #expect(rt.onKeyCapture != nil)
        var state = EmptyState()
        var tx = Tx()
        _ = app.onKeyCaptureHook?(&state, KeyEvent(key: .escape), &tx)
        #expect(captureCalled)

        let spec = AppWindowSpec.fromApp("oled-centered", app)
        #expect(spec.isCentered)
        #expect(spec.creationPlacement == .centered)
        #expect(spec.textDisplayPolicy == policy)
        #expect(
            WindowPlacementPolicy.shouldCenterOnCreate(
                centered: spec.isCentered,
                optionsPosition: spec.options.position,
                logicalPosition: spec.logicalPositionValue,
                hasPlaceRequest: false,
                reopenPosition: nil
            )
        )
    }

    @Test("AppRuntimeConfigurer and HeadlessRunner wire onKeyCapture and onPopupMenu from App into Runtime")
    func hostWiringPropagatesKeyCaptureAndPopupMenu() throws {
        struct S {
            var capturedKey = false
            var sawPopup = false
        }
        let app = App<S>(title: "host-wiring", size: Vec2(200, 100), state: S()) { s, _ in
            el().size(200, 100).children([
                text(s.capturedKey ? "captured" : "idle").key("status"),
            ])
        }
        .onKeyCapture { s, ev, _ in
            if ev.key == .escape {
                s.capturedKey = true
                return true
            }
            return false
        }
        .onPopupMenu { s, _, _ in
            s.sawPopup = true
        }

        // AppRuntimeConfigurer.configure (multi-window AppWindowSpec path) copies both hooks.
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in el() }
        #expect(rt.onKeyCapture == nil)
        #expect(rt.onPopupMenu == nil)
        AppRuntimeConfigurer.configure(app: app, into: rt)
        #expect(rt.onKeyCapture != nil)
        #expect(rt.onPopupMenu != nil)
        var s = S()
        var tx = Tx()
        #expect(rt.onKeyCapture?(&s, KeyEvent(key: .escape), &tx) == true)
        #expect(s.capturedKey)
        rt.onPopupMenu?(
            &s,
            PopupMenuRequest(
                menu: PopupMenu(entries: []),
                anchor: .point(0, 0),
                point: PointerPress(window: .zero, local: .zero, elementSize: .zero)
            ),
            &tx
        )
        #expect(s.sawPopup)

        // HeadlessRunner.run wires onKeyCapture so scripted keys reach the capture hook.
        var args = ToolingArgs()
        args.forceCPU = true
        args.scriptArg = #"[{"type":"key","name":"Escape"}]"#
        let output = try HeadlessRunner.run(app, args: args)
        let tree = try JSONSerialization.jsonObject(with: output.treeJSON) as? [String: Any]
        let els = tree?["elements"] as? [[String: Any]] ?? []
        let status = els.first(where: { ($0["key"] as? String) == "status" })?["text"] as? String
        #expect(status == "captured")
    }

    // MARK: - 2. GPU Compute Uniform Alignment & Metal Indirect Compute + Blit Pipeline (#2995, #2990, #2991)

    private struct ComputeParams {
        var size: SIMD2<UInt32>
        var time: Float
        var pad: Float
    }

    private struct PaintPlace {
        var rect: SIMD4<Float>
        var viewport: SIMD2<Float>
        var encoded: Float
        var pad: Float
    }

    private struct IndirectCounts {
        var x: UInt32
        var y: UInt32
        var z: UInt32
    }

    @Test("Compute and blit uniform structs match WGSL/Metal 16-byte alignment rules")
    func uniformStructAlignmentMatchesMetalLayout() {
        #expect(MemoryLayout<ComputeParams>.size == 16)
        #expect(MemoryLayout<ComputeParams>.stride == 16)
        #expect(MemoryLayout<PaintPlace>.size == 32)
        #expect(MemoryLayout<PaintPlace>.stride == 32)
        #expect(MemoryLayout<PaintPlace>.alignment == 16)
        #expect(MemoryLayout<IndirectCounts>.size == 12)
        #expect(MemoryLayout<IndirectCounts>.stride == 12)
        #if canImport(simd)
        // Guard against the simd_float3 16-byte trap called out in rust-to-swift-playbook.md.
        #expect(MemoryLayout<simd_float3>.stride == 16)
        #endif
    }

    #if canImport(Metal) && canImport(QuartzCore)
    private static let computeMSL = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params {
        uint2 size;
        float time;
        float pad;
    };

    kernel void compute_size(
        constant Params& params [[buffer(0)]],
        device uint* counts [[buffer(1)]],
        uint gid [[thread_position_in_grid]]
    ) {
        if (gid != 0u) { return; }
        counts[0] = (params.size.x + 7u) / 8u;
        counts[1] = (params.size.y + 7u) / 8u;
        counts[2] = 1u;
    }

    kernel void compute_draw(
        constant Params& params [[buffer(0)]],
        texture2d<float, access::write> image [[texture(0)]],
        uint2 id [[thread_position_in_grid]]
    ) {
        if (id.x >= params.size.x || id.y >= params.size.y) { return; }
        float2 p = float2(id) / float(params.size.y);
        float t = params.time;
        float v = sin(p.x * 9.0f + t)
                + sin((p.y * 7.0f - t) * 1.3f)
                + sin((p.x + p.y) * 6.0f + t * 0.7f);
        float3 c = 0.5f + 0.5f * cos(float3(0.0f, 2.1f, 4.2f) + v * 1.7f);
        image.write(float4(c, 1.0f), id);
    }
    """

    private static let paintMSL = """
    #include <metal_stdlib>
    using namespace metal;

    struct Place {
        float4 rect;
        float2 viewport;
        float encoded;
        float pad;
    };

    struct PaintOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex PaintOut paint_vs(
        uint i [[vertex_id]],
        constant Place& place [[buffer(0)]]
    ) {
        float2 corner = float2(float(i & 1u), float(i >> 1u));
        float2 at = (place.rect.xy + corner * place.rect.zw) / place.viewport * 2.0f - 1.0f;
        PaintOut out;
        out.position = float4(at.x, -at.y, 0.0f, 1.0f);
        out.uv = corner;
        return out;
    }

    fragment float4 paint_fs(
        PaintOut in [[stage_in]],
        constant Place& place [[buffer(0)]],
        texture2d<float> image [[texture(0)]],
        sampler filtering [[sampler(0)]]
    ) {
        float3 c = image.sample(filtering, in.uv).rgb;
        float3 rgb = place.encoded > 0.5f ? c : pow(max(c, float3(0.0f)), float3(2.2f));
        return float4(rgb, 1.0f);
    }
    """

    @Test("Live Metal indirect compute + effect-slot blit pipeline executes via CompositorFrame.gpuHandle()")
    func metalIndirectComputeAndBlitViaGpuHandle() throws {
        guard let renderer = try? MetalRenderer() else { return }

        final class ComputeSlotCompositor: Compositor, @unchecked Sendable {
            typealias State = EmptyState
            var time: Float = 0
            var sizePSO: MTLComputePipelineState?
            var drawPSO: MTLComputePipelineState?
            var paintPSO: MTLRenderPipelineState?
            var paramsBuf: MTLBuffer?
            var countsBuf: MTLBuffer?
            var patternTex: MTLTexture?
            var sampler: MTLSamplerState?
            var observedHandleKey: DeviceKey?
            var drewSlot = false

            func ensureBuilt(frame: CompositorFrame<EmptyState>) {
                guard sizePSO == nil else { return }
                guard let gpu = frame.gpuHandle() else { return }
                observedHandleKey = gpu.key
                _ = gpu.with { device, _ in
                    guard let cLib = try? device.makeLibrary(source: Sync3086AppCenteredAndGpuComputeTests.computeMSL, options: nil),
                          let sizeFn = cLib.makeFunction(name: "compute_size"),
                          let drawFn = cLib.makeFunction(name: "compute_draw"),
                          let sPSO = try? device.makeComputePipelineState(function: sizeFn),
                          let dPSO = try? device.makeComputePipelineState(function: drawFn),
                          let pLib = try? device.makeLibrary(source: Sync3086AppCenteredAndGpuComputeTests.paintMSL, options: nil),
                          let vs = pLib.makeFunction(name: "paint_vs"),
                          let fs = pLib.makeFunction(name: "paint_fs") else { return }
                    let rDesc = MTLRenderPipelineDescriptor()
                    rDesc.vertexFunction = vs
                    rDesc.fragmentFunction = fs
                    rDesc.colorAttachments[0].pixelFormat = frame.pixelFormat
                    guard let pPSO = try? device.makeRenderPipelineState(descriptor: rDesc) else { return }
                    let td = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: .rgba8Unorm,
                        width: 640,
                        height: 400,
                        mipmapped: false
                    )
                    td.usage = [.shaderWrite, .shaderRead]
                    td.storageMode = .private
                    let sd = MTLSamplerDescriptor()
                    sd.minFilter = .linear
                    sd.magFilter = .linear
                    self.sizePSO = sPSO
                    self.drawPSO = dPSO
                    self.paintPSO = pPSO
                    self.paramsBuf = device.makeBuffer(length: MemoryLayout<ComputeParams>.stride, options: .storageModeShared)
                    self.countsBuf = device.makeBuffer(length: MemoryLayout<IndirectCounts>.stride, options: .storageModeShared)
                    self.patternTex = device.makeTexture(descriptor: td)
                    self.sampler = device.makeSamplerState(descriptor: sd)
                }
            }

            func render(frame: CompositorFrame<EmptyState>) {
                ensureBuilt(frame: frame)
                guard let cb = frame.commandBuffer,
                      let sizePSO, let drawPSO, let paintPSO,
                      let paramsBuf, let countsBuf, let patternTex, let sampler else {
                    frame.drawUI()
                    return
                }
                time += frame.dt
                var params = ComputeParams(size: SIMD2<UInt32>(640, 400), time: time, pad: 0)
                withUnsafeBytes(of: &params) { raw in
                    frame.writeBuffer(paramsBuf, offset: 0, bytes: raw.baseAddress!, length: raw.count)
                }
                if let enc = cb.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(sizePSO)
                    enc.setBuffer(paramsBuf, offset: 0, index: 0)
                    enc.setBuffer(countsBuf, offset: 0, index: 1)
                    enc.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                    enc.endEncoding()
                }
                if let enc = cb.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(drawPSO)
                    enc.setBuffer(paramsBuf, offset: 0, index: 0)
                    enc.setTexture(patternTex, index: 0)
                    enc.dispatchThreadgroups(indirectBuffer: countsBuf, indirectBufferOffset: 0, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                    enc.endEncoding()
                }
                try? frame.drawUI { pass in
                    guard pass.site.mark == 1, let enc = pass.metalEncoder else { return }
                    let r = pass.site.instance.rect
                    var place = PaintPlace(
                        rect: SIMD4<Float>(r.x - pass.site.origin.x, r.y - pass.site.origin.y, r.z, r.w),
                        viewport: SIMD2<Float>(Float(pass.site.pixelSize.width), Float(pass.site.pixelSize.height)),
                        encoded: pass.site.srgbBlend ? 1.0 : 0.0,
                        pad: 0
                    )
                    enc.setRenderPipelineState(paintPSO)
                    enc.setVertexBytes(&place, length: MemoryLayout<PaintPlace>.stride, index: 0)
                    enc.setFragmentBytes(&place, length: MemoryLayout<PaintPlace>.stride, index: 0)
                    enc.setFragmentTexture(patternTex, index: 0)
                    enc.setFragmentSamplerState(sampler, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    self.drewSlot = true
                }
            }
        }

        let w = 400
        let h = 300
        let runtime = Runtime<EmptyState>(
            state: EmptyState(),
            viewport: Vec2(Float(w), Float(h)),
            pixelScale: 1.0,
            systemDark: true
        ) { _, _ in
            let t = Tok.theme(dark: true)
            return col()
                .wFull()
                .hFull()
                .center()
                .gap(12.0)
                .bg(t.bg)
                .child(text("A compute shader at an effect slot").font(Tok.Typography.title).color(t.text))
                .child(effect(1).key("pattern").size(320.0, 200.0))
        }

        let targetDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        targetDesc.usage = [.renderTarget, .shaderRead]
        targetDesc.storageMode = .shared
        let target = try #require(renderer.device.makeTexture(descriptor: targetDesc))

        let comp = ComputeSlotCompositor()
        func renderFrame(at time: Double, dt: Float) throws -> [UInt8] {
            let rf = runtime.renderFrame(at: time)
            guard let cb = renderer.commandQueue.makeCommandBuffer() else {
                Issue.record("Failed to allocate Metal command buffer")
                return []
            }
            _ = try renderer.encodeCompositor(
                AnyCompositor(comp),
                frame: rf,
                into: target,
                commandBuffer: cb,
                runtime: runtime,
                dt: dt,
                updateMilliseconds: 0
            )
            cb.commit()
            cb.waitUntilCompleted()
            var px = [UInt8](repeating: 0, count: w * h * 4)
            target.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return px
        }

        let first = try renderFrame(at: 0.0, dt: 0.0)
        #expect(comp.observedHandleKey == renderer.deviceKey)
        #expect(comp.drewSlot)

        let countsPtr = try #require(comp.countsBuf).contents().bindMemory(to: UInt32.self, capacity: 3)
        #expect(countsPtr[0] == 80)
        #expect(countsPtr[1] == 50)
        #expect(countsPtr[2] == 1)

        let rect = try #require(runtime.presented("pattern")?.rect)
        func pixelAt(_ px: [UInt8], x: Int, y: Int) -> [UInt8] {
            let i = (y * w + x) * 4
            return Array(px[i..<(i + 4)])
        }
        let cx = Int(rect[0] + rect[2] / 2.0)
        let cy = Int(rect[1] + rect[3] / 2.0)
        let bg = pixelAt(first, x: 0, y: 0)
        let firstCenter = pixelAt(first, x: cx, y: cy)
        #expect(firstCenter != bg, "compute shader paints non-background output into effect slot")

        let second = try renderFrame(at: 0.5, dt: 0.5)
        let secondCenter = pixelAt(second, x: cx, y: cy)
        #expect(secondCenter != firstCenter, "pattern advances when time increases")
    }

    #if os(macOS)
    @Test("prewarmGpuWith compiles compute shaders ahead of the first window frame")
    func prewarmGpuWithCompilesComputePipelineBeforeFirstFrame() throws {
        final class PrewarmResult: @unchecked Sendable {
            private let lock = NSLock()
            var compiled = false
            var key: DeviceKey?
            let sema = DispatchSemaphore(value: 0)
            func record(compiled: Bool, key: DeviceKey) {
                lock.lock()
                self.compiled = compiled
                self.key = key
                lock.unlock()
                sema.signal()
            }
        }

        let result = PrewarmResult()
        prewarmGpuWith { gpu in
            let ok = gpu.with { device, _ in
                guard let lib = try? device.makeLibrary(
                    source: Sync3086AppCenteredAndGpuComputeTests.computeMSL,
                    options: nil
                ),
                      let fn = lib.makeFunction(name: "compute_size"),
                      (try? device.makeComputePipelineState(function: fn)) != nil else {
                    return false
                }
                return true
            } ?? false
            result.record(compiled: ok, key: gpu.key)
        }
        let waited = result.sema.wait(timeout: .now() + 10.0)
        #expect(waited == .success)
        #expect(result.compiled)
        #expect(result.key != nil)
    }
    #endif
    #endif
}
