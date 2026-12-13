import RuneRender
import Testing

@Suite("Standalone RuneRender client", .serialized)
struct RendererClientTests {
    @Test func standaloneMaskFillReports() {
        let atlas = Atlas()
        let painter = CpuPainter(threads: 1)
        let report: CpuBoot.FillReport = painter.fillMasks(atlas)
        #expect(report == CpuBoot.FillReport())
        #expect(CpuBoot.fillMasks(atlas, threads: 2) == report)
    }

    @Test func standaloneBackdropCopiesAndIdleRelease() throws {
        let copy = try #require(clampCopyRect([-3, 0, 16.5, 19], origin: [0, 2], srcSize: [20, 10],
                                              bdOrigin: [3, 0], bdSize: [90, 30]))
        #expect(copy == CopyRect(srcX: 3, srcY: 0, dstX: 0, dstY: 2, w: 14, h: 10))
        #expect(copy.area == 140 && copy.packOffset() != nil)
        #expect(shouldPreferBackdropBlit(.metal))
        #expect(!shouldPreferBackdropBlit(.metal, baseVertex: false))
        var state = BackdropRetention.active
        for _ in 1..<BACKDROP_IDLE_FRAMES { #expect(state.step(.unused) == .keep) }
        #expect(state == .idleCounting(idleFrames: 59))
        #expect(state.step(.used) == .keep && state == .active)
        state = .idleCounting(idleFrames: .max)
        #expect(state.step(.unused) == .release && state == .active)
    }

    @Test func standaloneInstanceWordLayoutAndFilterLimits() {
        let kind: Kind? = .fromFloat(KIND_LAYER)
        let transform: LayerTransform = .rotation(angle: 0.25, pivot: SIMD2(10, 5))
        let viewport = Globals(viewport: SIMD2(20, 10))
        let group = Instance.beginLayer(bounds: SIMD4(0, 0, 20, 10), clip: NO_CLIP)
            .withLayerTransform(transform)
        #expect(kind == .layer && group.params.y == KIND_LAYER)
        #expect(group.layerTransform == transform)
        #expect(viewport.viewport == SIMD2(20, 10))
        #expect(MemoryLayout<RuneRender.Globals>.size == 32)
        #expect(MemoryLayout<RenderGlobals>.size == 48)
        #expect(INSTANCE_WORDS == 32 && INSTANCE_WORDS * 4 == MemoryLayout<Instance>.stride)
        let tags = [LAYER_AFFINE_PARAM, LAYER_MASK_PARAM, LAYER_PERSPECTIVE_PARAM,
                    LAYER_MOTION_BLUR_PARAM, LAYER_SCROLL_FADE_BLUR_PARAM]
        #expect(tags == [3, 4, 5, 6, 7])
        #expect(MAX_MASK_STOPS == 16 && MAX_MOTION_BLUR_RADIUS == 128 && MAX_CACHE_DIM == 4096)
        #expect(!ScrollFadeBlurEdge(stripWidthPx: 1, sigmaEdgePx: MIN_SCROLL_FADE_BLUR_PX).isActive)
        #expect(ScrollFadeBlurEdge(stripWidthPx: 1, sigmaEdgePx: MIN_SCROLL_FADE_BLUR_PX.nextUp).isActive)
    }

    @Test func compactGlyphDescriptorsAndElementShaderContract() {
        let layout = compactGlyphVertexLayout()
        #expect(layout.attributes == COMPACT_GLYPH_VERTEX_ATTRS)
        #expect(layout.stride == 24 && layout.step == .instance)
        #expect(layout.attributes.map(\.offset) == [0, 16, 20])
        #expect(layout.attributes.map(\.location) == [0, 1, 2])
        #expect(layout.attributes.map(\.format) == [.float32x4, .uint16x2, .uint32])
        #expect(BACKDROP_FILTER_PARAM == 1 && LAYER_SHADER_PARAM == 2)
        #expect(MAX_RECTS == 8 && MAX_SHADER_UNIFORM_BYTES == MAX_SHADER_UNIFORM_FLOATS * 4)
        #expect(ELEMENT_SHADER_PRELUDE_WGSL.contains("struct RuneShaderUniforms"))
    }

    @Test func offscreenTargetsAndResidencyAreAvailableToAStandaloneClient() throws {
        guard let renderer: RendererCore = try? Renderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let target = try Offscreen(device: device, width: 12, height: 8)
        let runtime = Runtime(state: (), viewport: Vec2(12, 8), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
        }
        let submission = try renderer.renderRuntimeToOffscreen(runtime, target: target)
        #expect(try submission.complete())
        #expect(try target.read() == [UInt8](repeating: 255, count: 12 * 8 * 4))
        let glyphs = Atlas()
        let snapshot = renderer.residencySnapshotWithLayerPools(windowID: 7, atlas: glyphs)
        #expect(snapshot.residency.windowID == 7)
        #expect(snapshot.layerPools.reconciles(with: snapshot.residency[.layerSurfaces]))
        #expect(renderer.residencySample(windowID: 7, atlas: glyphs, images: nil, detail: .owners).layerPools == nil)
    }
}

extension RendererClientTests {
    @Test func preparedListsCanClearThenLoadWithoutLosingPriorContent() throws {
        guard let renderer = try? Renderer(format: .rgba8Unorm) else { return }
        let device = try GpuFrameDevice(renderer)
        let target = try Offscreen(device: device, width: 12, height: 8)
        let red = Instance(rect: SIMD4(0, 0, 6, 8), fill: SIMD4(1, 0, 0, 1))
        let green = Instance(rect: SIMD4(6, 0, 6, 8), fill: SIMD4(0, 1, 0, 1))
        renderer.setFadeStops(SIMD2(0.1, 0.8))
        let ranges = try renderer.prepareLists([[red], [], [green]], viewport: (12, 8), atlas: Atlas())
        #expect(ranges == [0..<1, 1..<1, 1..<2])
        try renderer.drawRange(ranges[0], into: target, load: .clear(.zero))
        let first = try target.read()
        #expect(Array(first.prefix(4)) == [255, 0, 0, 255])
        #expect(Array(first.suffix(4)) == [0, 0, 0, 0])
        try renderer.drawRange(ranges[2], into: target)
        let both = try target.read()
        #expect(Array(both.prefix(4)) == [255, 0, 0, 255])
        #expect(Array(both.suffix(4)) == [0, 255, 0, 255])
        try renderer.draw(into: target)
        #expect(try target.read() == both)
        #expect(renderer.fadeStops == SIMD2(0.1, 0.8))
        #expect(throws: (any Error).self) { try renderer.drawRange(0..<3, into: target) }
        renderer.clearPreparedFrame()
        #expect(throws: (any Error).self) { try renderer.draw(into: target) }
    }

    @Test func effectBackdropsAreAvailableBeforeTheDrawPhase() throws {
        guard let renderer = try? Renderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let target = try Offscreen(device: device, width: 16, height: 16)
        let accent = Instance(rect: SIMD4(0, 0, 16, 16), fill: SIMD4(1, 0, 0, 1))
        let slot = EffectSlot(index: 1, mark: 47, rect: SIMD4(4, 4, 8, 8), backdrop: true)
        try renderer.prepare([accent, slot.instance], viewport: (16, 16))
        #expect(renderer.effectSites().map(\.mark) == [47])
        var phases: [String] = []
        try renderer.drawWithBackdrop(into: target) { phase in
            switch phase {
            case let .backdrop(commands, pass):
                #expect(commands.target === target.texture && pass.site.mark == 47)
                #if canImport(Metal)
                #expect(pass.site.backdrop != nil && pass.metalEncoder == nil)
                #else
                #expect(pass.openGL?.backdropTexture != nil)
                #endif
                phases.append("backdrop")
            case let .draw(pass):
                #expect(pass.site.mark == 47)
                phases.append("draw")
            }
        }
        #expect(phases == ["backdrop", "draw"])

        var indices: [UInt32] = []
        try renderer.drawTargetRangeWith(into: target, load: .load, range: 1..<2, withEffects: { pass in
            #expect(pass.site.index == 0)
            indices.append(pass.site.instanceIndex)
        }, backdropHook: { phase in
            switch phase {
            case let .backdrop(_, pass), let .draw(pass):
                #expect(pass.site.index == 0)
                indices.append(pass.site.instanceIndex)
            }
        })
        #expect(indices == [1, 1, 1])
    }

    @Test func formatChangesChooseTheCorrectBlendSpace() throws {
        #expect(defaultSrgbBlend(.rgba8Unorm) && defaultSrgbBlend(.bgra8Unorm))
        #expect(!defaultSrgbBlend(.bgra8UnormSrgb) && !defaultSrgbBlend(.rgba8UnormSrgb))
        #expect(!defaultSrgbBlend(.rgba16Float) && !defaultSrgbBlend(.rgb10a2Unorm))
        guard let renderer = try? Renderer() else { return }
        try renderer.addFormat(.rgba16Float)
        #expect(renderer.srgbBlend && renderer.format == OFFSCREEN_FORMAT)
        try renderer.setFormat(.rgba16Float)
        #expect(!renderer.srgbBlend && renderer.format == .rgba16Float)
        renderer.setSrgbBlend(true)
        try renderer.setFormat(.rgba16Float)
        #expect(renderer.srgbBlend)
        try renderer.setFormat(OFFSCREEN_FORMAT_LINEAR)
        #expect(!renderer.srgbBlend)
    }
}

extension RendererClientTests {
    @Test func directSurfaceImportIsScopedToAnUnsubmittedFrame() throws {
        guard let renderer = try? Renderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let target = try Offscreen(device: device, width: 8, height: 8)
        let source = NativeSurface()
        try renderer.prepare([], viewport: (8, 8))
        var escaped: GpuFrameCommands?
        var revisions = [UInt64]()
        for pass in 0...2 {
            if pass > 0 {
                try source.pushBytes(.synthetic(width: 4, height: 2, index: UInt64(pass)),
                                     frameId: UInt64(pass))
            }
            var answer: Result<(ImportedSurface?, ImportedSurface?), any Error>?
            let submission = try renderer.drawTargetRangeWith(into: target, load: .clear(.zero), beforeSubmit: { commands in
                escaped = commands
                answer = Result {
                    try (commands.surfaceTexture(for: source), renderer.surfaceTexture(for: source, in: commands))
                }
            })
            let imported = try #require(answer).get()
            if pass == 0 {
                #expect(imported.0 == nil && imported.1 == nil)
            } else {
                let a = try #require(imported.0), b = try #require(imported.1)
                #expect(a.frameId == UInt64(pass))
                #expect(a.size.0 == 4 && a.size.1 == 2)
                #expect(a.revision == b.revision && a.frameId == b.frameId)
                revisions.append(a.revision)
            }
            let closed = try #require(escaped)
            #expect(throws: (any Error).self) { _ = try closed.surfaceTexture(for: source) }
            #expect(try submission.complete())
        }
        #expect(Set(revisions).count == 2)
    }
}

extension RendererClientTests {
    @Test func rawListsUseTheLatestImagesAndExplicitReceiptsStayBound() throws {
        guard let renderer = try? Renderer() else { return }
        let target = try Offscreen(device: GpuFrameDevice(renderer), width: 8, height: 8)
        var atlas = ImageAtlas()
        let source = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 0, 0, 255])
        defer { withExtendedLifetime(source) {} }
        let placed = atlas.place(source, drawnSize: SIMD2(repeating: 8))
        let p = try #require(placed)
        let image = Instance(rect: SIMD4(0, 0, 8, 8), fill: SIMD4(repeating: 1),
                             params: SIMD4(Float(p.page), KIND_IMAGE, 0, 0), uv: SIMD4<Float>(p.rect))
        try renderer.prepare([image], viewport: (8, 8))
        let first = try renderer.uploadImages(&atlas)
        try renderer.draw(into: target)
        #expect(Array(try target.read().prefix(4)) == [255, 0, 0, 255])

        _ = source.replace(width: 1, height: 1, rgba: [0, 255, 0, 255])
        let updated = atlas.place(source, drawnSize: SIMD2(repeating: 8))
        let q = try #require(updated)
        #expect(q.rect == p.rect && q.page == p.page)
        try renderer.uploadImages(&atlas)
        try renderer.draw(into: target)
        #expect(Array(try target.read().prefix(4)) == [0, 255, 0, 255])
        try renderer.prepare([image], viewport: (8, 8), images: first)
        #expect(throws: ImageUploadError.stalePublication) { try renderer.draw(into: target) }
    }

    @Test func shaderDiagnosticsAcceptOnlySpecializedKindsAndRestoreCallbacks() throws {
        #expect(ATLAS_START_ROWS == 256)
        #expect(PINNED_KINDS == [0, 1, UInt32(KIND_GLYPH)])
        #expect(DXBC_PINNED_KINDS == PINNED_KINDS + [6, UInt32(KIND_GLYPH), UInt32(KIND_IMAGE), UInt32(KIND_LAYER)])
        #expect(DXBC_PINNED.map(\.tag) == ["k0", "k1", "k2", "k6", "k2-atlas", "k7", "k8"])
        #expect(DXBC_PINNED.map(\.classic) == [false, false, false, false, true, true, true])
        guard let renderer = try? Renderer() else { return }
        let atlas = Atlas()
        renderer.attachText(atlas)
        renderer.restoreDeviceCallbacks()
        #expect(!renderer.isHostLostOrTerminalFailed)
        #expect(throws: (any Error).self) { try renderer.compilePinnedNow(.max) }
        try renderer.compilePinnedNow(DXBC_PINNED_KINDS[0])
        renderer.trimUploads()
    }
}

extension RendererClientTests {
    @Test func attachmentStateMatchesEveryPremultipliedColorAndAlphaEquation() {
        #expect(blendState(.sourceOver) == blendModeState(.normal))
        #expect(blendState(.plusLighter) == blendModeState(.plusLighter))
        #expect(CLIP_WGSL.contains("fn clip_alpha(") && CLIP_WGSL.contains("fn sd_slanted("))
        let colors: [SIMD4<Float>] = [.zero, SIMD4(repeating: 1),
            SIMD4(0.05, 0.23, 0.09, 0.25), SIMD4(0.6, 0.08, 0.3, 0.8), SIMD4(1.1, 0.4, -0.2, 0.9)]
        for mode in BlendMode.allCases {
            let state = blendModeState(mode)
            for s in colors {
                for d in colors {
                    let expected = mode.blendPremulF32(src: s, dst: d)
                    var result = SIMD4<Float>.zero
                    for i in 0..<4 {
                        let component = i == 3 ? state.alpha : state.color
                        func factor(_ f: RenderBlendFactor) -> Float {
                            switch f {
                            case .zero: 0
                            case .one: 1
                            case .dst: d[i]
                            case .dstAlpha: d.w
                            case .srcAlpha: s.w
                            case .oneMinusSrc: 1 - s[i]
                            case .oneMinusSrcAlpha: 1 - s.w
                            case .oneMinusDstAlpha: 1 - d.w
                            }
                        }
                        let a = s[i] * factor(component.srcFactor)
                        let b = d[i] * factor(component.dstFactor)
                        result[i] = switch component.operation {
                        case .add: a + b
                        case .min: min(a, b)
                        case .max: max(a, b)
                        }
                    }
                    #expect(result == expected, "attachment mismatch for \(mode), source \(s), destination \(d)")
                }
            }
        }
    }
}
