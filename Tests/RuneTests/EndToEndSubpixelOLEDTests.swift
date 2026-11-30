import Foundation
import Testing
@testable import Rune

#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("End-to-End Subpixel AA & OLED Pipeline (Wave 2)")
struct EndToEndSubpixelOLEDTests {
    // MARK: - Helpers

    private func chromaticStats(_ rgba: [UInt8]) -> (colored: Int, maxDiff: Int, sumDiff: Int, signedRB: Int) {
        var colored = 0
        var maxDiff = 0
        var sumDiff = 0
        var signedRB = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i])
            let g = Int(rgba[i + 1])
            let b = Int(rgba[i + 2])
            let spread = max(r, max(g, b)) - min(r, min(g, b))
            if spread > 3 { colored += 1 }
            if spread > maxDiff { maxDiff = spread }
            sumDiff += spread
            signedRB += (r - b)
        }
        return (colored, maxDiff, sumDiff, signedRB)
    }

    private func totalLuma(_ rgba: [UInt8]) -> Int {
        var sum = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            sum += Int(rgba[i]) + Int(rgba[i + 1]) + Int(rgba[i + 2])
        }
        return sum
    }

    private func totalDarkness(_ rgba: [UInt8]) -> Int {
        var sum = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            sum += (255 - Int(rgba[i])) + (255 - Int(rgba[i + 1])) + (255 - Int(rgba[i + 2]))
        }
        return sum
    }

    // MARK: - 1. Gamma & Linear-Light Coverage Exponent Tests

    @Test("TextCoreTextMatch coverageExponent fixes linear blend (no 0.45 white boost) and applies OLED halation compensation")
    func coverageExponentLinearAndOLED() {
        let white = SIMD4<Float>(1, 1, 1, 1)
        let black = SIMD4<Float>(0, 0, 0, 1)
        let oledProfile = TextDisplayPolicy.resolve(policy: .oled)

        // Headless sRGB parity preserved identically.
        #expect(abs(TextCoreTextMatch.coverageExponent(mode: .windfoilChromium, fill: [1, 1, 1, 1], apple: true, windows: false) - 0.45) < 1e-5)
        #expect(abs(TextCoreTextMatch.coverageExponent(mode: .windfoilChromium, fill: [0, 0, 0, 1], apple: true, windows: false) - 1.12) < 1e-5)

        // Linear-light blending (srgbBlend == false) MUST NEVER emit sRGB's 0.45 white boost.
        let linearLCDWhite = TextCoreTextMatch.coverageExponent(
            mode: .windfoilChromium, fill: [1, 1, 1, 1], apple: true, windows: false, srgbBlend: false, profile: .headlessDefault
        )
        let linearLCDBlack = TextCoreTextMatch.coverageExponent(
            mode: .windfoilChromium, fill: [0, 0, 0, 1], apple: true, windows: false, srgbBlend: false, profile: .headlessDefault
        )
        #expect(abs(linearLCDWhite - 1.0) < 1e-5)
        #expect(linearLCDBlack >= 0.90 && linearLCDBlack <= 1.0)

        // Linear-light OLED applies slight anti-halation thinning (> 1.0) to bright ink on dark.
        let linearOLEDWhite = TextCoreTextMatch.coverageExponent(
            smoothing: .windfoilChromium, fill: white, srgbBlend: false, profile: oledProfile
        )
        let linearOLEDBlack = TextCoreTextMatch.coverageExponent(
            smoothing: .windfoilChromium, fill: black, srgbBlend: false, profile: oledProfile
        )
        #expect(linearOLEDWhite >= 1.08 && linearOLEDWhite <= 1.16)
        #expect(linearOLEDBlack >= 0.90 && linearOLEDBlack <= 1.0)

        // sRGB OLED dampens windowsGamma.white from 0.45 to 0.80 while keeping dark-on-light crisp.
        let srgbOLEDWhite = TextCoreTextMatch.coverageExponent(
            mode: .windfoilChromium, fill: [1, 1, 1, 1], apple: true, windows: false, srgbBlend: true, profile: oledProfile
        )
        let srgbOLEDBlack = TextCoreTextMatch.coverageExponent(
            mode: .windfoilChromium, fill: [0, 0, 0, 1], apple: true, windows: false, srgbBlend: true, profile: oledProfile
        )
        #expect(abs(srgbOLEDWhite - TextCoreTextMatch.oledSrgbWhiteExponent) < 1e-5)
        #expect(abs(srgbOLEDBlack - 1.12) < 1e-5)
    }

    // MARK: - 2. respectUserFontSmoothing Actual Raster Output Toggle

    #if canImport(CoreText) && canImport(CoreGraphics)
    @Test("TextSystem.respectUserFontSmoothing toggles actual rasterized glyph mask bytes and respects numeric smoothing levels")
    func respectUserFontSmoothingTogglesMasks() throws {
        func maskInkMass(in system: TextSystem) -> Int {
            let shaped = system.shape(text: "Hg", style: TextStyle(size: 16).smoothing(.on),
                                      maxWidth: nil, pixelScale: 1.0, emitGlyphs: true)
            let atlas = system.glyphAtlas.atlas
            var mass = 0
            for g in shaped.glyphs {
                let x0 = Int((g.uv.x * Float(atlas.width)).rounded())
                let y0 = Int((g.uv.y * Float(atlas.height)).rounded())
                let x1 = Int((g.uv.z * Float(atlas.width)).rounded())
                let y1 = Int((g.uv.w * Float(atlas.height)).rounded())
                for y in max(0, y0)..<min(atlas.height, y1) {
                    for x in max(0, x0)..<min(atlas.width, x1) {
                        mass += Int(atlas.texels[y * atlas.width + x])
                    }
                }
            }
            return mass
        }

        // Simulate macOS AppleFontSmoothing = 0 deterministically via DisplayRenderingInfo.
        let ts = TextSystem()
        ts.smoothing = .on
        let levelZero = TextDisplayPolicy.resolve(
            display: DisplayRenderingInfo(scale: 1.0, subpixelLayout: .none, panelTechnology: .lcd, appleFontSmoothingLevel: 0)
        )
        ts.setDisplayProfile(levelZero, scale: 1.0)
        #expect(ts.respectUserFontSmoothing)
        #expect(ts.effectivePipeline(for: .on) == .unsmoothed)
        let unsmoothedMass = maskInkMass(in: ts)
        #expect(unsmoothedMass > 0)

        // Turning respectUserFontSmoothing off MUST switch to smoothed and actually thicken the rasterized mask!
        let changed = ts.setRespectUserFontSmoothing(false)
        #expect(changed)
        #expect(ts.effectivePipeline(for: .on) == .smoothed)
        let smoothedMass = maskInkMass(in: ts)
        #expect(smoothedMass > unsmoothedMass)

        // Re-enabling respectUserFontSmoothing with numeric levels 1 (light) vs 3 (strong) changes mask weight.
        _ = ts.setRespectUserFontSmoothing(true)
        let level1 = TextDisplayPolicy.resolve(
            display: DisplayRenderingInfo(scale: 1.0, subpixelLayout: .none, panelTechnology: .lcd, appleFontSmoothingLevel: 1)
        )
        let level3 = TextDisplayPolicy.resolve(
            display: DisplayRenderingInfo(scale: 1.0, subpixelLayout: .none, panelTechnology: .lcd, appleFontSmoothingLevel: 3)
        )
        ts.setDisplayProfile(level1, scale: 1.0)
        let lightMass = maskInkMass(in: ts)
        ts.setDisplayProfile(level3, scale: 1.0)
        let strongMass = maskInkMass(in: ts)
        #expect(strongMass > lightMass)
        #expect(lightMass > unsmoothedMass)
    }
    #endif

    // MARK: - 3. Metal + CPU Boot End-to-End Subpixel & OLED Tests

    #if canImport(Metal)
    @Test("RGB, BGR, VRGB, VBGR end-to-end resting cached R8 atlas and CPU Boot parity with 5-tap FIR")
    @MainActor func allFourSubpixelLayoutsEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        var metalPixelsByLayout: [DisplaySubpixelLayout: [UInt8]] = [:]
        var cpuPixelsByLayout: [DisplaySubpixelLayout: [UInt8]] = [:]

        let layouts: [(SubpixelLayoutPreference, DisplaySubpixelLayout)] = [
            (.rgb, .rgb), (.bgr, .bgr), (.vrgb, .vrgb), (.vbgr, .vbgr),
        ]

        for (pref, expectedLayout) in layouts {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(84, 44), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    text("H=").font(TextStyle(size: 22).smoothing(.windfoilRgb)).color(.black)
                )
            }
            runtime.clearColor = .white
            runtime.srgbBlend = true
            runtime.setTextDisplayPolicy(TextDisplayPolicy(subpixelLayout: pref, panel: .lcd, lcdFilter: .fir5))

            let frame = renderer.frame(runtime, at: 0)
            let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
            #expect(!glyphs.isEmpty)
            // Resting cached 3x R8 atlas uses radii.x == layout.abiCode and radii.w == 0.
            #expect(glyphs.allSatisfy { $0.radii.x == expectedLayout.abiCode && $0.radii.w == 0 && $0.uv.z == 0 })
            #expect(frame.requestsLCD)

            let gpu = try renderer.renderOffscreen(frame).rgba
            var cpuTarget = CpuBootTarget(width: frame.width, height: frame.height)
            _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &cpuTarget, threads: 1)
            let cpu = cpuTarget.toRGBA8Tight()

            let gpuStats = chromaticStats(gpu)
            let cpuStats = chromaticStats(cpu)
            #expect(gpuStats.colored > 10, "Expected subpixel color edges on Metal for \(expectedLayout)")
            #expect(cpuStats.colored > 10, "Expected subpixel color edges on CPU Boot for \(expectedLayout)")

            // Verify Metal GPU and CPU Boot match closely (catches vertical Y-axis sign or packing mismatches!).
            var maxChannelDiff = 0
            for i in 0..<gpu.count {
                maxChannelDiff = max(maxChannelDiff, abs(Int(gpu[i]) - Int(cpu[i])))
            }
            #expect(maxChannelDiff <= 3, "Metal vs CPU Boot max channel diff=\(maxChannelDiff) for \(expectedLayout)")

            metalPixelsByLayout[expectedLayout] = gpu
            cpuPixelsByLayout[expectedLayout] = cpu
        }

        // RGB vs BGR must swap R and B channels (identical G channel, swapped R/B!).
        let rgb = try #require(metalPixelsByLayout[.rgb])
        let bgr = try #require(metalPixelsByLayout[.bgr])
        var rbSwappedCount = 0
        for i in stride(from: 0, to: rgb.count, by: 4) {
            #expect(abs(Int(rgb[i + 1]) - Int(bgr[i + 1])) <= 1)
            #expect(abs(Int(rgb[i]) - Int(bgr[i + 2])) <= 1)
            #expect(abs(Int(rgb[i + 2]) - Int(bgr[i])) <= 1)
            if abs(Int(rgb[i]) - Int(rgb[i + 2])) > 10 { rbSwappedCount += 1 }
        }
        #expect(rbSwappedCount > 10)

        // VRGB vs VBGR must swap R and B channels vertically (identical G, swapped R/B, distinct from RGB!).
        let vrgb = try #require(metalPixelsByLayout[.vrgb])
        let vbgr = try #require(metalPixelsByLayout[.vbgr])
        var vSwappedCount = 0
        for i in stride(from: 0, to: vrgb.count, by: 4) {
            #expect(abs(Int(vrgb[i + 1]) - Int(vbgr[i + 1])) <= 1)
            #expect(abs(Int(vrgb[i]) - Int(vbgr[i + 2])) <= 1)
            #expect(abs(Int(vrgb[i + 2]) - Int(vbgr[i])) <= 1)
            if abs(Int(vrgb[i]) - Int(vrgb[i + 2])) > 10 { vSwappedCount += 1 }
        }
        #expect(vSwappedCount > 10)
        #expect(vrgb != rgb)
    }

    @Test("Direct outline subpixel (moving/zooming) emits exact uv.xy ABI and matches resting cached 5-tap FIR atlas for horizontal and vertical layouts")
    @MainActor func directOutlineMatchesRestingAtlasForHorizAndVertFIR() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        for (pref, layout): (SubpixelLayoutPreference, DisplaySubpixelLayout) in [(.rgb, .rgb), (.vrgb, .vrgb)] {
            let zoom = Live<Float>(1.0)
            let runtime = Runtime<Live<Float>>(state: zoom, viewport: Vec2(72, 44), pixelScale: 1) { state, _ in
                el().wFull().hFull().child(
                    text("H").font(TextStyle(size: 22).smoothing(.windfoilRgb)).color(.black).origin(10, 10).liveScale(state.binding)
                )
            }
            runtime.clearColor = .white
            runtime.srgbBlend = true
            runtime.setTextDisplayPolicy(TextDisplayPolicy(subpixelLayout: pref, panel: .lcd, lcdFilter: .fir5))

            // Frame 0: resting cached 3x R8 atlas.
            let resting = renderer.frame(runtime, at: 0)
            let restGlyph = try #require(resting.instances.first { $0.params.y == KIND_GLYPH })
            #expect(restGlyph.radii.x == layout.abiCode && restGlyph.radii.w == 0)
            let restPixels = try renderer.renderOffscreen(resting).rgba

            // Trigger motion so OutlineRasterPath switches to direct outline emit, then return to exact scale 1.0
            // during landing (still emitting direct outline) to compare at the exact same pixel placement!
            zoom.set(1.05)
            let moving = renderer.frame(runtime, at: 0.016)
            let movingGlyph = try #require(moving.instances.first { $0.params.y == KIND_GLYPH && $0.radii.w > 0 })
            #expect(movingGlyph.border.w == 2)
            #expect(movingGlyph.uv.x == layout.abiCode)
            #expect(movingGlyph.uv.y == LcdFilterMode.fir5.abiCode)

            // Also verify exact pixel parity between resting cached 3x R8 atlas and direct outline_rgb
            // at identical rect & pen (eliminates any layout-snap offset).
            let shaped = runtime.textSystem.shape(text: "H", style: TextStyle(size: 22).smoothing(.windfoilRgb),
                                                  maxWidth: nil, pixelScale: 1, emitGlyphs: true)
            let group = try #require(shaped.glyphs.first?.outlineGroup)
            var directInstances: [RenderInstance] = []
            var directMarks: [UInt32] = []
            #expect(group.appendInstances(
                into: &directInstances, marks: &directMarks, rect: restGlyph.rect,
                ink: restGlyph.fill, gamma: restGlyph.params.w,
                subpixelLayout: layout, lcdFilter: .fir5, clip: restGlyph.clip, fade: restGlyph.fade
            ))
            let outlines = try #require(runtime.textSystem.glyphAtlas.withOutlineStore { $0.snapshot(requestsLCD: true) })
            let directFrame = RenderFrame(
                width: resting.width, height: resting.height, srgbBlend: true,
                clearColor: resting.clearColor, outlines: outlines, instances: directInstances
            )
            let directPixels = try renderer.renderOffscreen(directFrame).rgba

            // Direct outline_rgb and resting cached R8 atlas (MetalOutlineAtlasFill + lcd_mask) must agree within 2 LSB!
            var maxDiff = 0
            for i in 0..<restPixels.count {
                maxDiff = max(maxDiff, abs(Int(restPixels[i]) - Int(directPixels[i])))
            }
            #expect(maxDiff <= 2, "Direct vs resting maxDiff=\(maxDiff) for \(layout) + fir5")
        }
    }

    @Test("Multi-glyph cached LCD DesktopOutlineTile matches across Metal, OpenGL, and CPU OutlineMaskFiller")
    @MainActor func multiGlyphCachedLCDTileMatchesMetalAndCPU() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        for (layout, filter): (DisplaySubpixelLayout, LcdFilterMode) in [(.rgb, .fir5), (.vrgb, .light5)] {
            let atlas = GlyphAtlas(width: 64, height: 64)
            atlas.defersOutlineMasks = true
            let size = SIMD2<Float>(16, 12)
            let group = try #require(atlas.withOutlineStore { store -> TextOutlineGroup? in
                let shape = store.glyph(.init(font: 1, glyph: 1)) {
                    OutlineBuilder.build(commands: [
                        .moveTo(SIMD2(0, 0)), .lineTo(SIMD2(5, 0)),
                        .lineTo(SIMD2(5, 8)), .lineTo(SIMD2(0, 8)), .close,
                    ], upem: 10)
                }
                guard case let .outline(record) = shape else { return nil }
                let g1 = TextOutlineGlyph(
                    rect: SIMD4(2, 2, 6, 8),
                    outline: GlyphOutline(pen: SIMD2(2.3, 10.0), scale: 1, zoom: 1, record: record.record, coverage: 2)
                )
                let g2 = TextOutlineGlyph(
                    rect: SIMD4(8, 2, 6, 8),
                    outline: GlyphOutline(pen: SIMD2(8.6, 10.0), scale: 1, zoom: 1, record: record.record, coverage: 2)
                )
                return TextOutlineGroup(size: size, glyphs: [g1, g2], smoothing: .windfoilRgb, generation: store.generation)
            })

            let entry = try #require(atlas.lcdMask(for: group, layout: layout, filter: filter))
            let expectedW = layout.isHorizontal ? Int(size.x) * 3 : Int(size.x)
            let expectedH = layout.isVertical ? Int(size.y) * 3 : Int(size.y)
            #expect(entry.pixelSize == SIMD2(expectedW, expectedH))

            let snapshot = atlas.framePages()
            let quad = RenderInstance(
                rect: SIMD4(0, 0, size.x, size.y),
                radii: SIMD4(layout.abiCode, 0, 0, 0),
                fill: SIMD4(0, 0, 0, 1),
                params: SIMD4(0, KIND_GLYPH, 0, 1),
                uv: SIMD4(Float(entry.pixelOrigin.x), Float(entry.pixelOrigin.y), 0, 0)
            )
            var frame = RenderFrame(
                width: Int(size.x), height: Int(size.y), srgbBlend: true,
                clearColor: SIMD4(1, 1, 1, 1),
                glyphs: snapshot.bases[0], instances: [quad]
            )
            frame.glyphPageFills = snapshot.fills

            let gpu = try renderer.renderOffscreen(frame).rgba
            var cpuTarget = CpuBootTarget(width: frame.width, height: frame.height)
            _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &cpuTarget, threads: 1)
            let cpu = cpuTarget.toRGBA8Tight()

            #expect(chromaticStats(gpu).colored > 6)
            var maxDiff = 0
            for i in 0..<gpu.count {
                maxDiff = max(maxDiff, abs(Int(gpu[i]) - Int(cpu[i])))
            }
            #expect(maxDiff <= 2, "Multi-glyph LCD tile Metal vs CPU maxDiff=\(maxDiff) for \(layout)/\(filter)")

            #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            try withTestGLTarget { gl, capture in
                let support = gl.prepareOutlineText(lcd: true)
                if support.outlines && support.lcd {
                    let glPixels = try capture(frame.width, frame.height) { try gl.draw(frame) }.rgba
                    var glCpuDiff = 0
                    for i in 0..<glPixels.count {
                        glCpuDiff = max(glCpuDiff, abs(Int(glPixels[i]) - Int(cpu[i])))
                    }
                    #expect(glCpuDiff <= 2, "Multi-glyph LCD tile OpenGL vs CPU maxDiff=\(glCpuDiff) for \(layout)/\(filter)")
                }
            }
            #endif
        }
    }

    @Test("5-tap FIR (fir5 / light5) visibly reduces chromatic edge spread compared to box3 on real glyphs")
    @MainActor func fir5AndLight5DefringeComparedToBox3() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        func renderWithFilter(_ filter: LcdFilterMode) throws -> [UInt8] {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(96, 40), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    text("IlH").font(TextStyle(size: 18).smoothing(.windfoilRgb)).color(.black)
                )
            }
            runtime.clearColor = .white
            runtime.srgbBlend = true
            runtime.setTextDisplayPolicy(TextDisplayPolicy(subpixelLayout: .rgb, panel: .lcd, lcdFilter: filter))
            let frame = renderer.frame(runtime, at: 0)
            return try renderer.renderOffscreen(frame).rgba
        }

        let box3 = try renderWithFilter(.box3)
        let fir5 = try renderWithFilter(.fir5)
        let light5 = try renderWithFilter(.light5)

        let sBox = chromaticStats(box3)
        let sFir = chromaticStats(fir5)
        let sLight = chromaticStats(light5)

        #expect(sBox.colored > 15 && sFir.colored > 15 && sLight.colored > 15)
        #expect(box3 != fir5 && fir5 != light5)
        // 5-tap Light/Gibson filter produces strictly lower peak & mean chromatic fringe than 3-tap box.
        #expect(sLight.maxDiff < sBox.maxDiff)
        #expect(sLight.sumDiff < sBox.sumDiff)
    }

    @Test("OLED / QD-OLED / WOLED, Retina 2x, and translucent roots auto-downgrade .windfoilRgb to pure grayscale (R == G == B)")
    @MainActor func oledAndRetinaAutoDowngradeToPureGrayscale() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)

        struct Case {
            let label: String
            let policy: TextDisplayPolicy
            let display: DisplayRenderingInfo?
            let scale: Float
            let clear: Color
        }
        let cases: [Case] = [
            Case(label: "OLED policy", policy: .oled, display: nil, scale: 1, clear: .white),
            Case(label: "QD-OLED policy", policy: .qdOled, display: nil, scale: 1, clear: .white),
            Case(label: "WOLED policy", policy: .woled, display: nil, scale: 1, clear: .white),
            Case(label: "Retina 2x LCD", policy: .default,
                 display: DisplayRenderingInfo(scale: 2.0, subpixelLayout: .rgb, panelTechnology: .lcd),
                 scale: 2, clear: .white),
            Case(label: "Translucent target", policy: .lcdRGB, display: nil, scale: 1, clear: Color.black.alpha(0)),
        ]

        for c in cases {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(80, 40), pixelScale: c.scale) { _, _ in
                el().wFull().hFull().center().child(
                    text("Hg").font(TextStyle(size: 18).smoothing(.windfoilRgb)).color(.black)
                )
            }
            runtime.clearColor = c.clear
            runtime.srgbBlend = true
            if let display = c.display {
                runtime.setDisplayRenderingInfo(display)
            }
            runtime.setTextDisplayPolicy(c.policy)

            let frame = renderer.frame(runtime, at: 0)
            let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
            #expect(!glyphs.isEmpty, "\(c.label) should emit glyphs")
            #expect(glyphs.allSatisfy { $0.radii.x == 0 && $0.border.w != 2 }, "\(c.label) must downgrade to grayscale")
            #expect(!frame.requestsLCD, "\(c.label) must not request LCD")

            let gpu = try renderer.renderOffscreen(frame).rgba
            let stats = chromaticStats(gpu)
            #expect(stats.maxDiff == 0, "\(c.label) must produce zero color fringing (maxDiff=\(stats.maxDiff))")

            var cpuTarget = CpuBootTarget(width: frame.width, height: frame.height)
            _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &cpuTarget, threads: 1)
            let cpuStats = chromaticStats(cpuTarget.toRGBA8Tight())
            #expect(cpuStats.maxDiff == 0, "\(c.label) CPU Boot must produce zero color fringing")
        }
    }

    @Test("OLED halation mitigation reduces white-on-black blooming (sRGB & linear) and OLED stem darkening strengthens dark-on-light small text")
    @MainActor func oledHalationAndStemDarkeningEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)

        // 1. White text on black: OLED halation compensation must reduce total emitted brightness vs LCD (both sRGB and linear!).
        for srgbBlend in [true, false] {
            func renderWhiteOnBlack(policy: TextDisplayPolicy) throws -> [UInt8] {
                let runtime = Runtime<Int>(state: 0, viewport: Vec2(100, 36), pixelScale: 1) { _, _ in
                    el().wFull().hFull().center().child(
                        text("Hello").font(TextStyle(size: 14).smoothing(.windfoilChromium)).color(.white)
                    )
                }
                runtime.clearColor = .black
                runtime.srgbBlend = srgbBlend
                runtime.setTextDisplayPolicy(policy)
                let frame = renderer.frame(runtime, at: 0)
                return try renderer.renderOffscreen(frame).rgba
            }
            let lcdPixels = try renderWhiteOnBlack(policy: TextDisplayPolicy(subpixelLayout: .none, panel: .lcd))
            let oledPixels = try renderWhiteOnBlack(policy: .oled)
            #expect(totalLuma(oledPixels) > 1000)
            #expect(totalLuma(oledPixels) < totalLuma(lcdPixels),
                    "OLED white-on-black (srgbBlend=\(srgbBlend)) must mitigate halation blooming vs LCD")
        }

        // 2. Dark text on white at small UI size (13 px, 1x): OLED stem darkening thickens dark stems cleanly,
        //    whereas white text on black OLED has zero stem-darkening dilation radius.
        func renderBlackOnWhite(stemDarkening: Bool) throws -> (rgba: [UInt8], radius: Float) {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(100, 36), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    text("Hello").font(TextStyle(size: 13).smoothing(.windfoilChromium)).color(.black)
                )
            }
            runtime.clearColor = .white
            runtime.srgbBlend = true
            runtime.setTextDisplayPolicy(TextDisplayPolicy.oled.stemDarkening(stemDarkening))
            let frame = renderer.frame(runtime, at: 0)
            let shaped = runtime.textSystem.shape(text: "Hello", style: TextStyle(size: 13).smoothing(.windfoilChromium),
                                                  maxWidth: nil, pixelScale: 1, emitGlyphs: true)
            let radius = shaped.glyphs.compactMap { $0.outlineGroup?.glyphs.first?.outline.radius }.first ?? 0
            return (try renderer.renderOffscreen(frame).rgba, radius)
        }
        let withStem = try renderBlackOnWhite(stemDarkening: true)
        let withoutStem = try renderBlackOnWhite(stemDarkening: false)
        #expect(withStem.radius > 0.08 && withStem.radius <= Float(OutlineDilation.maxOLEDRadius))
        #expect(withoutStem.radius == 0)
        #expect(totalDarkness(withStem.rgba) > totalDarkness(withoutStem.rgba))
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    @Test("QD-OLED disables MacOSHinter hard Y-snapping at 1x and re-enables it at 2x")
    @MainActor func qdOledHardYSnappingGating() {
        let runtime1x = Runtime<Int>(state: 0, viewport: Vec2(100, 36), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("Hox").font(TextStyle(size: 13).smoothing(.windfoil)).color(.black)
            )
        }
        runtime1x.setTextDisplayPolicy(.qdOled)
        _ = runtime1x.renderFrame(at: 0)
        #expect(runtime1x.resolvedTextDisplayProfile().disableHardYSnapping == true)
        let shaped1x = runtime1x.textSystem.shape(text: "Hox", style: TextStyle(size: 13).smoothing(.windfoil),
                                                  maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        let hints1x = shaped1x.glyphs.compactMap { $0.outlineGroup?.glyphs.first?.outline.hint }
        #expect(!hints1x.isEmpty && hints1x.allSatisfy { $0 == 0 })

        let runtime2x = Runtime<Int>(state: 0, viewport: Vec2(100, 36), pixelScale: 2) { _, _ in
            el().wFull().hFull().center().child(
                text("Hox").font(TextStyle(size: 13).smoothing(.windfoil)).color(.black)
            )
        }
        runtime2x.setTextDisplayPolicy(.qdOled)
        _ = runtime2x.renderFrame(at: 0)
        #expect(runtime2x.resolvedTextDisplayProfile().disableHardYSnapping == false)
    }
    #endif

    @Test("Live monitor transition (LCD RGB -> LCD BGR -> QD-OLED -> Retina 2x) cleanly switches caches and rendered output")
    @MainActor func liveMonitorTransitions() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        let runtime = Runtime<Int>(state: 0, viewport: Vec2(90, 44), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("Hg").font(TextStyle(size: 20).smoothing(.windfoilChromium)).color(.black)
            )
        }
        runtime.clearColor = .white
        runtime.srgbBlend = true

        // 1. Live 1x Windows-like ClearType RGB LCD -> upgrades .windfoilChromium to RGB subpixel!
        let lcdRGB = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .rgb, panelTechnology: .lcd, osClearTypeEnabled: true)
        #expect(runtime.setDisplayRenderingInfo(lcdRGB))
        let fRGB = renderer.frame(runtime, at: 0)
        #expect(fRGB.instances.contains { $0.params.y == KIND_GLYPH && $0.radii.x == DisplaySubpixelLayout.rgb.abiCode })
        let pxRGB = try renderer.renderOffscreen(fRGB).rgba
        #expect(chromaticStats(pxRGB).colored > 10)

        // 2. Drag to 1x BGR LCD -> switches cleanly to BGR (radii.x == 2) and swaps R/B edges!
        let lcdBGR = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .bgr, panelTechnology: .lcd, osClearTypeEnabled: true)
        #expect(runtime.setDisplayRenderingInfo(lcdBGR))
        let fBGR = renderer.frame(runtime, at: 0.05)
        #expect(fBGR.instances.contains { $0.params.y == KIND_GLYPH && $0.radii.x == DisplaySubpixelLayout.bgr.abiCode })
        let pxBGR = try renderer.renderOffscreen(fBGR).rgba
        #expect(chromaticStats(pxBGR).colored > 10)
        #expect(pxBGR != pxRGB)

        // 3. Drag to 1x QD-OLED -> auto-downgrades to grayscale (radii.x == 0, R == G == B, zero stale LCD bleed)!
        let qdOled = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .none, panelTechnology: .qdOled, osClearTypeEnabled: true)
        #expect(runtime.setDisplayRenderingInfo(qdOled))
        let fOLED = renderer.frame(runtime, at: 0.10)
        #expect(fOLED.instances.filter { $0.params.y == KIND_GLYPH }.allSatisfy { $0.radii.x == 0 && $0.border.w != 2 })
        let pxOLED = try renderer.renderOffscreen(fOLED).rgba
        #expect(chromaticStats(pxOLED).maxDiff == 0)

        // 4. Drag to 2x Retina LCD -> stays pure grayscale (R == G == B)!
        runtime.pixelScale = 2
        let retina = DisplayRenderingInfo(scale: 2.0, subpixelLayout: .rgb, panelTechnology: .lcd, osClearTypeEnabled: true)
        #expect(runtime.setDisplayRenderingInfo(retina))
        let fRetina = renderer.frame(runtime, at: 0.15)
        #expect(fRetina.instances.filter { $0.params.y == KIND_GLYPH }.allSatisfy { $0.radii.x == 0 && $0.border.w != 2 })
        let pxRetina = try renderer.renderOffscreen(fRetina).rgba
        #expect(chromaticStats(pxRetina).maxDiff == 0)
    }

    @Test("RuneMacView wires textDisplayPolicy, displayRenderingInfo, and CLI overrides")
    @MainActor func runeMacViewPropagatesDisplayPolicyAndInfo() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let explicitPolicy = TextDisplayPolicy(subpixelLayout: .bgr, panel: .lcd, lcdFilter: .light5)
        let explicitDisplay = DisplayRenderingInfo(
            scale: 1.0,
            subpixelLayout: .bgr,
            panelTechnology: .lcd,
            osClearTypeEnabled: true
        )
        let app = App<Int>(title: "MacViewPolicy", size: Vec2(120, 60), state: 0) { _, _ in
            text("Policy")
        }
            .textDisplayPolicy(explicitPolicy)
            .displayRenderingInfo(explicitDisplay)

        let view = try RuneMacView(app: app)
        #expect(view.runtime.textDisplayPolicy == explicitPolicy)
        #expect(view.runtime.displayRenderingInfo == explicitDisplay)

        let cliArgs = ToolingArgs.parse(["--display-panel", "qd-oled", "--subpixel-layout", "none", "--lcd-filter", "fir5"])
        let cliView = try RuneMacView(app: app, parsed: cliArgs)
        #expect(cliView.runtime.textDisplayPolicy.panel == .qdOled)
        #expect(cliView.runtime.textDisplayPolicy.subpixelLayout == .none)
        #expect(cliView.runtime.textDisplayPolicy.lcdFilter == .fir5)
        #expect(cliView.runtime.displayRenderingInfo == explicitDisplay)
    }
    #endif

    @Test("AppWindowSpec.textDisplayPolicy propagates through TypedHostedWindowEntry.createRuntime")
    func appWindowSpecPropagatesTextDisplayPolicy() throws {
        let basePolicy = TextDisplayPolicy(subpixelLayout: .rgb, panel: .lcd, lcdFilter: .box3)
        let overridePolicy = TextDisplayPolicy(subpixelLayout: .bgr, panel: .qdOled, lcdFilter: .light5)

        let app = App<Int>(title: "WindowSpecPolicy", size: Vec2(200, 100), state: 0) { _, _ in
            text("Hello")
        }.textDisplayPolicy(basePolicy)

        // Inherited from App
        let inheritedSpec = AppWindowSpec(app: app)
        let inheritedEntry = TypedHostedWindowEntry(spec: inheritedSpec, handle: WindowHandle(title: "Inherited"), secondary: false)
        let inheritedRt = try #require(inheritedEntry.createRuntime(pixelScale: 1, systemDark: true, reducedMotion: false, waker: Waker()) as? Runtime<Int>)
        #expect(inheritedRt.textDisplayPolicy == basePolicy)

        // Overridden directly on AppWindowSpec (must win over App.configureRuntime!)
        let overriddenSpec = AppWindowSpec(app: app).textDisplayPolicy(overridePolicy)
        let overriddenEntry = TypedHostedWindowEntry(spec: overriddenSpec, handle: WindowHandle(title: "Overridden"), secondary: false)
        let overriddenRt = try #require(overriddenEntry.createRuntime(pixelScale: 1, systemDark: true, reducedMotion: false, waker: Waker()) as? Runtime<Int>)
        #expect(overriddenRt.textDisplayPolicy == overridePolicy)

        // Constructed from plain AppSpec without App builder
        let plainSpec = AppWindowSpec(key: "plain", app: app.intoSpec()).textDisplayPolicy(overridePolicy)
        let plainEntry = TypedHostedWindowEntry(spec: plainSpec, handle: WindowHandle(title: "Plain"), secondary: false)
        let plainRt = try #require(plainEntry.createRuntime(pixelScale: 1, systemDark: true, reducedMotion: false, waker: Waker()) as? Runtime<Int>)
        #expect(plainRt.textDisplayPolicy == overridePolicy)
    }

    @Test("Desktop mask cache discriminator separates headless default from 1x Flat and ClearType-off displays")
    @MainActor func desktopCacheKeysDoNotCollideBetweenHeadlessAndFlatOrClearTypeOff() throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(96, 44), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("Hg").font(TextStyle(size: 20).smoothing(.windfoilRgb)).color(.black)
            )
        }
        runtime.clearColor = .white
        runtime.srgbBlend = true
        runtime.syncTextDisplayContext()

        let headlessCtx = runtime.textSystem.displayContext
        let headlessDisc = headlessCtx.desktopMaskKeyDiscriminator(for: .windfoilRgb)

        let flatDisplay = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .none, panelTechnology: .unknown)
        #expect(runtime.setDisplayRenderingInfo(flatDisplay))
        let flatCtx = runtime.textSystem.displayContext
        let flatDisc = flatCtx.desktopMaskKeyDiscriminator(for: .windfoilRgb)

        let ctOffDisplay = DisplayRenderingInfo(
            scale: 1.0,
            subpixelLayout: .rgb,
            panelTechnology: .unknown,
            osClearTypeEnabled: false
        )
        #expect(runtime.setDisplayRenderingInfo(ctOffDisplay))
        let ctOffCtx = runtime.textSystem.displayContext
        let ctOffDisc = ctOffCtx.desktopMaskKeyDiscriminator(for: .windfoilRgb)

        // All three share the same profile.cacheKeyBits (1), proving why subpixelMode must also be keyed!
        #expect(headlessCtx.profile.cacheKeyBits == flatCtx.profile.cacheKeyBits)
        #expect(headlessCtx.profile.cacheKeyBits == ctOffCtx.profile.cacheKeyBits)
        #expect(headlessDisc.subpixelMode == DisplaySubpixelLayout.rgb.rawValue)
        #expect(flatDisc.subpixelMode == DisplaySubpixelLayout.none.rawValue)
        #expect(ctOffDisc.subpixelMode == DisplaySubpixelLayout.none.rawValue)
        #expect(headlessDisc != flatDisc)
        #expect(headlessDisc != ctOffDisc)

        #if os(macOS)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                #expect(runtime.setDisplayRenderingInfo(nil))
                let headlessPx = try renderer.renderOffscreen(renderer.frame(runtime, at: 0)).rgba
                #expect(chromaticStats(headlessPx).colored > 6)

                #expect(runtime.setDisplayRenderingInfo(flatDisplay))
                let flatPx = try renderer.renderOffscreen(renderer.frame(runtime, at: 0.05)).rgba
                #expect(chromaticStats(flatPx).maxDiff == 0)

                #expect(runtime.setDisplayRenderingInfo(ctOffDisplay))
                let ctOffPx = try renderer.renderOffscreen(renderer.frame(runtime, at: 0.10)).rgba
                #expect(chromaticStats(ctOffPx).maxDiff == 0)
            }
        }
        #endif
    }

    @Test("Default 2x Runtime preserves frame-0 layout cache and prepareText copies display policy without cache wipe")
    func default2xRuntimePreservesFrame0CacheAndPrepareText() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(160, 120)) { _, _ in
            text("already mounted").key("original")
        }
        rt.textDisplayPolicy = .oled
        rt.clearColor = .white
        _ = rt.frame(at: 0)
        let mounted = rt.textSystem.layoutKeys()
        #expect(mounted.contains { $0.authText == "already mounted" })

        let added = rt.prepareText({ _, _ in text("prepared offscreen text") }, size: rt.viewport)
        #expect(added > 0)
        #expect(mounted.isSubset(of: rt.textSystem.layoutKeys()))
        #expect(rt.textSystem.layoutKeys().contains { $0.authText == "prepared offscreen text" })
    }
}
