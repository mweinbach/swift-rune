import Foundation
#if canImport(Metal)
import Metal
#endif
import Rune
import RuneDemoRendering
import RuneFX
import RuneLight
import RuneRef

/// Port of `examples/site-scenes`: the material stills on Rune's home page (`www/`),
/// rendered headlessly at 2x (1920x1080): liquid metal from `RuneFX`, and glass and light
/// from `RuneLight`, over linear-light backdrop/pool/shadow frames resolved with TPDF dither.
///
/// Usage: `rune-site-scenes [--out target/site-scenes] [--only NAME] [--t SECONDS]`
/// Also supports `--list-scenes` and `--snap PATH [--scene NAME]` for headless parity tooling.
private let wPt: Float = 960.0
private let hPt: Float = 540.0
private let scaleFactor: Float = 2.0
private let pxW: Int = Int(wPt * scaleFactor)
private let pxH: Int = Int(hPt * scaleFactor)
private let hue: Float = 245.0
private let sceneNames = ["metal", "glass", "light"]

private func pxRect(_ r: SIMD4<Float>) -> SIMD4<Float> {
    r * scaleFactor
}

private func lin(_ c: Color) -> SIMD3<Float> {
    SIMD3<Float>(c.r, c.g, c.b)
}

/// Match the Rune instances used by the Rust renderer. Keep the color
/// pools in the same 16 pieces, with open stops between adjacent rings.
private struct SitePaint {
    var instances: [RenderInstance] = []
    var prims: [Prim] = []

    mutating func rect(_ r: SIMD4<Float>, radius: Float, _ c: Color) {
        instances.append(RenderInstance(rect: pxRect(r), radii: SIMD4(repeating: radius * scaleFactor),
                                        fill: c.premul(), params: [0, KIND_RECT, 0, 1]))
    }

    mutating func solid(_ r: SIMD4<Float>, radius: Float, _ c: Color, _ build: (Prim) -> Prim) {
        rect(r, radius: radius, c)
        let p = Prim.fromRune(rect: pxRect(r), radii: SIMD4(repeating: radius * scaleFactor))
        prims.append(build(p.albedo(lin(c))))
    }

    mutating func shadow(_ r: SIMD4<Float>, radius: Float, sigma: Float, _ c: Color) {
        instances.append(RenderInstance(rect: pxRect(r), radii: SIMD4(repeating: radius * scaleFactor),
                                        fill: c.premul(), params: [0, KIND_SHADOW, sigma * scaleFactor, 1]))
    }

    mutating func pool(cx: Float, cy: Float, rx: Float, ry: Float, _ c: Color) {
        let r = pxRect([cx - rx, cy - ry, 2 * rx, 2 * ry])
        let uv = pxRect([rx, ry, rx, ry])
        func alpha(_ t: Float) -> Float {
            let v = max(1 - t * t, 0)
            return v * v * v
        }
        for i in 0..<16 {
            let a = Float(i) / 16
            let b = Float(i + 1) / 16
            instances.append(RenderInstance(rect: r, fill: c.premul(alpha(a)), border: c.premul(alpha(b)),
                                            params: [i > 0 ? a + 2 : a, KIND_RADIAL, 0, i < 15 ? b + 2 : b],
                                            uv: uv))
        }
    }

    mutating func backdrop() {
        pool(cx: wPt * 0.5, cy: hPt * 0.5, rx: wPt * 0.62, ry: hPt * 0.9, oklcha(0.2, 0.012, hue, 0.5))
    }
}

private enum Material {
    case metal(FxLayer)
    case glass(Glass, GlassLight, GlassSettings)
    case light(LightScene)

    var needsLighting: Bool {
        if case .light = self { return true }
        return false
    }
}

/// Paint the base in linear half floats and apply the material on the GPU.
/// Lighting includes its own output encoding. The other two scenes need
/// the final sRGB transfer and triangular dither from the resolve pass.
private final class SiteCompositor: Compositor {
    let gpu = DemoGPU()
    let material: Material
    var failure: (any Error)?

    init(_ material: Material) { self.material = material }
    func releaseGpu() { gpu.release() }

    func render(frame: CompositorFrame<Void>) {
        do {
            guard var source = frame.renderFrame else { throw DemoDrawError.missingTarget }
            source.srgbBlend = false
            let base = ScaledPaint(frame: source, scale: 1)
            try gpu.draw(frame, lighting: material.needsLighting ? .output : nil) { passes in
                try passes.paint(base, range: source.instances.indices, to: .scene, load: .clear([0, 0, 0, 1]))
                switch material {
                case .metal(let layer):
                    try passes.effects([layer], scale: scaleFactor, clip: NO_CLIP, hasSource: false,
                                       mask: false, blurBackdrop: false) { _ in }
                    try passes.combine(.resolve, .scene, .scene, to: .output, clip: NO_CLIP)
                case let .glass(slab, lamp, settings):
                    try passes.glass([slab], lights: [lamp], settings: settings, backdrop: .scene, to: .run)
                    try passes.combine(.resolve, .run, .run, to: .output, clip: NO_CLIP)
                case .light(let scene):
                    try passes.paint(base, range: 0..<0, to: .text, load: .clear(.zero))
                    try passes.light(scene, base: .scene, text: .text, to: .output)
                }
            }
        } catch {
            failure = error
        }
    }
}

private final class SiteCtx {
    private let renderer: OffscreenGPURenderer

    init() throws {
        #if canImport(Metal)
        guard MTLCreateSystemDefaultDevice() != nil else { throw RuneSiteScenesApp.CLIError.metalUnavailable }
        #endif
        renderer = try OffscreenGPURenderer()
    }

    private func draw(_ paint: SitePaint, _ material: Material, time: Float) throws -> Frame {
        let compositor = SiteCompositor(material)
        defer { compositor.releaseGpu() }
        let runtime = Runtime(state: (), viewport: Vec2(wPt, hPt), pixelScale: scaleFactor) { _, _ in el() }
        // The compositor writes encoded values to an unorm output.
        let frame = RenderFrame(width: pxW, height: pxH, srgbBlend: true, instances: paint.instances)
        let (pixels, _) = try renderer.renderOffscreen(frame, compositor: AnyCompositor(compositor),
                                                       runtime: runtime, at: Double(time), dt: 0)
        if let error = compositor.failure { throw error }
        return pixels
    }

    func renderMetal(t: Float) throws -> Frame {
        let cx = wPt * 0.5
        let cy = hPt * 0.5
        let r: Float = 92.0
        let box = SIMD4<Float>(cx - r, cy - r, 2.0 * r, 2.0 * r)
        var paint = SitePaint()
        paint.backdrop()
        paint.pool(cx: cx, cy: box.y + box.w + 6.0, rx: box.z * 0.62, ry: 26.0, oklcha(0.42, 0.09, hue, 0.22))
        paint.shadow(SIMD4<Float>(box.x + 8.0, box.y + 18.0, box.z - 16.0, box.w), radius: r, sigma: 22.0, oklcha(0.0, 0.0, 0.0, 0.85))

        var params = LiquidMetalParams.chrome()
        params.tint = rgb(0xe4e9f0)
        params.light = rgb(0xd8e6ff)
        params.flow = 0.12
        params.scale = 180.0
        params.speed = 0.2
        params.bevel = 18.0
        params.dome = 0.85
        params.angle = -0.5
        params.iridescence = 0.0
        params.contrast = 1.2
        params.anchor = .element

        let layer = FxLayer(fx: .fill(FillParams(.liquidMetal(params))),
                            shape: .circle(cx: cx, cy: cy, r: r), time: t)
        return try draw(paint, .metal(layer), time: t)
    }

    func renderGlass(t: Float) throws -> Frame {
        let cx = wPt * 0.5
        let cy = hPt * 0.5
        let orbs: [(Float, Float, Float, Color)] = [
            (cx - 48.0, cy - 50.0, 100.0, oklch(0.62, 0.16, hue)),
        ]
        var paint = SitePaint()
        paint.backdrop()
        for (ox, oy, rad, c) in orbs {
            let x = ox + sinf(t * 0.35 + ox) * 6.0
            let y = oy + cosf(t * 0.3 + oy) * 4.0
            paint.pool(cx: x, cy: y, rx: rad * 2.4, ry: rad * 2.4, Color(r: c.r, g: c.g, b: c.b, a: 0.3))
            paint.rect(SIMD4<Float>(x - rad, y - rad, 2.0 * rad, 2.0 * rad), radius: rad, c)
        }

        let k = scaleFactor
        let pane = SIMD4<Float>(cx - 70.0, cy - 110.0, 220.0, 220.0)
        let slab = Glass.rounded(pane.x * k, pane.y * k, pane.z * k, pane.w * k, radius: 50.0 * k)
            .thickness(40.0 * k)
            .bevel(34.0 * k)
            .dome(6.0 * k)
            .gap(16.0 * k)
            .ior(1.5)
            .dispersion(0.025)
            .frost(0.6)
            .tint(SIMD3<Float>(0.0005, 0.00035, 0.0002))
        let lamp = GlassLight(
            pos: SIMD4<Float>((pane.x + pane.z * 0.3) * k, (pane.y - 220.0) * k, 420.0 * k, 260.0 * k),
            color: SIMD4<Float>(0.9, 1.0, 1.15, 0.0)
        )
        let settings = GlassSettings(env: 0.45, shadow: 0.6, shadowOffset: SIMD2<Float>(0, 24.0 * k), shadowBlur: 36.0 * k, caustic: 0.5)
        return try draw(paint, .glass(slab, lamp, settings), time: t)
    }

    func renderLight(t: Float) throws -> Frame {
        let cx = wPt * 0.5
        let cy = hPt * 0.5
        var paint = SitePaint()
        paint.pool(cx: cx, cy: cy, rx: wPt * 0.46, ry: hPt * 0.8, oklch(0.15, 0.004, hue))
        let s: Float = 60.0
        let gap: Float = 16.0
        let k = scaleFactor
        for i in 0..<3 {
            for j in 0..<3 {
                let x = cx - 1.5 * s - gap + Float(j) * (s + gap)
                let y = cy - 1.5 * s - gap + Float(i) * (s + gap)
                let lit = i == 1 && j == 1
                let c = lit ? oklch(0.55, 0.15, hue) : oklch(0.4, 0.005, hue)
                paint.solid(SIMD4<Float>(x, y, s, s), radius: 16.0, c) { p in
                    let raised = p.raised(12.0 * k).bevel(width: 12.0 * k, height: 4.0 * k).gloss(0.8, roughness: 0.3)
                    return lit ? raised.emissive(SIMD3<Float>(0.006, 0.024, 0.08)) : raised
                }
            }
        }

        let a: Float = -2.25 + 0.12 * sinf(t * 0.5)
        let key = Light.point((cx + 150.0 * cosf(a)) * k, (cy + 130.0 * sinf(a)) * k, 200.0 * k)
            .color(lin(oklch(0.97, 0.012, hue)))
            .intensity(2.6)
            .radius(40.0 * k)
            .range(1000.0 * k)
            .specular(2.6)
        let fill = Light.point((cx + 420.0) * k, (cy - 300.0) * k, 420.0 * k)
            .color(lin(oklch(0.72, 0.12, hue)))
            .intensity(0.35)
            .radius(160.0 * k)
            .range(2400.0 * k)
            .specular(0.8)
        let settings = LightSettings(
            ambient: SIMD3<Float>(0.06, 0.06, 0.07),
            gi: GIParams(),
            backgroundGloss: 0.35,
            backgroundRoughness: 0.6,
            contactAO: 0.55,
            rim: 1.1,
            time: t
        )

        let scene = LightScene(prims: paint.prims, lights: [key, fill], settings: settings)
        return try draw(paint, .light(scene), time: t)
    }

    /// A Rune `Runtime` card rendered directly through `OffscreenGPURenderer.renderRuntimeToOffscreen`.
    func renderRuntime(t: Float) throws -> Frame {
        let swatch = Pixels()
        let sw: UInt32 = 128
        let sh: UInt32 = 128
        var rgba: [UInt8] = []
        rgba.reserveCapacity(Int(sw * sh * 4))
        for y in 0..<sh {
            for x in 0..<sw {
                let u = Float(x) / Float(sw - 1)
                let v = Float(y) / Float(sh - 1)
                rgba.append(UInt8(u * 64.0))
                rgba.append(UInt8((0.35 + 0.45 * v) * 255.0))
                rgba.append(255)
                rgba.append(255)
            }
        }
        swatch.set(width: sw, height: sh, rgba: rgba)

        func runtimeView(_ swatch: Pixels, _ cx: inout Cx<Pixels>) -> El<Pixels> {
            let bg = oklch(0.11, 0.006, hue)
            let card = oklch(0.18, 0.008, hue)
            let border = oklcha(0.75, 0.02, hue, 0.22)
            let accent = oklch(0.62, 0.16, hue)
            let fg = oklch(0.95, 0.004, hue)
            let muted = oklch(0.72, 0.01, hue)
            return col()
                .wFull()
                .hFull()
                .bg(bg)
                .center()
                .child(
                    row()
                        .w(420.0)
                        .p(24.0)
                        .gap(20.0)
                        .rounded(16.0)
                        .bg(card)
                        .border(1.0, border)
                        .child(el().size(64.0, 64.0).rounded(10.0).pixels(swatch))
                        .child(
                            col()
                                .gap(6.0)
                                .grow(1.0)
                                .child(
                                    row()
                                        .gap(8.0)
                                        .child(el().size(8.0, 8.0).rounded(4.0).bg(accent))
                                        .child(Rune.text("Offscreen Runtime").font(TextStyle(size: 16.0, weight: 600.0)).color(fg))
                                )
                                .child(
                                    Rune.text("Rendered via Renderer::render_runtime_to_offscreen")
                                        .font(TextStyle(size: 12.0, weight: 400.0))
                                        .color(muted)
                                )
                        )
                )
        }

        let rt = Runtime<Pixels>(
            state: swatch,
            viewport: Vec2(wPt, hPt),
            pixelScale: scaleFactor,
            systemDark: true,
            view: runtimeView
        )
        return try renderer.renderRuntimeToOffscreen(rt, at: Double(t))
    }

    func render(name: String, t: Float) throws -> Frame {
        switch name {
        case "metal": return try renderMetal(t: t)
        case "glass": return try renderGlass(t: t)
        case "light": return try renderLight(t: t)
        case "runtime": return try renderRuntime(t: t)
        default: throw RuneSiteScenesApp.CLIError.unknownScene(name)
        }
    }
}

@main
public enum RuneSiteScenesApp {
    public enum CLIError: Error, CustomStringConvertible {
        case metalUnavailable
        case unknownScene(String)

        public var description: String {
            switch self {
            case .metalUnavailable:
                return "error: Metal unavailable for site-scenes"
            case .unknownScene(let name):
                return "error: unknown scene \(name); scenes: \(sceneNames.joined(separator: ", ")), runtime"
            }
        }
    }

    public static let availableScenes = sceneNames
    public static let allSupportedScenes = sceneNames + ["runtime"]

    @discardableResult
    public static func runCLI(arguments args: [String] = Array(CommandLine.arguments.dropFirst())) throws -> [URL] {
        if args.contains("--list-scenes") {
            for name in sceneNames {
                print(name)
            }
            return []
        }

        func argValue(_ key: String) -> String? {
            guard let idx = args.firstIndex(of: key), idx + 1 < args.count else { return nil }
            return args[idx + 1]
        }

        let t: Float = argValue("--t").flatMap(Float.init) ?? 1.2
        let snapPath = argValue("--snap")
        let snapScene = argValue("--scene") ?? "metal"
        let outDir = URL(fileURLWithPath: argValue("--out") ?? "target/site-scenes", isDirectory: true)
        let only = argValue("--only")

        let ctx = try SiteCtx()

        if let snapPath {
            guard allSupportedScenes.contains(snapScene) else {
                throw CLIError.unknownScene(snapScene)
            }
            let frame = try ctx.render(name: snapScene, t: t)
            let url = URL(fileURLWithPath: snapPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try frame.writePNG(to: url)
            return [url]
        }

        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let targets: [String]
        if let only {
            guard allSupportedScenes.contains(only) else {
                throw CLIError.unknownScene(only)
            }
            targets = [only]
        } else {
            targets = sceneNames
        }
        var written: [URL] = []
        for name in targets {
            let frame = try ctx.render(name: name, t: t)
            let dest = outDir.appendingPathComponent("\(name).png")
            try frame.writePNG(to: dest)
            RuneStandardIO.error("wrote \(name).png\n")
            written.append(dest)
        }
        return written
    }

    public static func main() throws {
        do {
            _ = try runCLI()
        } catch let err as CLIError {
            RuneStandardIO.error("\(err.description)\n")
            Foundation.exit(1)
        }
    }
}
