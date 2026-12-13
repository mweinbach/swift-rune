import Foundation
import Testing
@testable import Rune
import RuneRef

#if canImport(Metal)
@preconcurrency import Metal
#endif

@MainActor
@Suite("2D Subpixel Geometry Compositor Tests")
struct Subpixel2DGeometryCompositorTests {
    private enum FixtureError: Error { case emptyOutline }

    // Physical 2D subpixel geometry presets matching `SubpixelGeometryDescriptor` contract.
    private static let qdOledTriangular = RenderSubpixelGeometry(
        red: SIMD4(-0.25, 0.25, 0.55, 0.58),
        green: SIMD4(0.0, -0.25, 0.52, 0.58),
        blue: SIMD4(0.25, 0.25, 0.55, 0.58),
        params: SIMD4(0.85, 0.0, 0.0, 0.0)
    )

    private static let sStripeRgb = RenderSubpixelGeometry(
        red: SIMD4(-0.25, -0.25, 0.55, 0.58),
        green: SIMD4(-0.25, 0.25, 0.55, 0.58),
        blue: SIMD4(0.25, 0.0, 0.55, 0.52),
        params: SIMD4(0.85, 0.0, 0.0, 0.0)
    )

    private static let sStripeGrb = RenderSubpixelGeometry(
        red: SIMD4(-0.25, 0.25, 0.55, 0.58),
        green: SIMD4(-0.25, -0.25, 0.55, 0.58),
        blue: SIMD4(0.25, 0.0, 0.55, 0.52),
        params: SIMD4(0.85, 0.0, 0.0, 0.0)
    )

    private static let largeBlueRgb = RenderSubpixelGeometry(
        red: SIMD4(-0.375, 0.0, 0.54, 0.50),
        green: SIMD4(-0.125, 0.0, 0.52, 0.50),
        blue: SIMD4(0.25, 0.0, 0.62, 0.50),
        params: SIMD4(0.90, 0.0, 0.0, 0.0)
    )

    private static let woledRwbg = RenderSubpixelGeometry(
        red: SIMD4(-0.375, 0.0, 0.58, 0.50),
        green: SIMD4(0.375, 0.0, 0.58, 0.50),
        blue: SIMD4(0.125, 0.0, 0.58, 0.50),
        params: SIMD4(0.65, 0.0, 0.0, 0.0)
    )

    private static let woledRgwb = RenderSubpixelGeometry(
        red: SIMD4(-0.375, 0.0, 0.56, 0.50),
        green: SIMD4(-0.125, 0.0, 0.56, 0.50),
        blue: SIMD4(0.375, 0.0, 0.58, 0.50),
        params: SIMD4(0.70, 0.0, 0.0, 0.0)
    )

    private static let pentileDiamond = RenderSubpixelGeometry(
        red: SIMD4(-0.25, 0.0, 0.70, 0.65),
        green: SIMD4(0.0, 0.0, 0.50, 0.50),
        blue: SIMD4(0.25, 0.0, 0.70, 0.65),
        params: SIMD4(0.75, 1.0, 0.0, 0.0)
    )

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
        let built = store.glyph(.init(font: 91, glyph: id)) {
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

    private static func pixel(_ rgba: [UInt8], width: Int, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let i = (y * width + x) * 4
        return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]), Int(rgba[i + 3]))
    }

    private static func makeDirect2DFrame(
        store: OutlineStore,
        glyph: OutlineStore.Glyph,
        width: Int = 22,
        height: Int = 22,
        pen: SIMD2<Float> = SIMD2(2, 20),
        fir: Float = 0,
        geometry: RenderSubpixelGeometry,
        fill: SIMD4<Float> = SIMD4(1, 1, 1, 1),
        clear: SIMD4<Float> = SIMD4(0, 0, 0, 1),
        srgbBlend: Bool = true,
        requestsLCDOnOutlines: Bool = true
    ) -> RenderFrame {
        let inst = RenderInstance(
            rect: SIMD4(0, 0, Float(width), Float(height)),
            radii: SIMD4(pen.x, pen.y, 1, 1),
            fill: fill,
            border: SIMD4(Float(glyph.record), 0, 0, 2),
            params: SIMD4(0, KIND_GLYPH, 0, 1),
            uv: SIMD4(5, fir, 0, 0)
        )
        return RenderFrame(
            width: width,
            height: height,
            srgbBlend: srgbBlend,
            clearColor: clear,
            outlines: store.snapshot(requestsLCD: requestsLCDOnOutlines),
            instances: [inst],
            subpixelGeometry: geometry
        )
    }

    // MARK: - 1. ABI Layout & requestsLCD Auto-Detection

    @Test("RenderSubpixelGeometry has exact 64-byte 16-byte-aligned layout and RenderGlobals remains 48 bytes")
    func uniformABILayoutAndRequestsLCD() throws {
        #expect(MemoryLayout<RenderSubpixelGeometry>.size == 64)
        #expect(MemoryLayout<RenderSubpixelGeometry>.stride == 64)
        #expect(MemoryLayout<RenderSubpixelGeometry>.alignment == 16)
        #expect(MemoryLayout<RenderSubpixelGeometry>.offset(of: \.red) == 0)
        #expect(MemoryLayout<RenderSubpixelGeometry>.offset(of: \.green) == 16)
        #expect(MemoryLayout<RenderSubpixelGeometry>.offset(of: \.blue) == 32)
        #expect(MemoryLayout<RenderSubpixelGeometry>.offset(of: \.params) == 48)
        #expect(MemoryLayout<RenderGlobals>.stride == 48)
        #expect(!RenderSubpixelGeometry.none.isActive)
        #expect(Self.qdOledTriangular.isActive)

        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 1, x0: 4, y0: 4, x1: 14, y1: 14)
        // Even when `outlines.requestsLCD == false`, direct `uv.x == 5` triggers `frame.requestsLCD`.
        let frame2D = Self.makeDirect2DFrame(
            store: store, glyph: glyph, geometry: Self.qdOledTriangular, requestsLCDOnOutlines: false
        )
        #expect(frame2D.requestsLCD)
        let scene = CpuBootScene(frame: frame2D)
        #expect(scene.lcd)
        #expect(scene.subpixelGeometry == Self.qdOledTriangular)
    }

    // MARK: - 2. QD-OLED Triangular (2D Vertical + Horizontal Compensation)

    @Test("QD-OLED triangular pre-compensates top/bottom and left/right edges identically across Metal, OpenGL, and CPU Boot")
    func qdOledTriangularParity() throws {
        let store = OutlineStore()
        // Rectangle in outline coords (y up): x in [4, 14], y in [4, 14].
        // With pen = (2, 20):
        //   screen x in [6, 16] (left edge pixel x = 6 has local.x = 4.5, right edge pixel x = 15 has local.x = 13.5)
        //   screen y in [6, 16] (top edge pixel y = 6 has local.y = 13.5, bottom edge pixel y = 15 has local.y = 4.5)
        // Shift edges to fractional coordinates (4.0 -> 4.0) so pixel centers sit right on the edges:
        //   x = 5 -> local.x = 3.5; x = 6 -> local.x = 4.5. Place edges at x0 = 4.5, x1 = 13.5, y0 = 4.5, y1 = 13.5
        //   so pixel centers x = 6 (local.x = 4.5), x = 15 (local.x = 13.5), y = 6 (local.y = 13.5), y = 15 (local.y = 4.5)
        //   lie directly on each of the 4 edges!
        let glyph = try Self.rectOutline(in: store, id: 2, x0: 4.5, y0: 4.5, x1: 13.5, y1: 13.5)

        for fir: Float in [0, 1, 2] {
            let whiteOnBlack = Self.makeDirect2DFrame(
                store: store, glyph: glyph, fir: fir, geometry: Self.qdOledTriangular
            )
            let blackOnWhite = Self.makeDirect2DFrame(
                store: store, glyph: glyph, fir: fir, geometry: Self.qdOledTriangular,
                fill: SIMD4(0, 0, 0, 1), clear: SIMD4(1, 1, 1, 1)
            )

            let cpuWoB = try Self.paintCPU(whiteOnBlack)
            let cpuBoW = try Self.paintCPU(blackOnWhite)

            // Interior pixel (x = 10, y = 10 -> local = (8.5, 9.5)): exact 255 white / 0 black.
            let insideWoB = Self.pixel(cpuWoB, width: 22, x: 10, y: 10)
            #expect(insideWoB.r == 255 && insideWoB.g == 255 && insideWoB.b == 255)
            let insideBoW = Self.pixel(cpuBoW, width: 22, x: 10, y: 10)
            #expect(insideBoW.r == 0 && insideBoW.g == 0 && insideBoW.b == 0)

            // QD-OLED physical layout: Green at TOP (oy = -0.25), R bottom-left (-0.25, +0.25), B bottom-right (+0.25, +0.25).
            // Top horizontal edge (x = 10, y = 6, local.y = 13.5):
            //   - Above edge is outside, below is inside -> physical Green at top is further outside, R/B at bottom are further inside.
            //   - White-on-black: R > G and B > G (suppresses physical green-top fringe); R == B horizontally.
            //   - Black-on-white: G > R and G > B (1 - coverage).
            let topWoB = Self.pixel(cpuWoB, width: 22, x: 10, y: 6)
            #expect(topWoB.r > topWoB.g + 40 && topWoB.b > topWoB.g + 40, "fir \(fir) topWoB=\(topWoB)")
            #expect(abs(topWoB.r - topWoB.b) <= 1)

            let topBoW = Self.pixel(cpuBoW, width: 22, x: 10, y: 6)
            #expect(topBoW.g > topBoW.r + 40 && topBoW.g > topBoW.b + 40, "fir \(fir) topBoW=\(topBoW)")

            // Bottom horizontal edge (x = 10, y = 15, local.y = 4.5):
            //   - Above edge is inside, below is outside -> physical Green at top is further inside, R/B at bottom are further outside.
            //   - White-on-black: G > R and G > B (suppresses physical magenta-bottom fringe).
            //   - Black-on-white: R > G and B > G.
            let botWoB = Self.pixel(cpuWoB, width: 22, x: 10, y: 15)
            #expect(botWoB.g > botWoB.r + 40 && botWoB.g > botWoB.b + 40, "fir \(fir) botWoB=\(botWoB)")
            #expect(abs(botWoB.r - botWoB.b) <= 1)

            let botBoW = Self.pixel(cpuBoW, width: 22, x: 10, y: 15)
            #expect(botBoW.r > botBoW.g + 40 && botBoW.b > botBoW.g + 40, "fir \(fir) botBoW=\(botBoW)")

            // Left vertical edge (x = 6, y = 10, local.x = 4.5): B (+0.25 inside) > G (0) > R (-0.25 outside).
            let leftWoB = Self.pixel(cpuWoB, width: 22, x: 6, y: 10)
            #expect(leftWoB.b > leftWoB.g + 20 && leftWoB.g > leftWoB.r + 20, "fir \(fir) leftWoB=\(leftWoB)")

            // Right vertical edge (x = 15, y = 10, local.x = 13.5): R (-0.25 inside) > G (0) > B (+0.25 outside).
            let rightWoB = Self.pixel(cpuWoB, width: 22, x: 15, y: 10)
            #expect(rightWoB.r > rightWoB.g + 20 && rightWoB.g > rightWoB.b + 20, "fir \(fir) rightWoB=\(rightWoB)")

            #if canImport(Metal)
            if let device = MTLCreateSystemDefaultDevice() {
                let renderer = try MetalRenderer(device: device)
                if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                    let metalWoB = try renderer.renderOffscreen(whiteOnBlack).rgba
                    let metalBoW = try renderer.renderOffscreen(blackOnWhite).rgba
                    #expect(Self.maxChannelDiff(metalWoB, cpuWoB) <= 1, "Metal QD-OLED WoB fir \(fir)")
                    #expect(Self.maxChannelDiff(metalBoW, cpuBoW) <= 1, "Metal QD-OLED BoW fir \(fir)")
                }
            }
            #endif

            #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            try withTestGLTarget { gl, capture in
                let support = gl.prepareOutlineText(lcd: true)
                if support.outlines && support.lcd {
                    let glWoB = try capture(whiteOnBlack.width, whiteOnBlack.height) { try gl.draw(whiteOnBlack) }
                    let glBoW = try capture(blackOnWhite.width, blackOnWhite.height) { try gl.draw(blackOnWhite) }
                    #expect(Self.maxChannelDiff(glWoB.rgba, cpuWoB) <= 2, "GL QD-OLED WoB fir \(fir)")
                    #expect(Self.maxChannelDiff(glBoW.rgba, cpuBoW) <= 2, "GL QD-OLED BoW fir \(fir)")
                }
            }
            #endif
        }
    }

    // MARK: - 3. S-Stripe (Large Blue Right + Stacked R/G Left)

    @Test("S-Stripe RGB and GRB shift Blue horizontally and separate stacked Red/Green vertically across Metal, GL, and CPU")
    func sStripeRgbAndGrbParity() throws {
        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 3, x0: 4.5, y0: 4.5, x1: 13.5, y1: 13.5)

        let frameRgb = Self.makeDirect2DFrame(store: store, glyph: glyph, fir: 1, geometry: Self.sStripeRgb)
        let frameGrb = Self.makeDirect2DFrame(store: store, glyph: glyph, fir: 1, geometry: Self.sStripeGrb)

        let cpuRgb = try Self.paintCPU(frameRgb)
        let cpuGrb = try Self.paintCPU(frameGrb)

        // Left vertical edge (x = 6, y = 10): Blue (+0.25 right/inside) > R == G (-0.25 left/outside).
        let leftRgb = Self.pixel(cpuRgb, width: 22, x: 6, y: 10)
        #expect(leftRgb.b > leftRgb.r + 40 && abs(leftRgb.r - leftRgb.g) <= 1)

        // Right vertical edge (x = 15, y = 10): R == G (-0.25 left/inside) > Blue (+0.25 right/outside).
        let rightRgb = Self.pixel(cpuRgb, width: 22, x: 15, y: 10)
        #expect(rightRgb.r > rightRgb.b + 40 && abs(rightRgb.r - rightRgb.g) <= 1)

        // Top horizontal edge (x = 10, y = 6):
        //   S-Stripe RGB has G at bottom-left (+0.25, inside), B centered (0), R at top-left (-0.25, outside) -> G > B > R.
        //   S-Stripe GRB swaps R and G -> R > B > G.
        let topRgb = Self.pixel(cpuRgb, width: 22, x: 10, y: 6)
        let topGrb = Self.pixel(cpuGrb, width: 22, x: 10, y: 6)
        #expect(topRgb.g > topRgb.b + 20 && topRgb.b > topRgb.r + 20, "topRgb=\(topRgb)")
        #expect(topGrb.r > topGrb.b + 20 && topGrb.b > topGrb.g + 20, "topGrb=\(topGrb)")
        #expect(topRgb.r == topGrb.g && topRgb.g == topGrb.r && topRgb.b == topGrb.b)

        // Bottom horizontal edge (x = 10, y = 15):
        //   S-Stripe RGB: R > B > G; S-Stripe GRB: G > B > R.
        let botRgb = Self.pixel(cpuRgb, width: 22, x: 10, y: 15)
        let botGrb = Self.pixel(cpuGrb, width: 22, x: 10, y: 15)
        #expect(botRgb.r > botRgb.b + 20 && botRgb.b > botRgb.g + 20, "botRgb=\(botRgb)")
        #expect(botGrb.g > botGrb.b + 20 && botGrb.b > botGrb.r + 20, "botGrb=\(botGrb)")

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                #expect(Self.maxChannelDiff(try renderer.renderOffscreen(frameRgb).rgba, cpuRgb) <= 1)
                #expect(Self.maxChannelDiff(try renderer.renderOffscreen(frameGrb).rgba, cpuGrb) <= 1)
            }
        }
        #endif

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                let glRgb = try capture(frameRgb.width, frameRgb.height) { try gl.draw(frameRgb) }
                let glGrb = try capture(frameGrb.width, frameGrb.height) { try gl.draw(frameGrb) }
                #expect(Self.maxChannelDiff(glRgb.rgba, cpuRgb) <= 2)
                #expect(Self.maxChannelDiff(glGrb.rgba, cpuGrb) <= 2)
            }
        }
        #endif
    }

    // MARK: - 4. Asymmetric Large-Blue RGB & WOLED RWBG / RGWB

    @Test("Asymmetric Large-Blue RGB widens Blue aperture and WOLED RWBG places Green right of Blue across Metal, GL, and CPU")
    func asymmetricLargeBlueAndWoledParity() throws {
        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 4, x0: 4.5, y0: 4.5, x1: 13.5, y1: 13.5)

        let frameLargeBlue = Self.makeDirect2DFrame(store: store, glyph: glyph, fir: 0, geometry: Self.largeBlueRgb)
        let frameRwbg = Self.makeDirect2DFrame(store: store, glyph: glyph, fir: 1, geometry: Self.woledRwbg)
        let frameRgwb = Self.makeDirect2DFrame(store: store, glyph: glyph, fir: 1, geometry: Self.woledRgwb)

        let cpuLB = try Self.paintCPU(frameLargeBlue)
        let cpuRwbg = try Self.paintCPU(frameRwbg)
        let cpuRgwb = try Self.paintCPU(frameRgwb)

        // Asymmetric Large-Blue RGB: R(-0.375) < G(-0.125) < B(+0.250) horizontally.
        // Left edge white-on-black: B > G > R. Right edge white-on-black: R > G > B.
        let lbLeft = Self.pixel(cpuLB, width: 22, x: 6, y: 10)
        let lbRight = Self.pixel(cpuLB, width: 22, x: 15, y: 10)
        #expect(lbLeft.b > lbLeft.g + 30 && lbLeft.g > lbLeft.r + 30, "lbLeft=\(lbLeft)")
        #expect(lbRight.r > lbRight.g + 30 && lbRight.g > lbRight.b + 30, "lbRight=\(lbRight)")
        // Wider Blue filterRadiusX (0.62 vs Green 0.52) has a strictly gentler coverage derivative d(cov)/dx:
        // shifting the left edge by +0.40 px changes coverage by 0.40/(2*rx) (~82/255 for Blue vs ~98/255 for Green).
        let shiftedGlyph = try Self.rectOutline(in: store, id: 40, x0: 4.90, y0: 4.5, x1: 13.5, y1: 13.5)
        let cpuLBShifted = try Self.paintCPU(Self.makeDirect2DFrame(
            store: store, glyph: shiftedGlyph, fir: 0, geometry: Self.largeBlueRgb
        ))
        let lbLeftShifted = Self.pixel(cpuLBShifted, width: 22, x: 6, y: 10)
        let greenDelta = lbLeft.g - lbLeftShifted.g
        let blueDelta = lbLeft.b - lbLeftShifted.b
        #expect(blueDelta > 60 && greenDelta > blueDelta + 10,
                "Blue wider aperture delta (\(blueDelta)) should be gentler than Green (\(greenDelta))")

        // WOLED RWBG: Green (+0.375) is physically to the RIGHT of Blue (+0.125), opposite of standard RGB!
        // On white-on-black left edge (right is inside): G > B > R.
        // On white-on-black right edge (left is inside): R > B > G.
        let rwbgLeft = Self.pixel(cpuRwbg, width: 22, x: 6, y: 10)
        let rwbgRight = Self.pixel(cpuRwbg, width: 22, x: 15, y: 10)
        #expect(rwbgLeft.g > rwbgLeft.b + 15 && rwbgLeft.b > rwbgLeft.r + 40, "rwbgLeft=\(rwbgLeft)")
        #expect(rwbgRight.r > rwbgRight.b + 40 && rwbgRight.b > rwbgRight.g + 15, "rwbgRight=\(rwbgRight)")

        // WOLED RGWB: Blue (+0.375) is rightmost, Green (-0.125) center-left, Red (-0.375) leftmost.
        let rgwbLeft = Self.pixel(cpuRgwb, width: 22, x: 6, y: 10)
        let rgwbRight = Self.pixel(cpuRgwb, width: 22, x: 15, y: 10)
        #expect(rgwbLeft.b > rgwbLeft.g + 40 && rgwbLeft.g > rgwbLeft.r + 15, "rgwbLeft=\(rgwbLeft)")
        #expect(rgwbRight.r > rgwbRight.g + 15 && rgwbRight.g > rgwbRight.b + 40, "rgwbRight=\(rgwbRight)")

        // Solid interior exact energy conservation (255).
        for buf in [cpuLB, cpuRwbg, cpuRgwb] {
            let p = Self.pixel(buf, width: 22, x: 10, y: 10)
            #expect(p.r == 255 && p.g == 255 && p.b == 255)
        }

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                #expect(Self.maxChannelDiff(try renderer.renderOffscreen(frameLargeBlue).rgba, cpuLB) <= 1)
                #expect(Self.maxChannelDiff(try renderer.renderOffscreen(frameRwbg).rgba, cpuRwbg) <= 1)
                #expect(Self.maxChannelDiff(try renderer.renderOffscreen(frameRgwb).rgba, cpuRgwb) <= 1)
            }
        }
        #endif

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                for (frame, cpu, label) in [(frameLargeBlue, cpuLB, "LargeBlue"), (frameRwbg, cpuRwbg, "RWBG"), (frameRgwb, cpuRgwb, "RGWB")] {
                    let rendered = try capture(frame.width, frame.height) { try gl.draw(frame) }
                    #expect(Self.maxChannelDiff(rendered.rgba, cpu) <= 2, "GL \(label)")
                }
            }
        }
        #endif
    }

    // MARK: - 5. PenTile RGGB Diamond Checkerboard Parity (Even & Odd Viewport Heights!)

    @Test("PenTile Diamond toggles R/B phase across (px + py) & 1 while keeping Green centered and sharper across Metal, GL, and CPU")
    func pentileDiamondCheckerboardParity() throws {
        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 5, x0: 4.5, y0: 4.5, x1: 13.5, y1: 13.5)

        // Test BOTH even height (22) and odd height (21) to prove OpenGL's top-down screen parity
        // matches Metal and CPU Boot regardless of framebuffer height parity!
        for height in [22, 21] {
            let frame = Self.makeDirect2DFrame(
                store: store, glyph: glyph, width: 22, height: height, pen: SIMD2(2, 20),
                fir: 0, geometry: Self.pentileDiamond
            )
            let cpu = try Self.paintCPU(frame)

            // Left vertical edge at x = 6, rows y = 10 (even parity: (6+10)&1 == 0) and y = 11 (odd parity: (6+11)&1 == 1).
            let evenPx = Self.pixel(cpu, width: 22, x: 6, y: 10)
            let oddPx = Self.pixel(cpu, width: 22, x: 6, y: 11)
            // Even parity: R = -0.25 (outside), B = +0.25 (inside) -> B > R.
            #expect(evenPx.b > evenPx.r + 30, "h=\(height) evenPx=\(evenPx)")
            // Odd parity: ox flips sign -> R = +0.25 (inside), B = -0.25 (outside) -> R > B, exact R<->B swap!
            #expect(oddPx.r > oddPx.b + 30, "h=\(height) oddPx=\(oddPx)")
            #expect(evenPx.r == oddPx.b && evenPx.b == oddPx.r)
            // Green is centered (ox == 0) so identical on even and odd rows.
            #expect(evenPx.g == oddPx.g)

            // Metamer aperture: Green (rx = 0.50) has a steeper transition than low-pass R/B (rx = 0.70):
            // at an edge 0.30 px left of pixel center (x0 = 4.2), Green at x=5 (local.x=3.5, window [3.0, 4.0]) is 0
            // while odd-parity R (ox = +0.1875, rx = 0.70, window [2.9875, 4.3875]) already catches the soft edge!
            let softEdgeGlyph = try Self.rectOutline(in: store, id: 50 + UInt32(height), x0: 4.2, y0: 4.5, x1: 13.5, y1: 13.5)
            let cpuSoft = try Self.paintCPU(Self.makeDirect2DFrame(
                store: store, glyph: softEdgeGlyph, width: 22, height: height, pen: SIMD2(2, 20),
                fir: 0, geometry: Self.pentileDiamond
            ))
            let softPrev = Self.pixel(cpuSoft, width: 22, x: 5, y: 10)
            let softEdge = Self.pixel(cpuSoft, width: 22, x: 6, y: 10)
            #expect(softPrev.g == 0 && softPrev.r > 20, "Wider R/B Metamer aperture should soften edge relative to sharp Green")
            #expect(softEdge.g - softPrev.g > softEdge.r - softPrev.r + 30)

            #if canImport(Metal)
            if let device = MTLCreateSystemDefaultDevice() {
                let renderer = try MetalRenderer(device: device)
                if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                    let metal = try renderer.renderOffscreen(frame).rgba
                    #expect(Self.maxChannelDiff(metal, cpu) <= 1, "Metal PenTile h=\(height)")
                }
            }
            #endif

            #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            try withTestGLTarget { gl, capture in
                let support = gl.prepareOutlineText(lcd: true)
                if support.outlines && support.lcd {
                    let rendered = try capture(frame.width, frame.height) { try gl.draw(frame) }
                    #expect(Self.maxChannelDiff(rendered.rgba, cpu) <= 2, "GL PenTile h=\(height)")
                }
            }
            #endif
        }
    }

    // MARK: - 6. Cached 3×-Wide R8 Atlas Fill (Modes 10/11/12 & Non-3-Aligned dst.x) + Multi-Glyph Mode 4 Tile

    @Test("Cached 3x-wide R8 atlas fill (modes 10, 11, 12) matches direct uv.x == 5 across Metal, OpenGL, and CPU including non-3-aligned dst.x")
    func cachedAtlasFillModes10to12AndNon3AlignedDstX() throws {
        let store = OutlineStore()
        // Curved + angled glyph so every channel has distinct non-trivial 2D coverage.
        let glyph = try Self.rectOutline(in: store, id: 6, x0: 2.35, y0: 2.35, x1: 11.35, y1: 11.35)
        let logicalW = 16
        let logicalH = 16
        let penLogical = SIMD2<Float>(2.0, 14.0)
        let curves = try #require(store.snapshot(requestsLCD: false))

        // Test all 3 filter modes (10=box, 11=fir5, 12=light5) and non-3-aligned atlas X placements (1, 2, 3)!
        let geometries: [(String, RenderSubpixelGeometry)] = [
            ("QD-OLED", Self.qdOledTriangular),
            ("S-Stripe", Self.sStripeRgb),
            ("WOLED-RWBG", Self.woledRwbg),
        ]

        #if canImport(Metal)
        let metalRenderer = MTLCreateSystemDefaultDevice().flatMap { try? MetalRenderer(device: $0) }
        let metalSupportsDual = metalRenderer?.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd == true
        #endif

        for (gName, geom) in geometries {
            for (covMode, fir) in [(UInt32(10), Float(0)), (UInt32(11), Float(1)), (UInt32(12), Float(2))] {
                // Ground truth from direct outline `uv.x == 5` (non-parity geometry -> matches cached R8 atlas fill!).
                let directFrame = Self.makeDirect2DFrame(
                    store: store, glyph: glyph, width: logicalW, height: logicalH,
                    pen: penLogical, fir: fir, geometry: geom
                )
                let directCPU = try Self.paintCPU(directFrame)

                // Verify direct packed mode 10/11/12 evaluation on CPU Boot vs Metal at non-3-aligned rect.x = 1 and 2.
                for dstX in [1, 2, 3] {
                    let dstY = 2
                    let atlasW = dstX + logicalW * 3 + 2
                    let atlasH = dstY + logicalH + 2
                    let packedInst = RenderInstance(
                        rect: SIMD4(Float(dstX), Float(dstY), Float(logicalW * 3), Float(logicalH)),
                        radii: SIMD4(Float(dstX) + penLogical.x * 3.0, Float(dstY) + penLogical.y, 1, 1),
                        fill: SIMD4(1, 1, 1, 1),
                        border: SIMD4(Float(glyph.record), 0, 0, Float(covMode)),
                        params: SIMD4(0, KIND_GLYPH, 0, 1)
                    )
                    let packedFrame = RenderFrame(
                        width: atlasW, height: atlasH, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                        outlines: curves, instances: [packedInst], subpixelGeometry: geom
                    )
                    let packedCPU = try Self.paintCPU(packedFrame, lcd: false)
                    // Extract packed R8 atlas from CPU Boot's rendered red channel and compare bitmap LCD sampling with directCPU!
                    var r8Texels = [UInt8](repeating: 0, count: atlasW * atlasH)
                    for py in 0..<atlasH {
                        for px in 0..<atlasW {
                            r8Texels[py * atlasW + px] = packedCPU[(py * atlasW + px) * 4]
                        }
                    }
                    let bitmapInst = RenderInstance(
                        rect: SIMD4(0, 0, Float(logicalW), Float(logicalH)),
                        radii: SIMD4(1, 0, 0, 0),
                        fill: SIMD4(1, 1, 1, 1),
                        params: SIMD4(0, KIND_GLYPH, 0, 1),
                        uv: SIMD4(Float(dstX), Float(dstY), 0, 0)
                    )
                    let cpuFromPackedAtlas = try Self.paintCPU(RenderFrame(
                        width: logicalW, height: logicalH, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                        glyphs: R8Atlas(width: atlasW, height: atlasH, texels: r8Texels),
                        instances: [bitmapInst],
                        subpixelGeometry: geom
                    ))
                    #expect(Self.maxChannelDiff(cpuFromPackedAtlas, directCPU) <= 1,
                            "CPU packed mode \(covMode) dstX=\(dstX) \(gName) vs direct")

                    // Now test REAL deferred GPU R8 atlas fill via `OutlineMaskPlan` (QueuedOutlineFill.instance)
                    // followed by bitmap `lcd_mask` sampling (`radii.x == 1.0`)!
                    let baseAtlas = R8Atlas(width: atlasW, height: atlasH, texels: [UInt8](repeating: 0, count: atlasW * atlasH))
                    let fillJob = QueuedOutlineFill(
                        rect: SIMD4(UInt32(dstX), UInt32(dstY), UInt32(logicalW * 3), UInt32(logicalH)),
                        fill: OutlineFillParams(
                            record: glyph.record, hint: 0, scale: 1, radius: 0,
                            pen: SIMD2(penLogical.x * 3.0, penLogical.y), coverage: covMode
                        )
                    )
                    let plan = OutlineMaskPlan(base: baseAtlas, curves: curves, fills: [fillJob], baseGeneration: 1, epoch: 1)
                    var gpuCachedFrame = RenderFrame(
                        width: logicalW, height: logicalH, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                        glyphs: baseAtlas,
                        outlines: nil,
                        instances: [bitmapInst],
                        subpixelGeometry: geom
                    )
                    gpuCachedFrame.maskFills = plan

                    #if canImport(Metal)
                    if let metalRenderer, metalSupportsDual {
                        let metalCached = try metalRenderer.renderOffscreen(gpuCachedFrame).rgba
                        #expect(Self.maxChannelDiff(metalCached, directCPU) <= 1,
                                "Metal GPU R8 atlas fill mode \(covMode) dstX=\(dstX) \(gName) vs direct")
                        // Also check solid interior == 255 exact.
                        let inside = Self.pixel(metalCached, width: logicalW, x: 8, y: 8)
                        #expect(inside.r == 255 && inside.g == 255 && inside.b == 255)
                    }
                    #endif

                    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
                    try withTestGLTarget { gl, capture in
                        let support = gl.prepareOutlineText(lcd: true)
                        if support.outlines && support.lcd {
                            let glCached = try capture(logicalW, logicalH) { try gl.draw(gpuCachedFrame) }
                            #expect(Self.maxChannelDiff(glCached.rgba, directCPU) <= 2,
                                    "GL GPU R8 atlas fill mode \(covMode) dstX=\(dstX) \(gName) vs direct")
                            let inside = Self.pixel(glCached.rgba, width: logicalW, x: 8, y: 8)
                            #expect(inside.r == 255 && inside.g == 255 && inside.b == 255)
                        }
                    }
                    #endif
                }
            }
        }
    }

    @Test("Multi-glyph composite mode 4 tile with sub-glyph coverage 11 matches across Metal, OpenGL, and CPU Boot and invalidates on geometry change")
    func multiGlyphCompositeTileAndGeometryInvalidation() throws {
        let store = OutlineStore()
        let g1 = try Self.rectOutline(in: store, id: 10, x0: 1.35, y0: 2.35, x1: 7.35, y1: 11.35)
        let g2 = try Self.rectOutline(in: store, id: 11, x0: 5.25, y0: 4.25, x1: 12.25, y1: 13.25)

        let logicalW = 16
        let logicalH = 16
        let group = TextOutlineGroup(
            size: SIMD2(Float(logicalW), Float(logicalH)),
            glyphs: [
                TextOutlineGlyph(rect: SIMD4(0, 0, Float(logicalW), Float(logicalH)),
                                 outline: GlyphOutline(pen: SIMD2(1, 14), scale: 1, zoom: 1, record: g1.record, coverage: 0)),
                TextOutlineGlyph(rect: SIMD4(0, 0, Float(logicalW), Float(logicalH)),
                                 outline: GlyphOutline(pen: SIMD2(1, 14), scale: 1, zoom: 1, record: g2.record, coverage: 0)),
            ],
            smoothing: .windfoil,
            generation: store.generation
        )
        // Construct a mode-4 composite tile manually with gmode == 11 (2D subpixel fir5) for both components.
        let baseTile = try #require(DesktopOutlineTile(group: group, logicalWidth: logicalW, logicalHeight: logicalH, lcdCoverage: 5))
        // Patch the stored mode-4 record's sub-glyph coverage from 5 -> 11 directly via a fresh OutlineStore copy.
        let baseFill = try #require(store.fill(for: baseTile))
        #expect(baseFill.coverage == 4)
        let snapshot0 = try #require(store.snapshot(requestsLCD: false))
        var patchedTexels = snapshot0.texels
        let rec = Int(baseFill.record)
        let count = Int(patchedTexels[rec].x)
        #expect(count == 2)
        for idx in 0..<count {
            patchedTexels[rec + 1 + 3 * idx + 2].z = 11 // gmode = 11 (2D subpixel fir5)
        }
        let patchedStore = OutlineStore(texels: patchedTexels)
        let curves = RenderOutlineAtlas(
            storeID: UUID(),
            generation: 1,
            texels: patchedTexels,
            usedTexels: snapshot0.usedTexels,
            requestsLCD: false
        )

        // Place tile at non-3-aligned dstX = 2 in the R8 atlas!
        let dstX = 2
        let dstY = 1
        let atlasW = dstX + logicalW * 3 + 2
        let atlasH = dstY + logicalH + 2
        let baseAtlas = R8Atlas(width: atlasW, height: atlasH, texels: [UInt8](repeating: 0, count: atlasW * atlasH))
        let fillJob = QueuedOutlineFill(
            rect: SIMD4(UInt32(dstX), UInt32(dstY), UInt32(logicalW * 3), UInt32(logicalH)),
            fill: OutlineFillParams(record: baseFill.record, scale: 1, pen: .zero, coverage: 4)
        )
        let plan = OutlineMaskPlan(base: baseAtlas, curves: curves, fills: [fillJob], baseGeneration: 1, epoch: 1)
        let bitmapInst = RenderInstance(
            rect: SIMD4(0, 0, Float(logicalW), Float(logicalH)),
            radii: SIMD4(1, 0, 0, 0),
            fill: SIMD4(1, 1, 1, 1),
            params: SIMD4(0, KIND_GLYPH, 0, 1),
            uv: SIMD4(Float(dstX), Float(dstY), 0, 0)
        )

        func cpuCompositeReference(_ geom: RenderSubpixelGeometry) throws -> [UInt8] {
            // Mode 4 is also used for direct BGR glyphs. A queued atlas
            // fill selects the composite tile path and rounds to R8.
            let tileInst = QueuedOutlineFill(
                rect: SIMD4(0, 0, UInt32(logicalW * 3), UInt32(logicalH)),
                fill: fillJob.fill
            ).instance
            #expect(tileInst.params.w < 0)
            let tileScene = CpuBootScene(
                instances: [tileInst],
                size: (logicalW * 3, logicalH),
                clear: SIMD4(0, 0, 0, 1),
                lcd: false,
                srgbBlend: true,
                outlines: patchedStore,
                subpixelGeometry: geom
            )
            var tileTarget = CpuBootTarget(width: logicalW * 3, height: logicalH)
            _ = try CpuBoot.paint(tileScene, into: &tileTarget, threads: 1)
            let tileRGBA = tileTarget.toRGBA8Tight()
            var atlasBytes = [UInt8](repeating: 0, count: atlasW * atlasH)
            for y in 0..<logicalH {
                for x in 0..<(logicalW * 3) {
                    atlasBytes[(dstY + y) * atlasW + (dstX + x)] = tileRGBA[(y * logicalW * 3 + x) * 4]
                }
            }
            return try Self.paintCPU(RenderFrame(
                width: logicalW, height: logicalH, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                glyphs: R8Atlas(width: atlasW, height: atlasH, texels: atlasBytes),
                instances: [bitmapInst],
                subpixelGeometry: geom
            ))
        }

        let cpuQd = try cpuCompositeReference(Self.qdOledTriangular)
        let cpuWoled = try cpuCompositeReference(Self.woledRwbg)
        #expect(Self.maxChannelDiff(cpuQd, cpuWoled) > 30, "Different geometries must produce distinct composite masks")

        var frameQd = RenderFrame(
            width: logicalW, height: logicalH, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
            glyphs: baseAtlas, instances: [bitmapInst], subpixelGeometry: Self.qdOledTriangular
        )
        frameQd.maskFills = plan

        // Re-use the EXACT same `OutlineMaskPlan` with a DIFFERENT `subpixelGeometry` to verify GPU cache invalidation!
        var frameWoled = frameQd
        frameWoled.subpixelGeometry = Self.woledRwbg

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                let metalQd = try renderer.renderOffscreen(frameQd).rgba
                let metalWoled = try renderer.renderOffscreen(frameWoled).rgba
                #expect(Self.maxChannelDiff(metalQd, cpuQd) <= 1)
                #expect(Self.maxChannelDiff(metalWoled, cpuWoled) <= 1)
            }
        }
        #endif

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                let glQd = try capture(logicalW, logicalH) { try gl.draw(frameQd) }
                let glWoled = try capture(logicalW, logicalH) { try gl.draw(frameWoled) }
                #expect(Self.maxChannelDiff(glQd.rgba, cpuQd) <= 2)
                #expect(Self.maxChannelDiff(glWoled.rgba, cpuWoled) <= 2)
            }
        }
        #endif
    }

    // MARK: - 7. Translucent Root, Isolated Layer Grayscale Fallback & Linear-Light Parity

    @Test("Direct 2D subpixel uv.x == 5 falls back cleanly to grayscale (r+g+b)/3 on translucent roots and isolated layers, and matches in linear light")
    func translucentFallbackAndLinearLightParity() throws {
        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 20, x0: 3.35, y0: 3.35, x1: 11.35, y1: 11.35)
        let inst = RenderInstance(
            rect: SIMD4(0, 0, 16, 16),
            radii: SIMD4(1, 15, 1, 1),
            fill: SIMD4(1, 1, 1, 1),
            border: SIMD4(Float(glyph.record), 0, 0, 2),
            params: SIMD4(0, KIND_GLYPH, 0, 1),
            uv: SIMD4(5, 1, 0, 0)
        )
        let translucentRoot = RenderFrame(
            width: 16, height: 16, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 0.5),
            outlines: store.snapshot(requestsLCD: true),
            instances: [inst],
            subpixelGeometry: Self.qdOledTriangular
        )
        let isolatedLayer = RenderFrame(
            width: 16, height: 16, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1.0),
            outlines: store.snapshot(requestsLCD: true),
            instances: [
                .beginLayer(bounds: SIMD4(0, 0, 16, 16), clip: NO_CLIP, spec: LayerSpec(opacity: 0.75)),
                inst,
                .endLayer(),
            ],
            subpixelGeometry: Self.qdOledTriangular
        )
        let linearFrame = RenderFrame(
            width: 16, height: 16, srgbBlend: false, clearColor: SIMD4(0.05, 0.08, 0.12, 1.0),
            outlines: store.snapshot(requestsLCD: true),
            instances: [inst],
            subpixelGeometry: Self.qdOledTriangular
        )

        func assertGrayscale(_ rgba: [UInt8], label: String) {
            var hasInk = false
            for i in stride(from: 0, to: rgba.count, by: 4) {
                if rgba[i] > 40 { hasInk = true }
                #expect(rgba[i] == rgba[i + 1] && rgba[i] == rgba[i + 2], "\(label) pixel \(i / 4) not grayscale")
            }
            #expect(hasInk, "\(label) should render visible grayscale ink")
        }

        let cpuTranslucent = try Self.paintCPU(translucentRoot)
        let cpuLayer = try Self.paintCPU(isolatedLayer)
        let cpuLinear = try Self.paintCPU(linearFrame)
        assertGrayscale(cpuTranslucent, label: "CPU translucent")
        assertGrayscale(cpuLayer, label: "CPU isolated layer")

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let renderer = try MetalRenderer(device: device)
            let metalTranslucent = try renderer.renderOffscreen(translucentRoot).rgba
            let metalLayer = try renderer.renderOffscreen(isolatedLayer).rgba
            assertGrayscale(metalTranslucent, label: "Metal translucent")
            assertGrayscale(metalLayer, label: "Metal isolated layer")
            #expect(Self.maxChannelDiff(metalLayer, cpuLayer) <= 1)

            if renderer.renderEngine.outlineSupport(format: .bgra8Unorm_srgb, lcd: true).lcd {
                let metalLinear = try renderer.renderOffscreen(linearFrame).rgba
                #expect(Self.maxChannelDiff(metalLinear, cpuLinear) <= 2)
            }
        }
        #endif

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { gl, capture in
            let support = gl.prepareOutlineText(lcd: true)
            if support.outlines && support.lcd {
                let glLayer = try capture(16, 16) { try gl.draw(isolatedLayer) }
                assertGrayscale(glLayer.rgba, label: "GL isolated layer")
                #expect(Self.maxChannelDiff(glLayer.rgba, cpuLayer) <= 2)

                let glLinear = try capture(16, 16) { try gl.draw(linearFrame) }
                #expect(Self.maxChannelDiff(glLinear.rgba, cpuLinear) <= 2)
            }
        }
        #endif
    }

    // MARK: - 8. Rotated 90°/270° PenTile Vertical Checkerboard Parity & Custom Static Offset Preservation

    @Test("Rotated 90°/270° PenTile flips R/B vertically across (px + py) & 1 and customParityY preserves static orthogonal offset across Metal, GL, CPU Boot, and OutlineCover")
    func rotatedPentileVerticalParityAndCustomStaticOffset() throws {
        let store = OutlineStore()
        let glyph = try Self.rectOutline(in: store, id: 60, x0: 4.5, y0: 4.5, x1: 13.5, y1: 13.5)

        let pentile90Desc = SubpixelGeometryDescriptor.pentileDiamond.rotated(by: 90)
        let pentile270Desc = SubpixelGeometryDescriptor.pentileDiamond.rotated(by: 270)
        let geom90 = pentile90Desc.toRenderSubpixelGeometry()
        let geom270 = pentile270Desc.toRenderSubpixelGeometry()
        #expect(geom90.params.y == 1.0 && geom90.params.z == 1.0)
        #expect(geom270.params.y == 1.0 && geom270.params.z == 1.0)

        for height in [22, 21] {
            let frame90 = Self.makeDirect2DFrame(
                store: store, glyph: glyph, width: 22, height: height, pen: SIMD2(2, 20),
                fir: 0, geometry: geom90
            )
            let frame270 = Self.makeDirect2DFrame(
                store: store, glyph: glyph, width: 22, height: height, pen: SIMD2(2, 20),
                fir: 0, geometry: geom270
            )
            let cpu90 = try Self.paintCPU(frame90)
            let cpu270 = try Self.paintCPU(frame270)

            // Top horizontal edge at y = 6, cols x = 10 (even: (10+6)&1 == 0) and x = 11 (odd: (11+6)&1 == 1).
            // At 90° CW: Red=(0, -0.25 [top/outside]), Blue=(0, +0.25 [bottom/inside]), parityFlipVertical=true.
            //   - Even pixel (10, 6): B > R.
            //   - Odd  pixel (11, 6): oy negates -> R > B, exact R<->B swap!
            // At 270° CW: Red=(0, +0.25), Blue=(0, -0.25) -> exact inverse of 90°!
            let even90 = Self.pixel(cpu90, width: 22, x: 10, y: 6)
            let odd90 = Self.pixel(cpu90, width: 22, x: 11, y: 6)
            #expect(even90.b > even90.r + 30, "90° h=\(height) even=\(even90)")
            #expect(odd90.r > odd90.b + 30, "90° h=\(height) odd=\(odd90)")
            #expect(even90.r == odd90.b && even90.b == odd90.r && even90.g == odd90.g)

            let even270 = Self.pixel(cpu270, width: 22, x: 10, y: 6)
            let odd270 = Self.pixel(cpu270, width: 22, x: 11, y: 6)
            #expect(even270.r > even270.b + 30, "270° h=\(height) even=\(even270)")
            #expect(odd270.b > odd270.r + 30, "270° h=\(height) odd=\(odd270)")
            #expect(even270.r == even90.b && even270.b == even90.r)

            // Verify OutlineCover.subpixel2DCoverageRGB matches CPU Boot at odd/even pixels with parityFlipVertical=true.
            let sub2D90 = pentile90Desc.toOutlineSubpixel2D(forCachedAtlas: false)
            let covEven = OutlineCover.subpixel2DCoverageRGB(
                store: store, record: glyph.record, local: SIMD2(8.5, 13.5), scale: 1,
                coverage: 10, subpixel2D: sub2D90, checkerboardParityFlip: false, parityFlipVertical: true
            )
            let covOdd = OutlineCover.subpixel2DCoverageRGB(
                store: store, record: glyph.record, local: SIMD2(9.5, 13.5), scale: 1,
                coverage: 10, subpixel2D: sub2D90, checkerboardParityFlip: true, parityFlipVertical: true
            )
            #expect(covEven.z > covEven.x + 0.15 && covOdd.x > covOdd.z + 0.15)
            #expect(abs(covEven.x - covOdd.z) < 1e-4 && abs(covEven.z - covOdd.x) < 1e-4)

            #if canImport(Metal)
            if let device = MTLCreateSystemDefaultDevice() {
                let renderer = try MetalRenderer(device: device)
                if renderer.renderEngine.outlineSupport(format: .bgra8Unorm, lcd: true).lcd {
                    #expect(Self.maxChannelDiff(try renderer.renderOffscreen(frame90).rgba, cpu90) <= 1, "Metal PenTile 90° h=\(height)")
                    #expect(Self.maxChannelDiff(try renderer.renderOffscreen(frame270).rgba, cpu270) <= 1, "Metal PenTile 270° h=\(height)")
                }
            }
            #endif

            #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            try withTestGLTarget { gl, capture in
                let support = gl.prepareOutlineText(lcd: true)
                if support.outlines && support.lcd {
                    let gl90 = try capture(frame90.width, frame90.height) { try gl.draw(frame90) }
                    let gl270 = try capture(frame270.width, frame270.height) { try gl.draw(frame270) }
                    #expect(Self.maxChannelDiff(gl90.rgba, cpu90) <= 2, "GL PenTile 90° h=\(height)")
                    #expect(Self.maxChannelDiff(gl270.rgba, cpu270) <= 2, "GL PenTile 270° h=\(height)")
                }
            }
            #endif
        }

        // Custom geometry with parity on X AND static offsetY=+0.20 at 0°:
        // At 0° (parityFlipVertical == false), top horizontal edge has R & B shifted down (+0.20 inside) > G on BOTH even AND odd pixels!
        // At 90° (parityFlipVertical == true), static offset moves to X=-0.20 (left), while parity flips Y on horizontal edges!
        let customParityY = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.20, filterRadiusX: 0.60, filterRadiusY: 0.60),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.20, filterRadiusX: 0.60, filterRadiusY: 0.60),
            checkerboardParityFlip: true,
            subpixelStrength: 0.85
        )
        let frameCustom0 = Self.makeDirect2DFrame(
            store: store, glyph: glyph, width: 22, height: 22, pen: SIMD2(2, 20),
            fir: 0, geometry: customParityY.toRenderSubpixelGeometry()
        )
        let cpuCustom0 = try Self.paintCPU(frameCustom0)
        let topEven0 = Self.pixel(cpuCustom0, width: 22, x: 10, y: 6)
        let topOdd0 = Self.pixel(cpuCustom0, width: 22, x: 11, y: 6)
        // Static offsetY=+0.20 is preserved unflipped on BOTH even and odd columns at 0°!
        #expect(topEven0.r > topEven0.g + 25 && topEven0.b > topEven0.g + 25)
        #expect(topOdd0.r > topOdd0.g + 25 && topOdd0.b > topOdd0.g + 25)
        #expect(topEven0 == topOdd0)

        let frameCustom90 = Self.makeDirect2DFrame(
            store: store, glyph: glyph, width: 22, height: 22, pen: SIMD2(2, 20),
            fir: 0, geometry: customParityY.rotated(by: 90).toRenderSubpixelGeometry()
        )
        let cpuCustom90 = try Self.paintCPU(frameCustom90)
        // Left vertical edge at x = 6, rows y = 10 & 11: rotated static offsetX = -0.20 (outside) keeps G > R, B on BOTH rows!
        let leftEven90 = Self.pixel(cpuCustom90, width: 22, x: 6, y: 10)
        let leftOdd90 = Self.pixel(cpuCustom90, width: 22, x: 6, y: 11)
        #expect(leftEven90.g > leftEven90.r + 25 && leftEven90.g > leftEven90.b + 25)
        #expect(leftOdd90.g > leftOdd90.r + 25 && leftOdd90.g > leftOdd90.b + 25)
        // Top horizontal edge at y = 6, cols x = 10 & 11: rotated parity-flipping Y alternates B > R (even) <-> R > B (odd)!
        let topEven90 = Self.pixel(cpuCustom90, width: 22, x: 10, y: 6)
        let topOdd90 = Self.pixel(cpuCustom90, width: 22, x: 11, y: 6)
        #expect(topEven90.b > topEven90.r + 25 && topOdd90.r > topOdd90.b + 25)
    }
}
