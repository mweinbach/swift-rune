import Foundation
import Rune

/// Port of `examples/shapes`: vector shapes, compound fills with holes under `FillRule`,
/// SVG 2 path data (`Path.fromSvg`, `Shape.fillSvg`, `fillSvgWith`, `strokeSvg`),
/// multi-hole circular cutouts (`El.cutoutCircles`), nearest-neighbour pixel-art scaling
/// (`El.imageFilter`, `ImageFilter.nearest`), runtime alpha-tinted symbolic icons (`El.pixelsTint`),
/// and wrapped/tiled images (`El.pixelsWrap`, `El.pixelsTile`, `PixelsWrap`).
public struct ShapesState: Sendable {
    public var t: Float = 0.0
    public var fixedSceneT: Bool = false
    public var sprite: Pixels
    public var symbolic: Pixels
    public var motif: Pixels

    public init(
        t: Float = 0.0,
        fixedSceneT: Bool = false,
        sprite: Pixels = shapesPixelSprite(),
        symbolic: Pixels = shapesSymbolicIcon(),
        motif: Pixels = shapesWrapMotif()
    ) {
        self.t = t
        self.fixedSceneT = fixedSceneT
        self.sprite = sprite
        self.symbolic = symbolic
        self.motif = motif
    }
}

private let ink = Color(r: 0.92, g: 0.93, b: 0.95, a: 1.0)
private let accent = Color(r: 0.35, g: 0.55, b: 1.0, a: 1.0)
private let soft = Color(r: 0.35, g: 0.55, b: 1.0, a: 0.35)
private let warm = Color(r: 1.0, g: 0.55, b: 0.3, a: 1.0)
private let stripe = Color(r: 0.25, g: 0.78, b: 0.58, a: 0.85)
private let bg = Color(r: 0.06, g: 0.065, b: 0.08, a: 1.0)
private let cardBg = Color(r: 0.1, g: 0.11, b: 0.13, a: 1.0)

private func level(_ t: Float, _ i: Int) -> Float {
    let x = Float(i) * 0.09 + t * 2.0
    return min(1.0, abs(sinf(x) * 0.6 + sinf(x * 2.7) * 0.3 + cosf(x * 7.1) * 0.1))
}

private func waveformEl(_ t: Float, w: Float, h: Float) -> El<ShapesState> {
    let n = 160
    let mid = h * 0.5
    var topPts: [Vec2] = []
    topPts.reserveCapacity(n)
    for i in 0..<n {
        let px = Float(i) * w / Float(n - 1)
        let py = mid - level(t, i) * (mid - 2.0) - 0.5
        topPts.append(Vec2(px, py))
    }

    let envelope = topPts + topPts.reversed().map { Vec2($0.x, 2 * mid - $0.y) }
    let line: [Vec2] = (0..<n).map { i in
        Vec2(Float(i) * w / Float(n - 1), mid + sinf(Float(i) * 0.21 + t * 3) * mid * 0.8)
    }
    let waveform = Shape()
        .fill(envelope, color: soft)
        .stroke(line, width: 1.5, color: accent)
        .line([0, mid], [w, mid], width: 0.5, cap: .butt, color: ink)
        .viewBox(w, h)
    return canvas(waveform)
}

private func metersEl(_ t: Float) -> El<ShapesState> {
    var meters = Shape()
    for i in 0..<24 {
        let x = 4.0 + Float(i) * 10.0
        let v = level(t, i * 7) * 56.0 + 4.0
        meters = meters.line([x, 64], [x, 64 - v], width: 6, cap: .round, color: v > 48 ? warm : accent)
    }
    return canvas(meters).key("meters").size(244, 68)
}

private func curvesEl() -> El<ShapesState> {
    let wave = Path()
        .moveTo([4, 50])
        .cubicTo([40, -20], [80, 120], [116, 50])
        .quadTo([150, 0], [186, 50])
    let blob = Path()
        .moveTo([210, 30])
        .cubicTo([230, 0], [270, 0], [280, 30])
        .lineTo([260, 80])
        .lineTo([220, 80])
        .close()

    let star: [Vec2] = (0..<10).map { i in
        let a = Float(i) * .pi / 5 - .pi * 0.5
        let radius: Float = i.isMultiple(of: 2) ? 40 : 16
        return Vec2(340 + cosf(a) * radius, 46 + sinf(a) * radius)
    }
    let curves = Shape()
        .strokePath(wave, width: 3, cap: .round, color: warm)
        .fillPath(blob, color: accent)
        .strokePath(blob, width: 1, cap: .round, color: ink)
        .fill(star, color: ink)
        .line([400, 10], [460, 86], width: 0.5, cap: .butt, color: ink)
        .line([410, 10], [470, 86], width: 1, cap: .butt, color: ink)
        .line([420, 10], [480, 86], width: 2, cap: .butt, color: ink)
    return canvas(curves).size(490, 96)
}

/// Appends a circle polygon (`reverse = false` traces clockwise in y-down space).
private func pushCircle(_ path: Path, cx: Float, cy: Float, r: Float, steps: Int, reverse: Bool) -> Path {
    var p = path
    let tau = Float.pi * 2.0
    for i in 0..<steps {
        let k = reverse ? (steps - i) : i
        let a = Float(k % steps) * tau / Float(steps)
        let pt: [Float] = [cx + cosf(a) * r, cy + sinf(a) * r]
        p = (i == 0) ? p.moveTo(pt) : p.lineTo(pt)
    }
    return p.close()
}

/// A self-crossing 5-pointed star (pentagram).
private func pentagram(cx: Float, cy: Float, r: Float) -> Path {
    let order = [0, 2, 4, 1, 3]
    let tau = Float.pi * 2.0
    var p = Path()
    for (i, k) in order.enumerated() {
        let a = Float(k) * tau / 5.0 - Float.pi * 0.5
        let pt: [Float] = [cx + cosf(a) * r, cy + sinf(a) * r]
        p = (i == 0) ? p.moveTo(pt) : p.lineTo(pt)
    }
    return p.close()
}

/// Ring with a transparent hole, same-winding concentric frame under both rules, and a
/// self-crossing pentagram rendered under `FillRule.nonZero` and `FillRule.evenOdd` over a
/// backdrop bar so transparent holes show through.
public func shapesCompoundFills() -> Shape {
    let ring = pushCircle(
        pushCircle(Path(), cx: 56.0, cy: 52.0, r: 44.0, steps: 48, reverse: false),
        cx: 56.0, cy: 52.0, r: 22.0, steps: 36, reverse: true
    )
    func sameWinding(_ x: Float) -> Path {
        Path()
            .moveTo([x, 10.0]).lineTo([x + 84.0, 10.0]).lineTo([x + 84.0, 94.0]).lineTo([x, 94.0]).close()
            .moveTo([x + 22.0, 32.0]).lineTo([x + 62.0, 32.0]).lineTo([x + 62.0, 72.0]).lineTo([x + 22.0, 72.0]).close()
    }
    let starNZ = pentagram(cx: 480.0, cy: 54.0, r: 44.0)
    let starEO = pentagram(cx: 610.0, cy: 54.0, r: 44.0)
    let translucentAccent = Color(r: accent.r, g: accent.g, b: accent.b, a: 0.65)
    let translucentWarm = Color(r: warm.r, g: warm.g, b: warm.b, a: 0.72)

    return Shape()
        .fill([Vec2(4.0, 44.0), Vec2(676.0, 44.0), Vec2(676.0, 60.0), Vec2(4.0, 60.0)], color: stripe)
        .fillPath(ring, color: translucentAccent)
        .fillPathWith(sameWinding(148.0), rule: .nonZero, color: translucentAccent)
        .fillPathWith(sameWinding(276.0), rule: .evenOdd, color: translucentAccent)
        .fillPathWith(starNZ, rule: .nonZero, color: translucentWarm)
        .fillPathWith(starEO, rule: .evenOdd, color: translucentWarm)
}

/// SVG 2 path data showcase (`Shape.fillSvg`, `fillSvgWith`, `strokeSvg`, `Path.fromSvg`).
public func shapesSvgPaths() -> Shape {
    let heart = "M 54 78 C 54 78 14 54 14 30 C 14 14 26 6 38 6 C 46 6 51 11 54 18 C 57 11 62 6 70 6 C 82 6 94 14 94 30 C 94 54 54 78 54 78 Z"
    let arcDonut = "M 224 44 A 36 36 0 1 0 152 44 A 36 36 0 1 0 224 44 Z M 206 44 A 18 18 0 1 0 170 44 A 18 18 0 1 0 206 44 Z"
    let arcWave = "M 272 56 A 26 26 0 0 1 324 56 Q 350 12 376 56 T 428 56"
    let crescent = Path.fromSvg("M 512 12 A 34 34 0 1 0 512 76 A 24 24 0 1 1 512 12 Z")
    let badge = "M 576 14 H 644 A 12 12 0 0 1 656 26 V 62 A 12 12 0 0 1 644 74 H 576 A 12 12 0 0 1 564 62 V 26 A 12 12 0 0 1 576 14 Z M 594 44 L 606 56 L 628 32"

    return Shape()
        .fill([Vec2(136.0, 38.0), Vec2(240.0, 38.0), Vec2(240.0, 50.0), Vec2(136.0, 50.0)], color: stripe)
        .fillSvg(heart, color: warm)
        .fillSvgWith(arcDonut, rule: .evenOdd, color: Color(r: accent.r, g: accent.g, b: accent.b, a: 0.72))
        .strokeSvg(arcWave, width: 3.0, cap: .round, color: accent)
        .fillPath(crescent, color: Color(r: warm.r, g: warm.g, b: warm.b, a: 0.85))
        .strokePath(crescent, width: 1.5, cap: .round, color: ink)
        .strokeSvg(badge, width: 2.5, cap: .round, color: ink)
}

/// Ticket card with two edge notches and a strip with four punched holes (`El.cutoutCircles`).
private func cutoutCardsEl() -> El<ShapesState> {
    let ticket: El<ShapesState> = col()
        .key("ticket")
        .size(220.0, 88.0)
        .rounded(12.0)
        .clipRounded(12.0)
        .bg(accent)
        .center()
        .cutoutCircles([
            (center: Vec2(0.0, 44.0), inner: 9.0, outer: 10.0),
            (center: Vec2(220.0, 44.0), inner: 9.0, outer: 10.0),
        ])
        .child(text("Ticket notches (2 holes)").color(ink))
    let punched: El<ShapesState> = col()
        .key("punched")
        .size(220.0, 88.0)
        .rounded(12.0)
        .clipRounded(12.0)
        .bg(warm)
        .cutoutCircles((0..<4).map { i in
            (center: Vec2(35.0 + Float(i) * 50.0, 44.0), inner: 9.0, outer: 10.0)
        })
    return el()
        .key("cutouts")
        .size(464.0, 88.0)
        .child(el().absolute(x: 0.0, y: 34.0).size(464.0, 20.0).bg(stripe))
        .child(row().gap(24.0).child(ticket).child(punched))
}

/// A 4x4 pixel-art sprite for comparing `ImageFilter.linear` and `ImageFilter.nearest`.
public func shapesPixelSprite() -> Pixels {
    let palette: [[UInt8]] = [
        [20, 24, 34, 255],
        [90, 140, 255, 255],
        [255, 140, 76, 255],
        [240, 244, 248, 255],
    ]
    let grid: [[Int]] = [
        [0, 1, 1, 0],
        [1, 3, 2, 1],
        [1, 2, 3, 1],
        [0, 1, 1, 0],
    ]
    var rgba: [UInt8] = []
    rgba.reserveCapacity(4 * 4 * 4)
    for row in grid {
        for idx in row {
            rgba.append(contentsOf: palette[idx])
        }
    }
    let px = Pixels()
    px.set(width: 4, height: 4, rgba: rgba)
    return px
}

/// An 8x8 symbolic folder-style alpha mask painted in `#2e3436` for `El.pixelsTint`.
public func shapesSymbolicIcon() -> Pixels {
    let mask = [
        "........",
        ".###....",
        ".######.",
        ".######.",
        ".##++##.",
        ".######.",
        ".######.",
        "........",
    ]
    var rgba: [UInt8] = []
    rgba.reserveCapacity(8 * 8 * 4)
    for line in mask {
        for ch in line.utf8 {
            let a: UInt8 = switch ch {
            case UInt8(ascii: "#"): 255
            case UInt8(ascii: "+"): 140
            default: 0
            }
            rgba.append(contentsOf: [0x2e, 0x34, 0x36, a])
        }
    }
    let px = Pixels()
    px.set(width: 8, height: 8, rgba: rgba)
    return px
}

/// An asymmetric 8x8 directional motif for `PixelsWrap.repeat`, `.mirror`, and `.extend`.
public func shapesWrapMotif() -> Pixels {
    let palette: [[UInt8]] = [
        [24, 28, 38, 255],
        [72, 132, 245, 255],
        [255, 148, 72, 255],
        [232, 238, 246, 255],
        [72, 198, 146, 255],
    ]
    let grid: [[Int]] = [
        [2, 2, 2, 0, 0, 0, 0, 4],
        [2, 3, 0, 0, 0, 1, 1, 0],
        [2, 0, 0, 0, 1, 3, 1, 0],
        [0, 0, 0, 1, 3, 1, 0, 0],
        [0, 0, 1, 3, 1, 0, 0, 0],
        [0, 1, 3, 1, 0, 0, 0, 0],
        [0, 1, 1, 0, 0, 0, 4, 4],
        [0, 0, 0, 0, 0, 4, 4, 4],
    ]
    var rgba: [UInt8] = []
    rgba.reserveCapacity(8 * 8 * 4)
    for row in grid {
        for idx in row {
            rgba.append(contentsOf: palette[idx])
        }
    }
    let px = Pixels()
    px.set(width: 8, height: 8, rgba: rgba)
    return px
}

private func pixelSamplingAndTintEl(sprite: Pixels, symbolic: Pixels) -> El<ShapesState> {
    func tile(_ title: String, _ preview: El<ShapesState>) -> El<ShapesState> {
        col()
            .gap(6.0)
            .child(
                el()
                    .size(64.0, 64.0)
                    .rounded(8.0)
                    .bg(Color(r: 0.12, g: 0.13, b: 0.16, a: 1.0))
                    .center()
                    .child(preview)
            )
            .child(text(title).color(ink))
    }
    return row()
        .key("sampling-and-tint")
        .gap(20.0)
        .child(tile(
            "Linear (default)",
            el().size(64.0, 64.0).rounded(8.0).pixels(sprite)
        ))
        .child(tile(
            "Nearest (4x4)",
            el().size(64.0, 64.0).rounded(8.0).pixels(sprite).imageFilter(.nearest)
        ))
        .child(tile(
            "Raw #2e3436",
            el().size(48.0, 48.0).pixelsFit(symbolic, .fit).imageFilter(.nearest)
        ))
        .child(tile(
            "Tint: INK",
            el().size(48.0, 48.0).pixelsFit(symbolic, .fit).imageFilter(.nearest).pixelsTint(ink)
        ))
        .child(tile(
            "Tint: ACCENT",
            el().size(48.0, 48.0).pixelsFit(symbolic, .fit).imageFilter(.nearest).pixelsTint(accent)
        ))
        .child(tile(
            "Tint: 0.6 white",
            el().size(48.0, 48.0).pixelsFit(symbolic, .fit).imageFilter(.nearest).pixelsTint(Color.white.alpha(0.6))
        ))
}

private func pixelWrapAndTileEl(motif: Pixels, symbolic: Pixels) -> El<ShapesState> {
    func swatch(_ title: String, _ boxEl: El<ShapesState>) -> El<ShapesState> {
        col()
            .gap(6.0)
            .child(boxEl)
            .child(text(title).color(ink))
    }
    let placed: [Float] = [36.0, 14.0, 40.0, 40.0]
    return row()
        .key("wrap-and-tile")
        .gap(16.0)
        .child(swatch(
            "pixels_tile (24x24)",
            el()
                .size(132.0, 68.0)
                .rounded(8.0)
                .pixelsTile(motif, tile: [24.0, 24.0])
                .imageFilter(.nearest)
        ))
        .child(swatch(
            "Wrap::Repeat",
            el()
                .size(132.0, 68.0)
                .rounded(8.0)
                .pixelsWrap(motif, rect: placed, .repeat)
                .imageFilter(.nearest)
        ))
        .child(swatch(
            "Wrap::Mirror",
            el()
                .size(132.0, 68.0)
                .rounded(8.0)
                .pixelsWrap(motif, rect: placed, .mirror)
                .imageFilter(.nearest)
        ))
        .child(swatch(
            "Wrap::Extend",
            el()
                .size(132.0, 68.0)
                .rounded(8.0)
                .pixelsWrap(motif, rect: placed, .extend)
                .imageFilter(.nearest)
        ))
        .child(swatch(
            "Tile + tint",
            el()
                .size(132.0, 68.0)
                .rounded(8.0)
                .bg(Color(r: 0.12, g: 0.13, b: 0.16, a: 1.0))
                .pixelsTile(symbolic, tile: [22.0, 22.0])
                .pixelsTint(accent.alpha(0.35))
                .imageFilter(.nearest)
        ))
}

public func shapesView(_ s: ShapesState, _ cx: inout Cx<ShapesState>) -> El<ShapesState> {
    col()
        .key("root")
        .sizeFull()
        .p(24)
        .gap(16)
        .bg(bg)
        .child(text("Waveform: filled envelope, polyline, hairline").color(ink))
        .child(
            waveformEl(s.t, w: 260, h: 96)
                .key("wave")
                .size(520, 96)
                .bg(cardBg)
                .rounded(8)
        )
        .child(
            row()
                .gap(24)
                .child(
                    col()
                        .gap(8)
                        .child(text("Meters").color(ink))
                        .child(metersEl(s.t))
                )
                .child(
                    col()
                        .gap(8)
                        .child(text("Paths, a concave fill, line widths").color(ink))
                        .child(memo("curves", 0) { curvesEl().key("curves") })
                )
        )
        .child(
            col()
                .gap(8)
                .child(text("Compound fills: ring with hole, same-winding NonZero vs EvenOdd, crossing star NonZero vs EvenOdd").color(ink))
                .child(memo("compound", 0) { canvas(shapesCompoundFills()).key("compound").size(680.0, 104.0) })
        )
        .child(
            col()
                .gap(8)
                .child(text("SVG 2 path data: fill_svg, fill_svg_with (EvenOdd arc ring), stroke_svg, Path::from_svg").color(ink))
                .child(memo("svg_paths", 0) { canvas(shapesSvgPaths()).key("svg_paths").size(680.0, 88.0) })
        )
        .child(
            col()
                .gap(8)
                .child(text("Circular cutouts (El::cutout_circles): ticket notches and four punched holes").color(ink))
                .child(memo("cutouts", 0) { cutoutCardsEl() })
        )
        .child(
            col()
                .gap(8)
                .child(text("Image sampling & alpha tint: ImageFilter::Linear vs Nearest (4x4 sprite) and El::pixels_tint on a #2e3436 symbolic mask").color(ink))
                .child(pixelSamplingAndTintEl(sprite: s.sprite, symbolic: s.symbolic))
        )
        .child(
            col()
                .gap(8)
                .child(text("Image tiling & wrapping (El::pixels_tile, El::pixels_wrap): Repeat, Mirror, Extend, and tinted tiled motif").color(ink))
                .child(pixelWrapAndTileEl(motif: s.motif, symbolic: s.symbolic))
        )
}

@main
public enum RuneShapesApp {
    public static func makeSpec() -> AppSpec<ShapesState> {
        AppSpec<ShapesState>(
            title: "Shapes",
            size: Vec2(820, 1010),
            state: ShapesState(),
            poll: { state, t, _ in
                guard !state.fixedSceneT else { return false }
                state.t = Float(t)
                return true
            },
            onKey: { state, event, _ in
                if event.key == .space {
                    state.t += 0.35
                    return true
                }
                return false
            },
            view: shapesView
        )
        .scene("t15") {
            $0.fixedSceneT = true
            $0.t = 1.5
        }
    }

    public static func main() throws {
        try RuneApp.run(makeSpec())
    }
}
