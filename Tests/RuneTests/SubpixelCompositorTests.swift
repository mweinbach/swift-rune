import Foundation
import Testing
@testable import Rune
import RuneRef

#if canImport(Metal)
@preconcurrency import Metal
#endif

@MainActor
@Suite("Subpixel & Linear Compositor Tests")
struct SubpixelCompositorTests {
    private enum FixtureError: Error { case emptyOutline }

    /// Solid axis-aligned rectangle outline `[x0, x1] × [y0, y1]` in glyph coordinates (y up).
    private static func rectOutline(
        in store: OutlineStore,
        id: UInt32,
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double
    ) throws -> OutlineStore.Glyph {
        let commands: [OutlinePathCommand] = [
            .moveTo(SIMD2(x0, y0)),
            .lineTo(SIMD2(x1, y0)),
            .lineTo(SIMD2(x1, y1)),
            .lineTo(SIMD2(x0, y1)),
            .close,
        ]
        let built = store.glyph(.init(font: 77, glyph: id)) {
            OutlineBuilder.build(commands: commands, upem: 32)
        }
        guard case .outline(let glyph) = built else { throw FixtureError.emptyOutline }
        return glyph
    }

    private static func paintCPU(_ frame: RenderFrame, lcd: Bool? = nil) throws -> [UInt8] {
        let scene = CpuBootScene(frame: frame, lcd: lcd)
        #expect(scene.needsGpu() == nil)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        return target.toRGBA8Tight()
    }

    private static func maxChannelDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        precondition(a.count == b.count)
        return zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }

    // MARK: - 1. Bitmap 3x R8 LCD Masks (RGB, BGR, VRGB, VBGR) Decoupled from frame.outlines

    @Test("Bitmap RGB/BGR/VRGB/VBGR masks render without frame.outlines and match across Metal, CPU Boot, and OpenGL")
    func bitmapSubpixelLayoutsDecoupledFromOutlines() throws {
        // Horizontal 3x-wide atlas (12 x 4 = 4 logical pixels wide x 4 tall):
        // Each pixel has spatial [left=255, center=128, right=0].
        var horizTexels = [UInt8](repeating: 0, count: 12 * 4)
        for y in 0..<4 {
            for x in 0..<4 {
                let base = y * 12 + x * 3
                horizTexels[base + 0] = 255
                horizTexels[base + 1] = 128
                horizTexels[base + 2] = 0
            }
        }
        let horizAtlas = R8Atlas(width: 12, height: 4, texels: horizTexels)

        // Vertical 3x-tall atlas (4 x 12 = 4 logical pixels wide x 4 tall):
        // Each pixel has spatial [top=255, center=128, bottom=0].
        var vertTexels = [UInt8](repeating: 0, count: 4 * 12)
        for y in 0..<4 {
            for x in 0..<4 {
                vertTexels[(y * 3 + 0) * 4 + x] = 255
                vertTexels[(y * 3 + 1) * 4 + x] = 128
                vertTexels[(y * 3 + 2) * 4 + x] = 0
            }
        }
        let vertAtlas = R8Atlas(width: 4, height: 12, texels: vertTexels)

        func makeFrame(layoutCode: Float, vertical: Bool) -> RenderFrame {
            let inst = RenderInstance(
                rect: SIMD4(2, 2, 4, 4),
                radii: SIMD4(layoutCode, 0, 0, 0),
                fill: SIMD4(1, 1, 1, 1),
                params: SIMD4(0, KIND_GLYPH, 0, 1),
                uv: SIMD4(0, 0, 0, 0)
            )
            // Intentionally outlines == nil to prove bitmap LCD no longer requires a dummy outline atlas.
            return RenderFrame(
                width: 8,
                height: 8,
                srgbBlend: true,
                clearColor: SIMD4(0, 0, 0, 1),
                glyphs: vertical ? vertAtlas : horizAtlas,
                outlines: nil,
                instances: [inst]
            )
        }

        let rgbFrame = makeFrame(layoutCode: 1, vertical: false)
        let bgrFrame = makeFrame(layoutCode: 2, vertical: false)
        let vrgbFrame = makeFrame(layoutCode: 3, vertical: true)
        let vbgrFrame = makeFrame(layoutCode: 4, vertical: true)

        let cpuRGB = try Self.paintCPU(rgbFrame)
        let cpuBGR = try Self.paintCPU(bgrFrame)
        let cpuVRGB = try Self.paintCPU(vrgbFrame)
        let cpuVBGR = try Self.paintCPU(vbgrFrame)

        let px = (3 * 8 + 3) * 4
        #expect(cpuRGB[px] == 255 && cpuRGB[px + 1] == 128 && cpuRGB[px + 2] == 0)
        #expect(cpuBGR[px] == 0 && cpuBGR[px + 1] == 128 && cpuBGR[px + 2] == 255)
        #expect(cpuVRGB[px] == 255 && cpuVRGB[px + 1] == 128 && cpuVRGB[px + 2] == 0)
        #expect(cpuVBGR[px] == 0 && cpuVBGR[px + 1] == 128 && cpuVBGR[px + 2] == 255)

        // Exact R<->B swap between RGB/BGR and VRGB/VBGR across the entire framebuffer.
        for i in stride(from: 0, to: cpuRGB.count, by: 4) {
            #expect(cpuRGB[i] == cpuBGR[i + 2] && cpuRGB[i + 1] == cpuBGR[i + 1] && cpuRGB[i + 2] == cpuBGR[i])
            #expect(cpuVRGB[i] == cpuVBGR[i + 2] && cpuVRGB[i + 1] == cpuVBGR[i + 1] && cpuVRGB[i + 2] == cpuVBGR[i])
        }

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            let supportsDual = renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd
            if supportsDual {
                let metalRGB = try renderer.renderOffscreen(rgbFrame).rgba
                let metalBGR = try renderer.renderOffscreen(bgrFrame).rgba
                let metalVRGB = try renderer.renderOffscreen(vrgbFrame).rgba
                let metalVBGR = try renderer.renderOffscreen(vbgrFrame).rgba
                // Zero curve-atlas upload bytes for bitmap-only LCD frames!
                #expect(renderer.renderEngine.outlineText.uploadBytes == 0)
                #expect(renderer.renderEngine.outlineText.lcdDrawBatches >= 4)
                #expect(Self.maxChannelDiff(metalRGB, cpuRGB) <= 1)
                #expect(Self.maxChannelDiff(metalBGR, cpuBGR) <= 1)
                #expect(Self.maxChannelDiff(metalVRGB, cpuVRGB) <= 1)
                #expect(Self.maxChannelDiff(metalVBGR, cpuVBGR) <= 1)
            }
        }
        #endif

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                for (frame, cpu) in [(rgbFrame, cpuRGB), (bgrFrame, cpuBGR), (vrgbFrame, cpuVRGB), (vbgrFrame, cpuVBGR)] {
                    let rendered = try capture(frame.width, frame.height) { try gl.draw(frame) }
                    #expect(Self.maxChannelDiff(rendered.rgba, cpu) <= 2)
                }
            }
        }
        #endif
    }

    // MARK: - 2. Direct Outline Subpixel Layouts (RGB/BGR/VRGB/VBGR via uv.x)

    @Test("Direct outline subpixel layouts RGB/BGR/VRGB/VBGR swap channels and separate vertical edges across Metal, CPU, and GL")
    func directOutlineSubpixelLayouts() throws {
        let store = OutlineStore()
        // Rectangle with fractional edges on both X (2.35..12.35) and Y (2.35..12.35).
        let glyph = try Self.rectOutline(in: store, id: 1, x0: 2.35, y0: 2.35, x1: 12.35, y1: 12.35)

        func makeFrame(layout: Float, fir: Float = 0) -> RenderFrame {
            let inst = RenderInstance(
                rect: SIMD4(0, 0, 18, 18),
                radii: SIMD4(2, 16, 1, 1),
                fill: SIMD4(1, 1, 1, 1),
                border: SIMD4(Float(glyph.record), 0, 0, 2),
                params: SIMD4(0, KIND_GLYPH, 0, 1),
                uv: SIMD4(layout, fir, 0, 0)
            )
            return RenderFrame(
                width: 18,
                height: 18,
                srgbBlend: true,
                clearColor: SIMD4(0, 0, 0, 1),
                outlines: store.snapshot(requestsLCD: true),
                instances: [inst]
            )
        }

        let cpuLegacyRGB = try Self.paintCPU(makeFrame(layout: 0))
        let cpuRGB = try Self.paintCPU(makeFrame(layout: 1))
        let cpuBGR = try Self.paintCPU(makeFrame(layout: 2))
        let cpuVRGB = try Self.paintCPU(makeFrame(layout: 3))
        let cpuVBGR = try Self.paintCPU(makeFrame(layout: 4))

        // uv.x == 0 and uv.x == 1 must be bit-identical for backward compatibility.
        #expect(cpuLegacyRGB == cpuRGB)

        // Exact R<->B swap between RGB and BGR, and between VRGB and VBGR.
        for i in stride(from: 0, to: cpuRGB.count, by: 4) {
            #expect(cpuRGB[i] == cpuBGR[i + 2] && cpuRGB[i + 1] == cpuBGR[i + 1] && cpuRGB[i + 2] == cpuBGR[i])
            #expect(cpuVRGB[i] == cpuVBGR[i + 2] && cpuVRGB[i + 1] == cpuVBGR[i + 1] && cpuVRGB[i + 2] == cpuVBGR[i])
        }

        // On a horizontal top edge pixel (x = 9, inside X, on top edge y = 3 where local.y = 16 - 3.5 = 12.5 near 12.35):
        // RGB has no horizontal gradient here so R == G == B, while VRGB separates top/center/bottom into R != B!
        let topEdgePx = (3 * 18 + 9) * 4
        #expect(cpuRGB[topEdgePx] == cpuRGB[topEdgePx + 2])
        #expect(abs(Int(cpuVRGB[topEdgePx]) - Int(cpuVRGB[topEdgePx + 2])) > 40)
        // Top subpixel is further outside (higher local.y > 12.35), bottom subpixel is further inside -> B > R for VRGB, R > B for VBGR.
        #expect(cpuVRGB[topEdgePx + 2] > cpuVRGB[topEdgePx])
        #expect(cpuVBGR[topEdgePx] > cpuVBGR[topEdgePx + 2])

        // On a vertical left edge pixel (y = 9, inside Y, on left edge x = 4 where local.x = 4.5 - 2 = 2.5 near 2.35):
        // VRGB has R == G == B, while RGB has B > R (right subpixel further inside) and BGR has R > B!
        let leftEdgePx = (9 * 18 + 4) * 4
        #expect(cpuVRGB[leftEdgePx] == cpuVRGB[leftEdgePx + 2])
        #expect(cpuRGB[leftEdgePx + 2] > cpuRGB[leftEdgePx] + 40)
        #expect(cpuBGR[leftEdgePx] > cpuBGR[leftEdgePx + 2] + 40)

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                for (layout, cpu) in [(Float(0), cpuLegacyRGB), (1, cpuRGB), (2, cpuBGR), (3, cpuVRGB), (4, cpuVBGR)] {
                    let metal = try renderer.renderOffscreen(makeFrame(layout: layout)).rgba
                    #expect(Self.maxChannelDiff(metal, cpu) <= 1, "layout \(layout)")
                }
            }
        }
        #endif

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                for (layout, cpu) in [(Float(1), cpuRGB), (2, cpuBGR), (3, cpuVRGB), (4, cpuVBGR)] {
                    let frame = makeFrame(layout: layout)
                    let rendered = try capture(frame.width, frame.height) { try gl.draw(frame) }
                    #expect(Self.maxChannelDiff(rendered.rgba, cpu) <= 2, "GL layout \(layout)")
                }
            }
        }
        #endif
    }

    // MARK: - 3. 5-Tap FIR Defringing (fir5 & light5 vs box3) & Energy Conservation

    @Test("5-tap FIR (fir5/light5) conserves exact 1.0 solid fill and reduces chromatic fringing vs box3 across Metal, CPU, and GL")
    func fir5DefringingAndEnergyConservation() throws {
        let store = OutlineStore()
        // Sharp vertical & horizontal edges landing on a 1/3-pixel subpixel boundary inside a pixel
        // (`x0 = 5.333`, `y0 = 4.333`), where box3 produces peak chroma 170 vs fir5 162 vs light5 142.
        let glyph = try Self.rectOutline(in: store, id: 2, x0: 5.0 + 1.0 / 3.0, y0: 4.0 + 1.0 / 3.0, x1: 15.0, y1: 14.0)

        func makeDirectFrame(layout: Float, fir: Float) -> RenderFrame {
            let inst = RenderInstance(
                rect: SIMD4(0, 0, 22, 20),
                radii: SIMD4(2, 18, 1, 1),
                fill: SIMD4(1, 1, 1, 1),
                border: SIMD4(Float(glyph.record), 0, 0, 2),
                params: SIMD4(0, KIND_GLYPH, 0, 1),
                uv: SIMD4(layout, fir, 0, 0)
            )
            return RenderFrame(
                width: 22,
                height: 20,
                srgbBlend: true,
                clearColor: SIMD4(0, 0, 0, 1),
                outlines: store.snapshot(requestsLCD: true),
                instances: [inst]
            )
        }

        func maxChromaSpread(_ rgba: [UInt8]) -> Int {
            var peak = 0
            for i in stride(from: 0, to: rgba.count, by: 4) {
                let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
                peak = max(peak, max(abs(r - g), max(abs(g - b), abs(r - b))))
            }
            return peak
        }

        for layout: Float in [1, 3] { // Horizontal RGB and Vertical VRGB
            let cpuBox3 = try Self.paintCPU(makeDirectFrame(layout: layout, fir: 0))
            let cpuFir5 = try Self.paintCPU(makeDirectFrame(layout: layout, fir: 1))
            let cpuLight5 = try Self.paintCPU(makeDirectFrame(layout: layout, fir: 2))

            // Solid interior pixel (x = 11 -> local.x = 9 in [5, 15], y = 9 -> local.y = 9 in [4, 14]): exact 255!
            let interior = (9 * 22 + 11) * 4
            for buf in [cpuBox3, cpuFir5, cpuLight5] {
                #expect(buf[interior] == 255 && buf[interior + 1] == 255 && buf[interior + 2] == 255)
            }

            // Sharp edge chromatic spread: fir5 and light5 MUST have strictly lower peak R-B chroma than box3!
            let spreadBox3 = maxChromaSpread(cpuBox3)
            let spreadFir5 = maxChromaSpread(cpuFir5)
            let spreadLight5 = maxChromaSpread(cpuLight5)
            #expect(spreadBox3 > 140)
            #expect(spreadFir5 < spreadBox3, "fir5 (\(spreadFir5)) should defringe better than box3 (\(spreadBox3)) for layout \(layout)")
            #expect(spreadLight5 < spreadFir5, "light5 (\(spreadLight5)) should be even smoother than fir5 (\(spreadFir5)) for layout \(layout)")
            #expect(spreadLight5 > 20, "light5 should still retain subpixel separation")

            #if canImport(Metal)
            if let device = MTLCreateSystemDefaultDevice() {
                let renderer = try MetalRenderer(device: device)
                if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                    for (fir, cpu) in [(Float(0), cpuBox3), (1, cpuFir5), (2, cpuLight5)] {
                        let metal = try renderer.renderOffscreen(makeDirectFrame(layout: layout, fir: fir)).rgba
                        #expect(metal[interior] == 255 && metal[interior + 1] == 255 && metal[interior + 2] == 255)
                        #expect(Self.maxChannelDiff(metal, cpu) <= 1, "Metal direct layout \(layout) fir \(fir)")
                    }
                }
            }
            #endif

            #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            try withTestGLTarget { gl, capture in
                let support = gl.prepareOutlineText(lcd: true)
                if support.outlines && support.lcd {
                    for (fir, cpu) in [(Float(0), cpuBox3), (1, cpuFir5), (2, cpuLight5)] {
                        let frame = makeDirectFrame(layout: layout, fir: fir)
                        let rendered = try capture(frame.width, frame.height) { try gl.draw(frame) }
                        #expect(Self.maxChannelDiff(rendered.rgba, cpu) <= 2, "GL direct layout \(layout) fir \(fir)")
                    }
                }
            }
            #endif
        }

        // Verify R8 atlas fill coverage modes 3, 5, 6 (horizontal 3x) and 7, 8, 9 (vertical 3x) match Metal <-> CPU Boot!
        let fillModes: [(mode: Float, width: Int, height: Int, pen: SIMD2<Float>)] = [
            (3, 66, 20, SIMD2(6, 18)),
            (5, 66, 20, SIMD2(6, 18)),
            (6, 66, 20, SIMD2(6, 18)),
            (7, 22, 60, SIMD2(2, 54)),
            (8, 22, 60, SIMD2(2, 54)),
            (9, 22, 60, SIMD2(2, 54)),
        ]
        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            for item in fillModes {
                let inst = RenderInstance(
                    rect: SIMD4(0, 0, Float(item.width), Float(item.height)),
                    radii: SIMD4(item.pen.x, item.pen.y, 1, 1),
                    fill: SIMD4(1, 1, 1, 1),
                    border: SIMD4(Float(glyph.record), 0, 0, item.mode),
                    params: SIMD4(0, KIND_GLYPH, 0, 1)
                )
                let frame = RenderFrame(
                    width: item.width,
                    height: item.height,
                    srgbBlend: true,
                    clearColor: SIMD4(0, 0, 0, 1),
                    outlines: store.snapshot(requestsLCD: false),
                    instances: [inst]
                )
                let cpu = try Self.paintCPU(frame, lcd: false)
                let metal = try renderer.renderOffscreen(frame).rgba
                #expect(Self.maxChannelDiff(metal, cpu) <= 1, "R8 fill mode \(item.mode)")
                // Check solid interior texel is 255 exact for every fill mode.
                let ix = item.mode <= 6 ? 11 * 3 + 1 : 11
                let iy = item.mode <= 6 ? 9 : 9 * 3 + 1
                let idx = (iy * item.width + ix) * 4
                #expect(cpu[idx] == 255 && metal[idx] == 255, "solid interior energy for fill mode \(item.mode)")
            }
        }
        #endif
    }

    // MARK: - 4. Dark-Fringe Preservation with e > 1.0 (Old mean < 1e-5 Cutoff Fixed)

    @Test("Dim single-subpixel coverage with e > 1.0 is preserved instead of dropped by mean < 1e-5 cutoff")
    func darkFringePreservationHighExponent() throws {
        // Single subpixel covered at 140/255 (~0.549), G=0, B=0, exponent e = 7.0:
        // Old formula: mean = pow((140/255)/3, 7) = 6.13e-7 < 1e-5 -> dropped to 0!
        // Fixed formula: w.r = pow(140/255, 7) = 0.01501 -> ~4/255 in red channel!
        let atlas = R8Atlas(width: 3, height: 1, texels: [140, 0, 0])
        let inst = RenderInstance(
            rect: SIMD4(0, 0, 1, 1),
            radii: SIMD4(1, 0, 0, 0),
            fill: SIMD4(1, 1, 1, 1),
            params: SIMD4(0, KIND_GLYPH, 0, 7.0),
            uv: .zero
        )
        let frame = RenderFrame(
            width: 1,
            height: 1,
            srgbBlend: true,
            clearColor: SIMD4(0, 0, 0, 1),
            glyphs: atlas,
            outlines: nil,
            instances: [inst]
        )

        let expectedR = Int((powf(140.0 / 255.0, 7.0) * 255.0).rounded())
        #expect(expectedR >= 3)

        let cpu = try Self.paintCPU(frame)
        #expect(abs(Int(cpu[0]) - expectedR) <= 1, "CPU red \(cpu[0]) vs expected \(expectedR)")
        #expect(cpu[1] == 0 && cpu[2] == 0)

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                let metal = try renderer.renderOffscreen(frame).rgba
                #expect(abs(Int(metal[0]) - expectedR) <= 1, "Metal red \(metal[0]) vs expected \(expectedR)")
                #expect(metal[1] == 0 && metal[2] == 0)
            }
        }
        #endif

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                let rendered = try capture(frame.width, frame.height) { try gl.draw(frame) }
                #expect(abs(Int(rendered.rgba[0]) - expectedR) <= 1, "GL red \(rendered.rgba[0]) vs expected \(expectedR)")
                #expect(rendered.rgba[1] == 0 && rendered.rgba[2] == 0)
            }
        }
        #endif
    }

    // MARK: - 5. Translucent Root & Isolated Layer Automatic Grayscale Fallback

    @Test("Translucent roots (clearColor.w < 1) and isolated layers automatically fall back to grayscale on Metal and CPU Boot")
    func translucentRootAndLayerGrayscaleFallback() throws {
        // Horizontal RGB bitmap mask with extreme channel asymmetry [255, 0, 0].
        let bitmapAtlas = R8Atlas(width: 6, height: 2, texels: [
            255, 0, 0, 255, 0, 0,
            255, 0, 0, 255, 0, 0,
        ])
        let bitmapInst = RenderInstance(
            rect: SIMD4(1, 1, 2, 2),
            radii: SIMD4(1, 0, 0, 0),
            fill: SIMD4(1, 1, 1, 1),
            params: SIMD4(0, KIND_GLYPH, 0, 1),
            uv: .zero
        )

        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 3, x0: 1.33, y0: 1.33, x1: 6.33, y1: 6.33)
        let outlineInst = RenderInstance(
            rect: SIMD4(0, 0, 8, 8),
            radii: SIMD4(0, 8, 1, 1),
            fill: SIMD4(1, 1, 1, 1),
            border: SIMD4(Float(glyph.record), 0, 0, 2),
            params: SIMD4(0, KIND_GLYPH, 0, 1),
            uv: SIMD4(1, 1, 0, 0)
        )

        func assertGrayscale(_ rgba: [UInt8], label: String) {
            var hasInk = false
            for i in stride(from: 0, to: rgba.count, by: 4) {
                if rgba[i] > 30 { hasInk = true }
                #expect(rgba[i] == rgba[i + 1] && rgba[i] == rgba[i + 2], "\(label) pixel \(i / 4) not grayscale: (\(rgba[i]), \(rgba[i+1]), \(rgba[i+2]))")
            }
            #expect(hasInk, "\(label) should draw visible grayscale ink")
        }

        let cases: [(String, RenderFrame)] = [
            ("bitmap translucent root", RenderFrame(
                width: 4, height: 4, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 0.5),
                glyphs: bitmapAtlas, outlines: nil, instances: [bitmapInst]
            )),
            ("bitmap isolated layer", RenderFrame(
                width: 4, height: 4, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                glyphs: bitmapAtlas, outlines: nil,
                instances: [.beginLayer(bounds: SIMD4(0, 0, 4, 4), clip: NO_CLIP, spec: LayerSpec(opacity: 0.8)), bitmapInst, .endLayer()]
            )),
            ("outline translucent root", RenderFrame(
                width: 8, height: 8, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 0.4),
                outlines: store.snapshot(requestsLCD: true), instances: [outlineInst]
            )),
            ("outline isolated layer", RenderFrame(
                width: 8, height: 8, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                outlines: store.snapshot(requestsLCD: true),
                instances: [.beginLayer(bounds: SIMD4(0, 0, 8, 8), clip: NO_CLIP, spec: LayerSpec(opacity: 0.8)), outlineInst, .endLayer()]
            )),
        ]

        #if canImport(Metal)
        let metalRenderer = MTLCreateSystemDefaultDevice().flatMap { try? MetalRenderer(device: $0) }
        #endif

        for (label, frame) in cases {
            let cpu = try Self.paintCPU(frame)
            assertGrayscale(cpu, label: "CPU \(label)")
            #if canImport(Metal)
            if let metalRenderer {
                let metal = try metalRenderer.renderOffscreen(frame).rgba
                assertGrayscale(metal, label: "Metal \(label)")
            }
            #endif
        }
    }

    // MARK: - 6. Linear-Light Blending in CPU Boot (srgbBlend == false) & Metal Parity

    @Test("CpuBootBlend linearToSrgbByte matches exact IEC 61966-2-1 across [0, 1]")
    func linearToSrgbExactness() {
        for i in 0...2048 {
            let lin = Float(i) / 2048.0
            let expected = CpuBootBlend.quantize(RefShader.linearToSRGB(lin) * 255.0)
            let actual = CpuBootBlend.linearToSrgbByte(lin)
            #expect(abs(Int(actual) - Int(expected)) == 0, "lin=\(lin): actual=\(actual) expected=\(expected)")
        }
        // Round-trip every 8-bit sRGB code through srgbToLinear -> linearToSrgbByte.
        for b in UInt8.min...UInt8.max {
            #expect(CpuBootBlend.linearToSrgbByte(CpuBootBlend.srgbToLinear(b)) == b)
        }
    }

    @Test("Linear-light blending (srgbBlend == false) for scalar rects, LCD glyphs, layers, and images matches Metal .bgra8Unorm_srgb")
    func linearLightBlendingParity() throws {
        // 50% linear white over linear black encodes to ~188 in sRGB (vs 128 in sRGB-space blending).
        let halfRect = RenderInstance(
            rect: SIMD4(0, 0, 4, 4),
            fill: SIMD4(0.5, 0.5, 0.5, 0.5),
            params: SIMD4(0, KIND_RECT, 0, 1)
        )
        let linearSimple = RenderFrame(
            width: 4, height: 4, srgbBlend: false, clearColor: SIMD4(0, 0, 0, 1), instances: [halfRect]
        )
        let srgbSimple = RenderFrame(
            width: 4, height: 4, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1), instances: [halfRect]
        )
        let cpuLinSimple = try Self.paintCPU(linearSimple)
        let cpuSrgbSimple = try Self.paintCPU(srgbSimple)
        #expect(abs(Int(cpuLinSimple[0]) - 188) <= 1)
        #expect(abs(Int(cpuSrgbSimple[0]) - 128) <= 1)

        // Composite linear-light scene: colored clear, translucent rect, BGR bitmap LCD glyph, direct VRGB FIR5 outline,
        // isolated layer, and premultiplied sRGB image.
        let lcdAtlas = R8Atlas(width: 6, height: 2, texels: [
            255, 128, 32, 200, 96, 16,
            64, 192, 255, 16, 128, 240,
        ])
        let imgAtlas = RGBA8Atlas(width: 2, height: 2, texels: [
            200, 100, 50, 255, 128, 128, 128, 128,
            50, 200, 100, 255, 255, 255, 255, 255,
        ])
        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 4, x0: 1.33, y0: 1.33, x1: 7.33, y1: 7.33)

        let instances: [RenderInstance] = [
            // Translucent rect in linear light
            RenderInstance(rect: SIMD4(0, 0, 24, 16), fill: SIMD4(0.25, 0.12, 0.05, 0.5), params: SIMD4(0, KIND_RECT, 0, 1)),
            // Bitmap BGR LCD glyph in linear light
            RenderInstance(rect: SIMD4(2, 2, 2, 2), radii: SIMD4(2, 0, 0, 0),
                           fill: SIMD4(0.8, 0.7, 0.6, 0.9), params: SIMD4(0, KIND_GLYPH, 0, 1.0), uv: .zero),
            // Direct VRGB FIR5 outline glyph in linear light
            RenderInstance(rect: SIMD4(8, 2, 10, 10), radii: SIMD4(8, 12, 1, 1),
                           fill: SIMD4(0.9, 0.9, 0.9, 1.0), border: SIMD4(Float(glyph.record), 0, 0, 2),
                           params: SIMD4(0, KIND_GLYPH, 0, 1.0), uv: SIMD4(3, 1, 0, 0)),
            // Isolated layer composited into linear target
            .beginLayer(bounds: SIMD4(18, 2, 4, 4), clip: NO_CLIP, spec: LayerSpec(opacity: 0.6)),
            RenderInstance(rect: SIMD4(18, 2, 4, 4), fill: SIMD4(0.8, 0.2, 0.4, 1.0), params: SIMD4(0, KIND_RECT, 0, 1)),
            .endLayer(),
            // Image primitive sampled from sRGB atlas into linear target
            RenderInstance(rect: SIMD4(2, 8, 4, 4), fill: SIMD4(1, 1, 1, 1),
                           params: SIMD4(0, KIND_IMAGE, Float(IMAGE_FLAG_PREMULTIPLIED | IMAGE_FLAG_NEAREST), 0),
                           uv: SIMD4(0, 0, 2, 2)),
        ]
        let frame = RenderFrame(
            width: 24,
            height: 16,
            srgbBlend: false,
            clearColor: SIMD4(0.05, 0.10, 0.20, 1.0),
            glyphs: lcdAtlas,
            outlines: store.snapshot(requestsLCD: true),
            images: imgAtlas,
            instances: instances
        )

        let cpu = try Self.paintCPU(frame)

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm_srgb, lcd: true).lcd {
                let metal = try renderer.renderOffscreen(frame).rgba
                let diff = Self.maxChannelDiff(metal, cpu)
                #expect(diff <= 2, "Metal .bgra8Unorm_srgb vs CPU Boot linear blend max diff = \(diff)")
            }
        }
        #endif
    }
}
