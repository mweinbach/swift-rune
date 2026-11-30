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

    // MARK: - 4. Wave 4 End-to-End 2D Subpixel Geometry & OLED Tests

    private func maxChannelDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        precondition(a.count == b.count)
        return zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }

    private func pixelAt(_ rgba: [UInt8], width: Int, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let i = (y * width + x) * 4
        return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]), Int(rgba[i + 3]))
    }

    private func pixelLuma(_ rgba: [UInt8], width: Int, x: Int, y: Int) -> Int {
        let p = pixelAt(rgba, width: width, x: x, y: y)
        return (p.r + p.g + p.b) / 3
    }

    /// Aggregates directional channel sums on crisp vertical (left/right) and horizontal (top/bottom)
    /// white-on-black glyph edges, isolating pure horizontal vs pure vertical transitions.
    private struct EdgeSignatures {
        var leftCount = 0
        var leftR = 0, leftG = 0, leftB = 0
        var rightCount = 0
        var rightR = 0, rightG = 0, rightB = 0
        var topCount = 0
        var topR = 0, topG = 0, topB = 0
        var bottomCount = 0
        var bottomR = 0, bottomG = 0, bottomB = 0
    }

    private func measureEdgeSignatures(_ rgba: [UInt8], width: Int, height: Int) -> EdgeSignatures {
        var sig = EdgeSignatures()
        guard width >= 4, height >= 4 else { return sig }
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let p = pixelAt(rgba, width: width, x: x, y: y)
                let luma = (p.r + p.g + p.b) / 3
                guard luma > 10 && luma < 245 else { continue }
                let dx = pixelLuma(rgba, width: width, x: x + 1, y: y) - pixelLuma(rgba, width: width, x: x - 1, y: y)
                let dy = pixelLuma(rgba, width: width, x: x, y: y + 1) - pixelLuma(rgba, width: width, x: x, y: y - 1)
                if abs(dx) >= 60 && abs(dy) <= 15 {
                    if dx > 0 {
                        sig.leftCount += 1
                        sig.leftR += p.r; sig.leftG += p.g; sig.leftB += p.b
                    } else {
                        sig.rightCount += 1
                        sig.rightR += p.r; sig.rightG += p.g; sig.rightB += p.b
                    }
                } else if abs(dy) >= 60 && abs(dx) <= 15 {
                    if dy > 0 {
                        sig.topCount += 1
                        sig.topR += p.r; sig.topG += p.g; sig.topB += p.b
                    } else {
                        sig.bottomCount += 1
                        sig.bottomR += p.r; sig.bottomG += p.g; sig.bottomB += p.b
                    }
                }
            }
        }
        return sig
    }

    @Test("Conversion helpers, lcdOutlineCoverageMode, ClearType 2D fallback, and rotation cache discriminators")
    func conversionHelpersCoverageModesAndContextGating() {
        // 1. SubpixelGeometryDescriptor -> RenderSubpixelGeometry bit-exact packing.
        let pentile = SubpixelGeometryDescriptor.pentileDiamond
        let renderGeom = pentile.toRenderSubpixelGeometry()
        let packed = pentile.packedUniforms
        #expect(renderGeom.red == packed.0)
        #expect(renderGeom.green == packed.1)
        #expect(renderGeom.blue == packed.2)
        #expect(renderGeom.params == packed.3)
        #expect(renderGeom.isActive)

        // 2. toOutlineSubpixel2D: cached atlas zeroes horizontal R/B offsets for parity-flip geometry
        //    while preserving offsetY and Metamer filter radii; non-cached preserves exact offsets.
        let direct2D = pentile.toOutlineSubpixel2D(forCachedAtlas: false)
        #expect(direct2D.red == SIMD4<Float>(-0.25, 0.0, 0.70, 0.65))
        #expect(direct2D.green == SIMD4<Float>(0.0, 0.0, 0.50, 0.50))
        #expect(direct2D.blue == SIMD4<Float>(0.25, 0.0, 0.70, 0.65))
        #expect(direct2D.strength == 0.75)

        let cachedPentile2D = pentile.toOutlineSubpixel2D(forCachedAtlas: true)
        #expect(cachedPentile2D.red == SIMD4<Float>(0.0, 0.0, 0.70, 0.65))
        #expect(cachedPentile2D.green == SIMD4<Float>(0.0, 0.0, 0.50, 0.50))
        #expect(cachedPentile2D.blue == SIMD4<Float>(0.0, 0.0, 0.70, 0.65))
        #expect(cachedPentile2D.strength == 0.75)

        let customParityY = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.15, filterRadiusX: 0.68, filterRadiusY: 0.64),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.10, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.15, filterRadiusX: 0.68, filterRadiusY: 0.64),
            checkerboardParityFlip: true,
            subpixelStrength: 0.80
        )
        let cachedCustomParity = customParityY.toOutlineSubpixel2D(forCachedAtlas: true)
        #expect(cachedCustomParity.red == SIMD4<Float>(0.0, 0.15, 0.68, 0.64))
        #expect(cachedCustomParity.blue == SIMD4<Float>(0.0, 0.15, 0.68, 0.64))

        // At 90° CW (`parityFlipVertical == true`), cached atlas zeroes offsetY while keeping static offsetX!
        let pentile90Cached = pentile.rotated(by: 90).toOutlineSubpixel2D(forCachedAtlas: true)
        #expect(pentile90Cached.red == SIMD4<Float>(0.0, 0.0, 0.65, 0.70))
        #expect(pentile90Cached.blue == SIMD4<Float>(0.0, 0.0, 0.65, 0.70))
        let customParity90Cached = customParityY.rotated(by: 90).toOutlineSubpixel2D(forCachedAtlas: true)
        #expect(customParity90Cached.red == SIMD4<Float>(-0.15, 0.0, 0.64, 0.68))
        #expect(customParity90Cached.green == SIMD4<Float>(0.10, 0.0, 0.50, 0.50))
        #expect(customParity90Cached.blue == SIMD4<Float>(-0.15, 0.0, 0.64, 0.68))

        let qdCached = SubpixelGeometryDescriptor.qdOledTriangular.toOutlineSubpixel2D(forCachedAtlas: true)
        #expect(qdCached == SubpixelGeometryDescriptor.qdOledTriangular.toOutlineSubpixel2D(forCachedAtlas: false))
        #expect(qdCached.red == SubpixelGeometryDescriptor.qdOledTriangular.red.packed)

        // 3. lcdOutlineCoverageMode maps 1D horizontal (3/5/6), vertical (7/8/9), 2D (10/11/12), grayscale (0).
        #expect(lcdOutlineCoverageMode(layout: .none, filter: .box3) == 0)
        #expect(lcdOutlineCoverageMode(layout: .unknown, filter: .fir5) == 0)
        for h: DisplaySubpixelLayout in [.rgb, .bgr] {
            #expect(lcdOutlineCoverageMode(layout: h, filter: .box3) == 3)
            #expect(lcdOutlineCoverageMode(layout: h, filter: .fir5) == 5)
            #expect(lcdOutlineCoverageMode(layout: h, filter: .light5) == 6)
        }
        for v: DisplaySubpixelLayout in [.vrgb, .vbgr] {
            #expect(lcdOutlineCoverageMode(layout: v, filter: .box3) == 7)
            #expect(lcdOutlineCoverageMode(layout: v, filter: .fir5) == 8)
            #expect(lcdOutlineCoverageMode(layout: v, filter: .light5) == 9)
        }
        let all2D: [DisplaySubpixelLayout] = [
            .pentileDiamond, .qdOledTriangular, .sStripeRgb, .sStripeGrb,
            .largeBlueRgb, .woledRwbg, .woledRgwb, .custom,
        ]
        for layout2D in all2D {
            #expect(lcdOutlineCoverageMode(layout: layout2D, filter: .box3) == 10)
            #expect(lcdOutlineCoverageMode(layout: layout2D, filter: .fir5) == 11)
            #expect(lcdOutlineCoverageMode(layout: layout2D, filter: .light5) == 12)
        }

        // 4. ResolvedTextContext.effectiveSubpixel: 2D activates Windfoil modes and forces ClearType to `.none`.
        let qdRt = Runtime<Int>(state: 0, viewport: Vec2(64, 32), pixelScale: 1) { _, _ in text("H") }
        qdRt.clearColor = .white
        qdRt.setTextDisplayPolicy(.qdOledSubpixel)
        qdRt.syncTextDisplayContext()
        let qdCtx = qdRt.textSystem.displayContext
        #expect(qdCtx.effectiveSubpixel(for: .windfoil, dualSourceSupported: true) == .qdOledTriangular)
        #expect(qdCtx.effectiveSubpixel(for: .windfoilChromium, dualSourceSupported: true) == .qdOledTriangular)
        #expect(qdCtx.effectiveSubpixel(for: .windfoilRgb, dualSourceSupported: true) == .qdOledTriangular)
        #expect(qdCtx.effectiveSubpixel(for: .clearType, dualSourceSupported: true) == .none)
        #expect(qdCtx.effectiveSubpixel(for: .slug, dualSourceSupported: true) == .none)
        #expect(qdCtx.effectiveSubpixel(for: .on, dualSourceSupported: true) == .none)

        // Real RGB-stripe OLED under auto + oledSubpixelRendering enables Windfoil & ClearType at 1x, downgrades at 2x.
        let joled1x = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .rgb, panelTechnology: .rgbStripeOled)
        qdRt.setTextDisplayPolicy(TextDisplayPolicy.default.oledSubpixelRendering(true))
        qdRt.setDisplayRenderingInfo(joled1x)
        let joledCtx1x = qdRt.textSystem.displayContext
        #expect(joledCtx1x.effectiveSubpixel(for: .windfoil, dualSourceSupported: true) == .rgb)
        #expect(joledCtx1x.effectiveSubpixel(for: .windfoilChromium, dualSourceSupported: true) == .rgb)
        #expect(joledCtx1x.effectiveSubpixel(for: .windfoilRgb, dualSourceSupported: true) == .rgb)
        #expect(joledCtx1x.effectiveSubpixel(for: .clearType, dualSourceSupported: true) == .rgb)

        qdRt.pixelScale = 2.0
        qdRt.setDisplayRenderingInfo(DisplayRenderingInfo(scale: 2.0, subpixelLayout: .rgb, panelTechnology: .rgbStripeOled))
        let joledCtx2x = qdRt.textSystem.displayContext
        #expect(joledCtx2x.effectiveSubpixel(for: .windfoilChromium, dualSourceSupported: true) == .none)
        #expect(joledCtx2x.effectiveSubpixel(for: .windfoilRgb, dualSourceSupported: true) == .none)

        // 5. DesktopMaskKeyDiscriminator isolates all 4 rotations of QD-OLED via geometryHash even with identical effectiveSubpixel.
        qdRt.pixelScale = 1.0
        qdRt.setTextDisplayPolicy(.qdOledSubpixel)
        var rotDiscriminators: Set<ResolvedTextContext.DesktopMaskKeyDiscriminator> = []
        for deg: UInt16 in [0, 90, 180, 270] {
            qdRt.setDisplayRenderingInfo(DisplayRenderingInfo(scale: 1.0, panelTechnology: .qdOled, rotationDegrees: deg))
            let disc = qdRt.textSystem.displayContext.desktopMaskKeyDiscriminator(for: .windfoilChromium)
            #expect(disc.subpixelMode == DisplaySubpixelLayout.qdOledTriangular.rawValue)
            #expect(disc.geometryHash != 0)
            rotDiscriminators.insert(disc)
        }
        #expect(rotDiscriminators.count == 4)
    }

    #if canImport(Metal)
    @MainActor
    private func renderAllBackends(
        _ frame: RenderFrame,
        metal: MetalRenderer,
        maxDiffMetalCPU: Int = 3,
        maxDiffGLCPU: Int = 3,
        label: String
    ) throws -> (metal: [UInt8], cpu: [UInt8]) {
        let gpu = try metal.renderOffscreen(frame).rgba
        var cpuTarget = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &cpuTarget, threads: 1)
        var cpu = cpuTarget.toRGBA8Tight()
        // MetalRenderer.renderOffscreen and withTestGLTarget unpremultiply pixels with 0 < a < 255;
        // normalize CpuBoot's premultiplied RGBA8 identically before pixel-wise parity comparison.
        if frame.clearColor.w < 1.0 {
            for i in stride(from: 0, to: cpu.count, by: 4) {
                let a = cpu[i + 3]
                if a > 0 && a < 255 {
                    let af = Float(a) / 255.0
                    cpu[i] = UInt8(min(255.0, (Float(cpu[i]) / af).rounded()))
                    cpu[i + 1] = UInt8(min(255.0, (Float(cpu[i + 1]) / af).rounded()))
                    cpu[i + 2] = UInt8(min(255.0, (Float(cpu[i + 2]) / af).rounded()))
                }
            }
        }

        let mcDiff = maxChannelDiff(gpu, cpu)
        #expect(mcDiff <= maxDiffMetalCPU, "\(label): Metal vs CPU max channel diff=\(mcDiff)")

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                let glPixels = try capture(frame.width, frame.height) { try gl.draw(frame) }.rgba
                let gcDiff = maxChannelDiff(glPixels, cpu)
                #expect(gcDiff <= maxDiffGLCPU, "\(label): OpenGL vs CPU max channel diff=\(gcDiff)")
            }
        }
        #endif
        return (gpu, cpu)
    }

    @Test("1. PenTile Diamond uses direct uv.x == 5 path, alternates (px + py) & 1 R/B parity, widens R/B Metamer aperture, and matches across Metal/GL/CPU")
    @MainActor func pentileDiamondEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        let runtime = Runtime<Int>(state: 0, viewport: Vec2(88, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("HI").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
            )
        }
        runtime.clearColor = .black
        runtime.srgbBlend = true
        runtime.setTextDisplayPolicy(.pentile.lcdFilter(.box3))

        let frame = renderer.frame(runtime, at: 0)
        #expect(frame.subpixelGeometry == SubpixelGeometryDescriptor.pentileDiamond.toRenderSubpixelGeometry())
        #expect(frame.requestsLCD)
        let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!glyphs.isEmpty)
        // PenTile MUST bypass resting position-independent R8 caching and emit direct outlines (`border.w == 2, uv.x == 5`).
        #expect(glyphs.allSatisfy { $0.radii.w > 0 && $0.border.w == 2 && $0.uv.x == 5.0 && $0.uv.y == 0.0 })

        // Defense-in-depth: GlyphAtlas.lcdMask also refuses checkerboardParityFlip geometries.
        let shaped = runtime.textSystem.shape(text: "H", style: TextStyle(size: 26).smoothing(.windfoilChromium),
                                              maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        if let group = shaped.glyphs.first?.outlineGroup {
            #expect(runtime.textSystem.glyphAtlas.lcdMask(for: group, layout: .pentileDiamond, filter: .box3) == nil)
        }

        let (gpu, _) = try renderAllBackends(frame, metal: renderer, label: "PenTile Diamond")
        #expect(chromaticStats(gpu).colored > 15)

        // Verify screen-space ((px + py) & 1) checkerboard R/B alternation on rising vertical stem edges:
        //   - Even parity ((x + y) & 1 == 0): R at -0.25 (outside), B at +0.25 (inside) -> B > R
        //   - Odd parity  ((x + y) & 1 == 1): parity flip swaps R/B -> R > B
        var evenBminusR = 0
        var oddRminusB = 0
        var evenCount = 0
        var oddCount = 0
        var metamerSkirtPixels = 0
        for y in 1..<(frame.height - 1) {
            for x in 1..<(frame.width - 1) {
                let p = pixelAt(gpu, width: frame.width, x: x, y: y)
                // Metamer low-pass wider R/B aperture (rx = 0.70) extends soft chroma just outside sharp Green (rx = 0.50).
                if p.g <= 2 && max(p.r, p.b) >= 8 {
                    metamerSkirtPixels += 1
                }
                let luma = (p.r + p.g + p.b) / 3
                guard luma > 15 && luma < 240 else { continue }
                let dx = pixelLuma(gpu, width: frame.width, x: x + 1, y: y) - pixelLuma(gpu, width: frame.width, x: x - 1, y: y)
                let dy = pixelLuma(gpu, width: frame.width, x: x, y: y + 1) - pixelLuma(gpu, width: frame.width, x: x, y: y - 1)
                if dx >= 60 && abs(dy) <= 15 {
                    if ((x + y) & 1) == 0 {
                        evenBminusR += (p.b - p.r)
                        evenCount += 1
                    } else {
                        oddRminusB += (p.r - p.b)
                        oddCount += 1
                    }
                }
            }
        }
        #expect(evenCount >= 4 && oddCount >= 4, "Expected rising vertical edge pixels on both parities")
        #expect(evenBminusR > 60, "Even checkerboard parity should favor Blue on rising edge (sum B-R=\(evenBminusR))")
        #expect(oddRminusB > 60, "Odd checkerboard parity should flip to favor Red on rising edge (sum R-B=\(oddRminusB))")
        #expect(metamerSkirtPixels > 0, "Expected wider R/B Metamer aperture skirt outside sharp Green support")
    }

    @Test("2. S-Stripe RGB vs S-Stripe GRB produce full-height large Blue right edge and exact vertical R<->G swap across Metal/GL/CPU")
    @MainActor func sStripeRgbVsGrbEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        func renderSStripe(_ policy: TextDisplayPolicy, label: String) throws -> (frame: RenderFrame, rgba: [UInt8]) {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(96, 48), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    text("H=").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
                )
            }
            runtime.clearColor = .black
            runtime.srgbBlend = true
            runtime.setTextDisplayPolicy(policy.lcdFilter(.fir5))

            let frame = renderer.frame(runtime, at: 0)
            let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
            #expect(!glyphs.isEmpty)
            // Resting non-parity 2D geometry uses cached 3×-wide [R, G, B] R8 atlas (`radii.x == 1.0, radii.w == 0`).
            #expect(glyphs.allSatisfy { $0.radii.x == 1.0 && $0.radii.w == 0 && $0.uv.z == 0 })
            #expect(frame.requestsLCD)
            let (gpu, _) = try renderAllBackends(frame, metal: renderer, label: label)
            return (frame, gpu)
        }

        let rgb = try renderSStripe(.sStripe, label: "S-Stripe RGB")
        let grb = try renderSStripe(.sStripeGrb, label: "S-Stripe GRB")
        #expect(rgb.frame.subpixelGeometry == SubpixelGeometryDescriptor.sStripeRgb.toRenderSubpixelGeometry())
        #expect(grb.frame.subpixelGeometry == SubpixelGeometryDescriptor.sStripeGrb.toRenderSubpixelGeometry())

        // Exact pixel-for-pixel R <-> G swap with identical Blue channel!
        var swappedRGCount = 0
        for i in stride(from: 0, to: rgb.rgba.count, by: 4) {
            #expect(abs(Int(rgb.rgba[i]) - Int(grb.rgba[i + 1])) <= 1)
            #expect(abs(Int(rgb.rgba[i + 1]) - Int(grb.rgba[i])) <= 1)
            #expect(abs(Int(rgb.rgba[i + 2]) - Int(grb.rgba[i + 2])) <= 1)
            if abs(Int(rgb.rgba[i]) - Int(rgb.rgba[i + 1])) > 10 { swappedRGCount += 1 }
        }
        #expect(swappedRGCount > 15, "Expected distinct vertical R/G separation on horizontal bars")

        let sigRgb = measureEdgeSignatures(rgb.rgba, width: rgb.frame.width, height: rgb.frame.height)
        let sigGrb = measureEdgeSignatures(grb.rgba, width: grb.frame.width, height: grb.frame.height)
        // Left vertical edge (inside right): Blue (+0.25) > R, G (-0.25). Right vertical edge: R, G > Blue.
        #expect(sigRgb.leftCount > 0 && sigRgb.leftB > sigRgb.leftR && sigRgb.leftB > sigRgb.leftG)
        #expect(sigRgb.rightCount > 0 && sigRgb.rightR > sigRgb.rightB && sigRgb.rightG > sigRgb.rightB)
        // Top horizontal edge (inside down): S-Stripe RGB has G (+0.25) > B (0) > R (-0.25); GRB swaps to R > B > G.
        #expect(sigRgb.topCount > 0 && sigRgb.topG > sigRgb.topB && sigRgb.topB > sigRgb.topR)
        #expect(sigGrb.topCount > 0 && sigGrb.topR > sigGrb.topB && sigGrb.topB > sigGrb.topG)
        // Bottom horizontal edge (inside up): S-Stripe RGB has R > B > G; GRB has G > B > R.
        #expect(sigRgb.bottomCount > 0 && sigRgb.bottomR > sigRgb.bottomB && sigRgb.bottomB > sigRgb.bottomG)
        #expect(sigGrb.bottomCount > 0 && sigGrb.bottomG > sigGrb.bottomB && sigGrb.bottomB > sigGrb.bottomR)
    }

    @Test("3. Asymmetric Large-Blue RGB shifts R < G < B horizontally with wider Blue reconstruction ramp across Metal/GL/CPU")
    @MainActor func asymmetricLargeBlueEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        let runtime = Runtime<Int>(state: 0, viewport: Vec2(88, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("HI").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
            )
        }
        runtime.clearColor = .black
        runtime.srgbBlend = true
        runtime.setTextDisplayPolicy(.largeBlue.lcdFilter(.box3))

        let frame = renderer.frame(runtime, at: 0)
        #expect(frame.subpixelGeometry == SubpixelGeometryDescriptor.largeBlueRgb.toRenderSubpixelGeometry())
        #expect(frame.requestsLCD)
        let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!glyphs.isEmpty && glyphs.allSatisfy { $0.radii.x == 1.0 && $0.radii.w == 0 && $0.uv.z == 0 })

        let (gpu, _) = try renderAllBackends(frame, metal: renderer, label: "Large-Blue RGB")
        let sig = measureEdgeSignatures(gpu, width: frame.width, height: frame.height)
        // Horizontal order R (-0.375) < G (-0.125) < B (+0.250):
        // Left edge (inside +X): B > G > R. Right edge (inside -X): R > G > B.
        #expect(sig.leftCount > 0 && sig.leftB > sig.leftG && sig.leftG > sig.leftR)
        #expect(sig.rightCount > 0 && sig.rightR > sig.rightG && sig.rightG > sig.rightB)

        // Wider Blue filterRadiusX (0.62 vs Green 0.52) bounds Blue's maximum horizontal 1-px slope
        // (`<= 1 / (2 * 0.62)`) strictly below sharper Green's slope (`<= 1 / (2 * 0.52)`) on vertical stems,
        // and produces distinct output from standard equal-width RGB stripe.
        let stdRt = Runtime<Int>(state: 0, viewport: Vec2(88, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("HI").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
            )
        }
        stdRt.clearColor = .black
        stdRt.srgbBlend = true
        stdRt.setTextDisplayPolicy(.lcdRGB.lcdFilter(.box3))
        let stdPx = try renderer.renderOffscreen(renderer.frame(stdRt, at: 0)).rgba
        #expect(gpu != stdPx)

        var maxGreenStep = 0
        var maxBlueStep = 0
        for y in 1..<(frame.height - 1) {
            for x in 1..<(frame.width - 1) {
                let c = pixelAt(gpu, width: frame.width, x: x, y: y)
                let next = pixelAt(gpu, width: frame.width, x: x + 1, y: y)
                let dy = abs(pixelLuma(gpu, width: frame.width, x: x, y: y + 1) - pixelLuma(gpu, width: frame.width, x: x, y: y - 1))
                if dy <= 10 {
                    maxGreenStep = max(maxGreenStep, abs(next.g - c.g))
                    maxBlueStep = max(maxBlueStep, abs(next.b - c.b))
                }
            }
        }
        #expect(maxBlueStep > 100 && maxGreenStep > maxBlueStep + 10,
                "Wider Blue aperture (rx=0.62) should have gentler peak slope than sharper Green (rx=0.52): maxGreenStep=\(maxGreenStep), maxBlueStep=\(maxBlueStep)")
    }

    @Test("4. QD-OLED Triangular (explicit & detected opt-in) compensates vertical fringing and rotates axes cleanly across 0/90/180 degrees with cache invalidation")
    @MainActor func qdOledTriangularAndRotationEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        // A. Detected QD-OLED with `oledSubpixelRendering: true` resolves to rotated QD-OLED triangular + fir5
        //    and matches explicit `.qdOledSubpixel.lcdFilter(.fir5)` bit-for-bit.
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(96, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("H=").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
            )
        }
        runtime.clearColor = .black
        runtime.srgbBlend = true
        runtime.setTextDisplayPolicy(TextDisplayPolicy.default.oledSubpixelRendering(true))

        // 0° orientation
        let qd0 = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .rgb, panelTechnology: .qdOled, rotationDegrees: 0)
        #expect(runtime.setDisplayRenderingInfo(qd0))
        let frame0 = renderer.frame(runtime, at: 0)
        #expect(frame0.subpixelGeometry == SubpixelGeometryDescriptor.qdOledTriangular.toRenderSubpixelGeometry())
        #expect(frame0.requestsLCD)
        let glyphs0 = frame0.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!glyphs0.isEmpty && glyphs0.allSatisfy { $0.radii.x == 1.0 && $0.radii.w == 0 && $0.uv.z == 0 })
        let (px0, _) = try renderAllBackends(frame0, metal: renderer, label: "QD-OLED 0°")

        // Verify explicit `.qdOledSubpixel.lcdFilter(.fir5)` produces identical pixels at 0°.
        let explicitRt = Runtime<Int>(state: 0, viewport: Vec2(96, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("H=").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
            )
        }
        explicitRt.clearColor = .black
        explicitRt.srgbBlend = true
        explicitRt.setTextDisplayPolicy(.qdOledSubpixel.lcdFilter(.fir5))
        let explicitPx = try renderer.renderOffscreen(renderer.frame(explicitRt, at: 0)).rgba
        #expect(maxChannelDiff(px0, explicitPx) == 0)

        // Verify resting cached 2D R8 atlas matches direct `uv.x == 5` outline rendering within 2 LSB!
        let shaped = runtime.textSystem.shape(text: "H=", style: TextStyle(size: 26).smoothing(.windfoilChromium),
                                              maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        if let firstGroup = shaped.glyphs.first?.outlineGroup,
           let cachedEntry = runtime.textSystem.glyphAtlas.lcdMask(
               for: firstGroup, layout: .qdOledTriangular, filter: .fir5, geometry: .qdOledTriangular
           ) {
            let rect = SIMD4<Float>(10, 10, firstGroup.size.x, firstGroup.size.y)
            let ink = SIMD4<Float>(1, 1, 1, 1)
            let gamma = runtime.textSystem.coverageExponent(ink, mode: .windfoilChromium, srgbBlend: true)
            let cachedQuad = RenderInstance(
                rect: rect,
                radii: SIMD4(1.0, 0, 0, 0),
                fill: ink,
                params: SIMD4(0, KIND_GLYPH, Float(cachedEntry.page), gamma),
                uv: SIMD4(Float(cachedEntry.pixelOrigin.x), Float(cachedEntry.pixelOrigin.y), 0, 0)
            )
            var directInsts: [RenderInstance] = []
            var directMarks: [UInt32] = []
            #expect(firstGroup.appendInstances(
                into: &directInsts, marks: &directMarks, rect: rect,
                ink: ink, gamma: gamma,
                subpixelLayout: .qdOledTriangular, lcdFilter: .fir5, clip: NO_CLIP, fade: .zero
            ))
            #expect(directInsts.allSatisfy { $0.border.w == 2 && $0.uv.x == 5.0 && $0.uv.y == LcdFilterMode.fir5.abiCode })
            let snapshot = runtime.textSystem.glyphAtlas.framePages()
            let outlines = try #require(runtime.textSystem.glyphAtlas.withOutlineStore { $0.snapshot(requestsLCD: true) })
            var singleCachedFrame = RenderFrame(
                width: frame0.width, height: frame0.height, srgbBlend: true, clearColor: frame0.clearColor,
                glyphs: snapshot.bases[0], glyphPages: snapshot.bases.count > 1 ? snapshot.bases : [],
                outlines: nil, instances: [cachedQuad],
                subpixelGeometry: frame0.subpixelGeometry
            )
            singleCachedFrame.glyphPageFills = snapshot.fills
            let singleDirectFrame = RenderFrame(
                width: frame0.width, height: frame0.height, srgbBlend: true, clearColor: frame0.clearColor,
                outlines: outlines, instances: directInsts,
                subpixelGeometry: frame0.subpixelGeometry
            )
            let cachedSingle = try renderer.renderOffscreen(singleCachedFrame).rgba
            let directSingle = try renderer.renderOffscreen(singleDirectFrame).rgba
            #expect(maxChannelDiff(cachedSingle, directSingle) <= 2)
        }

        // Physical 0° QD-OLED: Green top (-0.25), R bottom-left (-0.25, +0.25), B bottom-right (+0.25, +0.25).
        // Top horizontal edge (inside down): R & B > G. Bottom horizontal edge (inside up): G > R & B.
        let sig0 = measureEdgeSignatures(px0, width: frame0.width, height: frame0.height)
        #expect(sig0.topCount > 0 && sig0.topR > sig0.topG && sig0.topB > sig0.topG)
        #expect(sig0.bottomCount > 0 && sig0.bottomG > sig0.bottomR && sig0.bottomG > sig0.bottomB)
        #expect(sig0.leftCount > 0 && sig0.leftB > sig0.leftG && sig0.leftG > sig0.leftR)

        // B. Rotate SAME runtime to 90° CW -> cache MUST invalidate cleanly & rotate compensation axes!
        let qd90 = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .rgb, panelTechnology: .qdOled, rotationDegrees: 90)
        #expect(runtime.setDisplayRenderingInfo(qd90))
        let frame90 = renderer.frame(runtime, at: 0.05)
        #expect(frame90.subpixelGeometry == SubpixelGeometryDescriptor.qdOledTriangular.rotated(by: 90).toRenderSubpixelGeometry())
        let (px90, _) = try renderAllBackends(frame90, metal: renderer, label: "QD-OLED 90°")
        #expect(px90 != px0, "90° rotation must invalidate caches and change rendered pixels")

        // At 90° CW: Green moves to (+0.25, 0) [right], Red to (-0.25, -0.25) [top-left], Blue to (-0.25, +0.25) [bottom-left].
        // Left vertical edge (inside right): G > R, B! Top horizontal edge (inside down): B > G > R!
        let sig90 = measureEdgeSignatures(px90, width: frame90.width, height: frame90.height)
        #expect(sig90.leftCount > 0 && sig90.leftG > sig90.leftR && sig90.leftG > sig90.leftB)
        #expect(sig90.rightCount > 0 && sig90.rightR > sig90.rightG && sig90.rightB > sig90.rightG)
        #expect(sig90.topCount > 0 && sig90.topB > sig90.topG && sig90.topG > sig90.topR)

        // C. Rotate SAME runtime to 180° -> vertical fringe compensation inverts vs 0°!
        let qd180 = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .rgb, panelTechnology: .qdOled, rotationDegrees: 180)
        #expect(runtime.setDisplayRenderingInfo(qd180))
        let frame180 = renderer.frame(runtime, at: 0.10)
        #expect(frame180.subpixelGeometry == SubpixelGeometryDescriptor.qdOledTriangular.rotated(by: 180).toRenderSubpixelGeometry())
        let (px180, _) = try renderAllBackends(frame180, metal: renderer, label: "QD-OLED 180°")
        #expect(px180 != px0 && px180 != px90)

        // At 180°: Green at (0, +0.25) [bottom], R/B at (y = -0.25) [top].
        // Top horizontal edge (inside down): G > R, B! Bottom horizontal edge (inside up): R, B > G!
        let sig180 = measureEdgeSignatures(px180, width: frame180.width, height: frame180.height)
        #expect(sig180.topCount > 0 && sig180.topG > sig180.topR && sig180.topG > sig180.topB)
        #expect(sig180.bottomCount > 0 && sig180.bottomR > sig180.bottomG && sig180.bottomB > sig180.bottomG)

        // D. Rotate back to 0° -> reproduces 0° output cleanly with no stale 180° GPU atlas residue!
        #expect(runtime.setDisplayRenderingInfo(qd0))
        let frameBack0 = renderer.frame(runtime, at: 0.15)
        let (pxBack0, _) = try renderAllBackends(frameBack0, metal: renderer, label: "QD-OLED back to 0°")
        #expect(maxChannelDiff(pxBack0, px0) == 0)
    }

    @Test("5. LG WOLED RWBG places Green right of Blue while newer WOLED RGWB places Green between Red and Blue across Metal/GL/CPU")
    @MainActor func woledRwbgVsRgwbEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        func renderWoled(_ policy: TextDisplayPolicy, label: String) throws -> (frame: RenderFrame, rgba: [UInt8]) {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(88, 48), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    text("HI").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
                )
            }
            runtime.clearColor = .black
            runtime.srgbBlend = true
            runtime.setTextDisplayPolicy(policy.lcdFilter(.fir5))

            let frame = renderer.frame(runtime, at: 0)
            let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
            #expect(!glyphs.isEmpty && glyphs.allSatisfy { $0.radii.x == 1.0 && $0.radii.w == 0 && $0.uv.z == 0 })
            let (gpu, _) = try renderAllBackends(frame, metal: renderer, label: label)
            return (frame, gpu)
        }

        let rwbg = try renderWoled(.woledRwbg, label: "WOLED RWBG")
        let rgwb = try renderWoled(.woledRgwb, label: "WOLED RGWB")
        #expect(rwbg.frame.subpixelGeometry == SubpixelGeometryDescriptor.woledRwbg.toRenderSubpixelGeometry())
        #expect(rgwb.frame.subpixelGeometry == SubpixelGeometryDescriptor.woledRgwb.toRenderSubpixelGeometry())
        #expect(rwbg.rgba != rgwb.rgba)

        // WOLED RWBG (R=-0.375, B=+0.125, G=+0.375): left edge G > B > R, right edge R > B > G.
        let sigRwbg = measureEdgeSignatures(rwbg.rgba, width: rwbg.frame.width, height: rwbg.frame.height)
        #expect(sigRwbg.leftCount > 0 && sigRwbg.leftG > sigRwbg.leftB && sigRwbg.leftB > sigRwbg.leftR)
        #expect(sigRwbg.rightCount > 0 && sigRwbg.rightR > sigRwbg.rightB && sigRwbg.rightB > sigRwbg.rightG)

        // WOLED RGWB (R=-0.375, G=-0.125, B=+0.375): left edge B > G > R, right edge R > G > B.
        let sigRgwb = measureEdgeSignatures(rgwb.rgba, width: rgwb.frame.width, height: rgwb.frame.height)
        #expect(sigRgwb.leftCount > 0 && sigRgwb.leftB > sigRgwb.leftG && sigRgwb.leftG > sigRgwb.leftR)
        #expect(sigRgwb.rightCount > 0 && sigRgwb.rightR > sigRgwb.rightG && sigRgwb.rightG > sigRgwb.rightB)
    }

    @Test("6. Real RGB-Stripe OLED uses horizontal RGB + OLED halation/stem-darkening at 1x and auto-downgrades to grayscale at 2x Retina")
    @MainActor func rgbStripeOledEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        // 1x: Standard horizontal RGB stripe + OLED halation mitigation on white-on-black.
        func renderWhiteOnBlack(policy: TextDisplayPolicy, scale: Float = 1, display: DisplayRenderingInfo? = nil) throws -> (RenderFrame, [UInt8]) {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(96, 44), pixelScale: scale) { _, _ in
                el().wFull().hFull().center().child(
                    text("HI").font(TextStyle(size: 20).smoothing(.windfoilChromium)).color(.white)
                )
            }
            rt.clearColor = .black
            rt.srgbBlend = true
            if let display { rt.setDisplayRenderingInfo(display) }
            rt.setTextDisplayPolicy(policy)
            let frame = renderer.frame(rt, at: 0)
            let (gpu, _) = try renderAllBackends(frame, metal: renderer, label: "RGB-Stripe OLED scale=\(scale)")
            return (frame, gpu)
        }

        let (oledFrame, oledPx) = try renderWhiteOnBlack(policy: .rgbStripeOled.lcdFilter(.fir5))
        let (_, lcdPx) = try renderWhiteOnBlack(policy: .lcdRGB.lcdFilter(.fir5))
        #expect(oledFrame.subpixelGeometry == .none)
        #expect(oledFrame.requestsLCD)
        let oledGlyphs = oledFrame.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!oledGlyphs.isEmpty && oledGlyphs.allSatisfy { $0.radii.x == DisplaySubpixelLayout.rgb.abiCode && $0.radii.w == 0 })
        #expect(chromaticStats(oledPx).colored > 10)
        // Standard horizontal RGB edge ordering: left B > G > R, right R > G > B.
        let sig = measureEdgeSignatures(oledPx, width: oledFrame.width, height: oledFrame.height)
        #expect(sig.leftCount > 0 && sig.leftB > sig.leftG && sig.leftG > sig.leftR)
        #expect(sig.rightCount > 0 && sig.rightR > sig.rightG && sig.rightG > sig.rightB)
        // OLED halation compensation reduces white-on-black blooming compared to LCD RGB!
        #expect(totalLuma(oledPx) > 500 && totalLuma(oledPx) < totalLuma(lcdPx))

        // 1x dark-on-light small text: OLED stem darkening stays active on `.rgbStripeOled`.
        func renderSmallDark(stem: Bool) throws -> (rgba: [UInt8], radius: Float) {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(96, 36), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    text("Hello").font(TextStyle(size: 13).smoothing(.windfoilChromium)).color(.black)
                )
            }
            rt.clearColor = .white
            rt.srgbBlend = true
            rt.setTextDisplayPolicy(TextDisplayPolicy.rgbStripeOled.stemDarkening(stem))
            let frame = renderer.frame(rt, at: 0)
            let shaped = rt.textSystem.shape(text: "Hello", style: TextStyle(size: 13).smoothing(.windfoilChromium),
                                             maxWidth: nil, pixelScale: 1, emitGlyphs: true)
            let r = shaped.glyphs.compactMap { $0.outlineGroup?.glyphs.first?.outline.radius }.first ?? 0
            return (try renderer.renderOffscreen(frame).rgba, r)
        }
        let stemOn = try renderSmallDark(stem: true)
        let stemOff = try renderSmallDark(stem: false)
        #expect(stemOn.radius > 0.08 && stemOff.radius == 0)
        #expect(totalDarkness(stemOn.rgba) > totalDarkness(stemOff.rgba))

        // 2x Retina under auto (detected JOLED RGB-stripe OLED + oledSubpixelRendering: true) auto-downgrades to grayscale!
        let joled2x = DisplayRenderingInfo(scale: 2.0, subpixelLayout: .rgb, panelTechnology: .rgbStripeOled)
        let (retinaFrame, retinaPx) = try renderWhiteOnBlack(
            policy: TextDisplayPolicy.rgbStripeOled.subpixelLayout(.auto),
            scale: 2.0,
            display: joled2x
        )
        #expect(!retinaFrame.requestsLCD)
        #expect(retinaFrame.instances.filter { $0.params.y == KIND_GLYPH }.allSatisfy { $0.radii.x == 0 && $0.border.w != 2 })
        #expect(chromaticStats(retinaPx).maxDiff == 0)
    }

    @Test("7. Custom 2D Subpixel Geometry renders accurately across Metal/GL/CPU, invalidates cache on modification, and honors parity-flip direct bypass")
    @MainActor func custom2DSubpixelGeometryEndToEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        // Custom A: Red top (-0.35), Green center, Blue bottom (+0.35) -> top edge of white-on-black `=` has B > G > R.
        let customA = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.35, filterRadiusX: 0.52, filterRadiusY: 0.54),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.35, filterRadiusX: 0.52, filterRadiusY: 0.54),
            checkerboardParityFlip: false,
            subpixelStrength: 0.90
        )
        // Custom B: swapped vertically (Red bottom +0.35, Blue top -0.35) -> top edge flips to R > G > B!
        let customB = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.35, filterRadiusX: 0.52, filterRadiusY: 0.54),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.35, filterRadiusX: 0.52, filterRadiusY: 0.54),
            checkerboardParityFlip: false,
            subpixelStrength: 0.90
        )
        // Custom C: parity-flipping custom geometry -> must bypass resting R8 atlas and emit direct `border.w == 2, uv.x == 5`.
        let customParity = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.30, offsetY: 0.0, filterRadiusX: 0.65, filterRadiusY: 0.60),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.30, offsetY: 0.0, filterRadiusX: 0.65, filterRadiusY: 0.60),
            checkerboardParityFlip: true,
            subpixelStrength: 0.80
        )

        let runtime = Runtime<Int>(state: 0, viewport: Vec2(88, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("H=").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
            )
        }
        runtime.clearColor = .black
        runtime.srgbBlend = true

        // Render Custom A
        runtime.setTextDisplayPolicy(.customSubpixel(customA))
        let frameA = renderer.frame(runtime, at: 0)
        #expect(frameA.subpixelGeometry == customA.toRenderSubpixelGeometry())
        #expect(frameA.instances.filter { $0.params.y == KIND_GLYPH }.allSatisfy { $0.radii.x == 1.0 && $0.radii.w == 0 })
        let (pxA, _) = try renderAllBackends(frameA, metal: renderer, label: "Custom 2D A")
        let sigA = measureEdgeSignatures(pxA, width: frameA.width, height: frameA.height)
        #expect(sigA.topCount > 0 && sigA.topB > sigA.topG && sigA.topG > sigA.topR)

        // Mutate to Custom B on SAME runtime (effectiveSubpixel remains `.custom`, geometryHash changes!)
        runtime.setTextDisplayPolicy(.customSubpixel(customB))
        let frameB = renderer.frame(runtime, at: 0.05)
        #expect(frameB.subpixelGeometry == customB.toRenderSubpixelGeometry())
        let (pxB, _) = try renderAllBackends(frameB, metal: renderer, label: "Custom 2D B")
        #expect(pxA != pxB, "Changing customSubpixelGeometry must invalidate caches cleanly")
        let sigB = measureEdgeSignatures(pxB, width: frameB.width, height: frameB.height)
        #expect(sigB.topCount > 0 && sigB.topR > sigB.topG && sigB.topG > sigB.topB)

        // Mutate to Custom C (checkerboardParityFlip == true) -> bypasses resting atlas -> direct `border.w == 2, uv.x == 5`!
        runtime.setTextDisplayPolicy(.customSubpixel(customParity))
        let frameC = renderer.frame(runtime, at: 0.10)
        #expect(frameC.subpixelGeometry == customParity.toRenderSubpixelGeometry())
        let glyphsC = frameC.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!glyphsC.isEmpty && glyphsC.allSatisfy { $0.radii.w > 0 && $0.border.w == 2 && $0.uv.x == 5.0 })
        let (pxC, _) = try renderAllBackends(frameC, metal: renderer, label: "Custom 2D Parity")
        #expect(chromaticStats(pxC).colored > 10)
    }

    @Test("8. Safety gates: all 2D arrangements gracefully downgrade to grayscale on translucent targets, isolated layers, and Retina >= 2x under auto")
    @MainActor func all2DSafetyGatesDowngradeToGrayscale() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)

        let customGeom = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.15, filterRadiusX: 0.55, filterRadiusY: 0.55),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.15, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: -0.15, filterRadiusX: 0.55, filterRadiusY: 0.55)
        )
        let policies2D: [(String, TextDisplayPolicy)] = [
            ("PenTile", .pentile),
            ("QD-OLED 2D", .qdOledSubpixel),
            ("S-Stripe RGB", .sStripe),
            ("S-Stripe GRB", .sStripeGrb),
            ("Large-Blue", .largeBlue),
            ("WOLED RWBG", .woledRwbg),
            ("WOLED RGWB", .woledRgwb),
            ("Custom 2D", .customSubpixel(customGeom)),
        ]

        // A. Translucent targets (`clearColor.a < 1.0`): all 2D policies resolve to grayscale with zero chromatic fringing.
        for (label, policy) in policies2D {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(72, 36), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    text("Hg").font(TextStyle(size: 20).smoothing(.windfoilChromium)).color(.white)
                )
            }
            rt.clearColor = Color.black.alpha(0.5)
            rt.srgbBlend = true
            rt.setTextDisplayPolicy(policy)
            let frame = renderer.frame(rt, at: 0)
            #expect(!frame.requestsLCD, "Translucent \(label) must not request LCD")
            #expect(frame.subpixelGeometry == .none, "Translucent \(label) must clear subpixelGeometry")
            #expect(frame.instances.filter { $0.params.y == KIND_GLYPH }.allSatisfy { $0.radii.x == 0 && $0.border.w != 2 })
            let (gpu, cpu) = try renderAllBackends(frame, metal: renderer, label: "Translucent \(label)")
            #expect(chromaticStats(gpu).maxDiff == 0, "Translucent \(label) Metal must be pure grayscale")
            #expect(chromaticStats(cpu).maxDiff == 0, "Translucent \(label) CPU must be pure grayscale")
        }

        // B. Isolated layers (`el().opacity(0.85)`): both cached 2D and direct parity 2D downgrade to grayscale!
        for (label, policy) in policies2D {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(72, 36), pixelScale: 1) { _, _ in
                el().wFull().hFull().center().child(
                    el().opacity(0.85).child(
                        text("Hg").font(TextStyle(size: 20).smoothing(.windfoilChromium)).color(.white)
                    )
                )
            }
            rt.clearColor = .black
            rt.srgbBlend = true
            rt.setTextDisplayPolicy(policy)
            let frame = renderer.frame(rt, at: 0)
            #expect(frame.instances.contains { $0.params.y == KIND_LAYER }, "Layer \(label) should emit KIND_LAYER")
            let (gpu, cpu) = try renderAllBackends(frame, metal: renderer, label: "Layer \(label)")
            #expect(totalLuma(gpu) > 200, "Layer \(label) should draw visible grayscale ink")
            #expect(chromaticStats(gpu).maxDiff == 0, "Layer \(label) Metal must downgrade to grayscale")
            #expect(chromaticStats(cpu).maxDiff == 0, "Layer \(label) CPU must downgrade to grayscale")
        }

        // C. Retina >= 2x under auto mode with `oledSubpixelRendering: true`: every detected OLED panel stays pure grayscale.
        let oledPanels: [DisplayPanelTechnology] = [
            .qdOled, .woled, .woledRgwb, .pentileOled, .sStripeOled, .rgbStripeOled,
        ]
        for panel in oledPanels {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(72, 36), pixelScale: 2) { _, _ in
                el().wFull().hFull().center().child(
                    text("Hg").font(TextStyle(size: 18).smoothing(.windfoilChromium)).color(.white)
                )
            }
            rt.clearColor = .black
            rt.srgbBlend = true
            rt.setDisplayRenderingInfo(DisplayRenderingInfo(scale: 2.0, subpixelLayout: .rgb, panelTechnology: panel))
            rt.setTextDisplayPolicy(TextDisplayPolicy.default.oledSubpixelRendering(true))
            let frame = renderer.frame(rt, at: 0)
            #expect(!frame.requestsLCD, "Retina 2x auto \(panel) must not request LCD")
            #expect(frame.subpixelGeometry == .none, "Retina 2x auto \(panel) must not carry 2D subpixelGeometry")
            #expect(frame.instances.filter { $0.params.y == KIND_GLYPH }.allSatisfy { $0.radii.x == 0 && $0.border.w != 2 })
            let (gpu, cpu) = try renderAllBackends(frame, metal: renderer, label: "Retina 2x \(panel)")
            #expect(chromaticStats(gpu).maxDiff == 0, "Retina 2x \(panel) Metal must be pure grayscale")
            #expect(chromaticStats(cpu).maxDiff == 0, "Retina 2x \(panel) CPU must be pure grayscale")
        }
    }

    @Test("9. Verifier regression tests: 90°/270° PenTile parity, cached layer invalidation on 2D geometry changes, and --subpixel-layout custom without descriptor")
    @MainActor func verifierRegressionsRotatedPentileCachedLayerAndEmptyCustom() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        guard renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd else { return }

        // Regression #1: End-to-end 90° and 270° rotated PenTile flips R<->B vertically across (px + py) & 1 on horizontal bars!
        let pentileRt = Runtime<Int>(state: 0, viewport: Vec2(96, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("H=").font(TextStyle(size: 26).smoothing(.windfoilChromium)).color(.white)
            )
        }
        pentileRt.clearColor = .black
        pentileRt.srgbBlend = true
        pentileRt.setTextDisplayPolicy(.pentile.lcdFilter(.box3))

        for (deg, expectEvenBlue): (UInt16, Bool) in [(90, true), (270, false)] {
            pentileRt.setDisplayRenderingInfo(DisplayRenderingInfo(scale: 1.0, panelTechnology: .pentileOled, rotationDegrees: deg))
            let frame = renderer.frame(pentileRt, at: Double(deg) * 0.001)
            #expect(frame.subpixelGeometry == SubpixelGeometryDescriptor.pentileDiamond.rotated(by: deg).toRenderSubpixelGeometry())
            #expect(frame.subpixelGeometry.params.y == 1.0 && frame.subpixelGeometry.params.z == 1.0)
            let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
            #expect(!glyphs.isEmpty && glyphs.allSatisfy { $0.radii.w > 0 && $0.border.w == 2 && $0.uv.x == 5.0 })
            let (gpu, _) = try renderAllBackends(frame, metal: renderer, label: "PenTile \(deg)°")

            var evenBminusR = 0
            var oddRminusB = 0
            var evenCount = 0
            var oddCount = 0
            for y in 1..<(frame.height - 1) {
                for x in 1..<(frame.width - 1) {
                    let p = pixelAt(gpu, width: frame.width, x: x, y: y)
                    let luma = (p.r + p.g + p.b) / 3
                    guard luma > 15 && luma < 240 else { continue }
                    let dx = pixelLuma(gpu, width: frame.width, x: x + 1, y: y) - pixelLuma(gpu, width: frame.width, x: x - 1, y: y)
                    let dy = pixelLuma(gpu, width: frame.width, x: x, y: y + 1) - pixelLuma(gpu, width: frame.width, x: x, y: y - 1)
                    if dy >= 60 && abs(dx) <= 15 {
                        if ((x + y) & 1) == 0 {
                            evenBminusR += (p.b - p.r)
                            evenCount += 1
                        } else {
                            oddRminusB += (p.r - p.b)
                            oddCount += 1
                        }
                    }
                }
            }
            #expect(evenCount >= 4 && oddCount >= 4, "PenTile \(deg)° should hit top horizontal edges on both parities")
            if expectEvenBlue {
                #expect(evenBminusR > 40 && oddRminusB > 40, "PenTile 90° top edge should alternate B>R (even=\(evenBminusR)) / R>B (odd=\(oddRminusB))")
            } else {
                #expect(evenBminusR < -40 && oddRminusB < -40, "PenTile 270° top edge should invert to R>B (even=\(evenBminusR)) / B>R (odd=\(oddRminusB))")
            }
        }

        // Regression #2: Cached layer (`El.cache()`) containing direct `uv.x == 5` 2D outlines invalidates its
        //                content signature when rotating or mutating custom geometry filter radii!
        let cachedRt = Runtime<Int>(state: 0, viewport: Vec2(96, 48), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                el().cache().child(
                    text("Hg").font(TextStyle(size: 22).smoothing(.windfoilChromium)).color(.white)
                )
            )
        }
        cachedRt.clearColor = .black
        cachedRt.srgbBlend = true
        let customParityA = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.0, filterRadiusX: 0.55, filterRadiusY: 0.55),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.55, filterRadiusY: 0.55),
            checkerboardParityFlip: true,
            subpixelStrength: 0.75
        )
        let customParityB = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.0, filterRadiusX: 0.85, filterRadiusY: 0.85),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.85, filterRadiusY: 0.85),
            checkerboardParityFlip: true,
            subpixelStrength: 0.75
        )
        func cachedLayerSignature(in frame: RenderFrame) throws -> UInt64 {
            let layer = try #require(frame.instances.first { $0.params.y == KIND_LAYER && $0.params.w >= 0.5 })
            return unpackFloat4ToU64(layer.uv)
        }
        cachedRt.setTextDisplayPolicy(.customSubpixel(customParityA))
        let fCacheA = renderer.frame(cachedRt, at: 0)
        #expect(fCacheA.instances.contains { $0.params.y == KIND_GLYPH && $0.radii.w > 0 && $0.border.w == 2 && $0.uv.x == 5.0 })
        let sigA = try cachedLayerSignature(in: fCacheA)

        // Mutate filterRadiusX/Y only (RenderInstance & glyphFixups stay identical!) -> signature MUST change!
        cachedRt.setTextDisplayPolicy(.customSubpixel(customParityB))
        let fCacheB = renderer.frame(cachedRt, at: 0.05)
        let sigB = try cachedLayerSignature(in: fCacheB)
        #expect(sigB != sigA, "Mutating 2D subpixelGeometry must invalidate cached layer signature")

        // Rotate 0° -> 90° -> signature MUST change!
        cachedRt.setDisplayRenderingInfo(DisplayRenderingInfo(scale: 1.0, rotationDegrees: 90))
        let fCacheB90 = renderer.frame(cachedRt, at: 0.10)
        let sigB90 = try cachedLayerSignature(in: fCacheB90)
        #expect(sigB90 != sigB && sigB90 != sigA, "Rotating 2D subpixelGeometry must invalidate cached layer signature")

        // Regression #3: Explicit `--subpixel-layout custom` without `customSubpixelGeometry` downgrades cleanly
        //                to grayscale even under `.windfoilRgb` on 1x non-OLED targets.
        let cliCustomPolicy = try ToolingArgs.parseChecked(["--subpixel-layout", "custom"])
            .applyingTextDisplayOverrides(to: .default)
        let emptyCustomRt = Runtime<Int>(state: 0, viewport: Vec2(80, 40), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("Hg").font(TextStyle(size: 20).smoothing(.windfoilRgb)).color(.black)
            )
        }
        emptyCustomRt.clearColor = .white
        emptyCustomRt.srgbBlend = true
        emptyCustomRt.setTextDisplayPolicy(cliCustomPolicy)
        emptyCustomRt.syncTextDisplayContext()
        #expect(emptyCustomRt.textSystem.displayContext.effectiveSubpixel(for: .windfoilRgb, dualSourceSupported: true) == .none)
        let emptyCustomFrame = renderer.frame(emptyCustomRt, at: 0)
        #expect(!emptyCustomFrame.requestsLCD)
        #expect(emptyCustomFrame.subpixelGeometry == .none)
        #expect(emptyCustomFrame.instances.filter { $0.params.y == KIND_GLYPH }.allSatisfy { $0.radii.x == 0 && $0.border.w != 2 })
        let (emptyCustomGpu, emptyCustomCpu) = try renderAllBackends(emptyCustomFrame, metal: renderer, label: "Empty --subpixel-layout custom")
        #expect(chromaticStats(emptyCustomGpu).maxDiff == 0)
        #expect(chromaticStats(emptyCustomCpu).maxDiff == 0)
    }
    #endif
}
