// crates/rune/examples/gradient_triangle_parity/fixtures.rs
import Foundation
import Rune
import RuneMotion

struct Fixture {
    struct Item {
        let origin: Vec2
        let size: Vec2
        let shape: Shape

        init(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ shape: Shape) {
            origin = Vec2(x, y)
            size = Vec2(w, h)
            self.shape = shape
        }
    }

    struct Clip {
        let origin: Vec2
        let size: Vec2
        let fade: Float
        let radius: Float
    }

    let name: String
    let description: String
    let viewport: Vec2
    let background: Color
    let items: [Item]
    var scale: Float = 1
    var snap = true
    var clip: Clip?
    var continuousControl = false
    var multiFormat = true

    static func view(_ fixture: Fixture, _ cx: inout Cx<Fixture>) -> El<Fixture> {
        let offset = fixture.clip?.origin ?? .zero
        let children = fixture.items.enumerated().map { i, item -> El<Fixture> in
            let node: El<Fixture> = canvas(item.shape).key("grad-\(i)")
                .absolute(x: item.origin.x - offset.x, y: item.origin.y - offset.y)
                .size(item.size.x, item.size.y)
            return fixture.snap ? node : node.pixelSnap(false)
        }
        let root: El<Fixture> = el().wFull().hFull().bg(fixture.background)
        guard let clip = fixture.clip else { return root.children(children) }
        let box: El<Fixture> = el().key("clip-box").absolute(x: clip.origin.x, y: clip.origin.y)
            .size(clip.size.x, clip.size.y).clipSoft(clip.fade).clipRounded(clip.radius).children(children)
        return root.child(fixture.snap ? box : box.pixelSnap(false))
    }

    private static func chart(_ w: Float, _ h: Float, samples: Int, seed: Int, accent: Color) -> Shape {
        let top: Float = 1.75
        let bottom = max(h - 1.75, top + 1)
        let a = Float(seed) * 0.73 + 0.4
        let b = Float(seed) * 1.37 + 1.1
        let base = 0.25 + Float(seed % 7) * 0.08
        let amplitude = 0.22 + Float(seed % 5) * 0.06
        var points: [Vec2] = []
        for i in 0..<samples {
            let u = Float(i) / Float(samples - 1)
            let wave = sin(u * 5.2 + a) * 0.55 + cos(u * 13.7 + b) * 0.30 + sin(u * 29 + a * 2.1) * 0.15
            let spike: Float = (i + seed * 7) % 23 == 11 ? 0.28 : 0
            let norm = max(0.05, min(0.96, base + wave * amplitude + spike))
            points.append(Vec2(u * w, bottom - norm * (bottom - top)))
        }
        points += [Vec2(w, bottom), Vec2(0, bottom)]
        return Shape().fillGradient(points, gradient: .linear([0, top], [0, bottom],
            [(0, accent.alpha(0.32)), (1, accent.alpha(0.01))]))
    }

    static func all() -> [Fixture] {
        let charts = (0..<65).map { i -> Item in
            let hues: [Float] = [245, 155, 45, 310]
            return Item(Float(8 + i % 5 * 144), Float(8 + i / 5 * 28), 136, 24,
                        chart(136, 24, samples: 60, seed: i + 1, accent: oklch(0.68, 0.16, hues[i % 4])))
        }
        let mono: [(Float, Color)] = [(0, .black), (1, .white)]
        let ramp = Shape().fillGradient([[0, 0], [8, 0], [8, 8], [0, 8]],
                                        gradient: .linear([0, 0], [8, 0], mono))
        let fan = Shape().fillGradient([[2, 2.125], [10, 2.125], [10, 10.125], [2, 10.125]],
                                       gradient: .linear([2, 2.125], [2, 10.125], mono))
        let large = Shape().fillGradient([[0, 0], [128, 0], [128, 128], [0, 128]],
            gradient: .linear([0, -16_777_200], [0, 16_777_232], mono))
        let rotated = Shape().fillGradient([[10, 8], [94, 12], [104, 62], [58, 48], [14, 70]],
            gradient: .linear([10, 8], [104, 70], [
                (0, Color(r: 0.92, g: 0.28, b: 0.2, a: 0.85)), (1, Color(r: 0.18, g: 0.56, b: 0.96, a: 0.45))
            ])).rotated(0.37, pivot: [56, 40])
        let slivers = Shape().fillGradient([[20.5, 10.499], [30.5, 20.499], [10.5, 20.499]],
            gradient: .linear([20.5, 10.501], [20.5, 22.501], [
                (0, Color(r: 0.95, g: 0.20, b: 0.15)), (1, Color(r: 0.15, g: 0.85, b: 0.45))
            ])).fillGradient([[44.2, 6.1], [76.8, 6.25], [60.4, 24.7], [44.22, 6.14]],
                gradient: .linear([44, 6], [77, 25], [
                    (0, Color(r: 0.96, g: 0.78, b: 0.14, a: 0.9)), (1, Color(r: 0.24, g: 0.36, b: 0.92, a: 0.25))
                ]))
        let clipped = Shape().fillGradient([[2, 2], [48, 20], [88, 2], [88, 66], [48, 46], [2, 66]],
            gradient: .linear([48, 66], [48, 2], [
                (0, Color(r: 0.14, g: 0.8, b: 0.62, a: 0.78)), (1, Color(r: 0.86, g: 0.28, b: 0.74, a: 0.34))
            ])).fillGradient([[100, 12], [132, 12], [132, 44], [100, 44]],
                gradient: .linearAngle(-Float.pi * 0.5, [
                    (0, Color(r: 0.94, g: 0.55, b: 0.12, a: 0.88)), (1, Color(r: 0.22, g: 0.42, b: 0.94, a: 0.42))
                ]))
        return [
            Fixture(name: "sparkline_row_24pt", description: "Busybody 136x24 row chart, 60 samples",
                    viewport: Vec2(160, 48), background: oklch(0.14, 0.01, 260),
                    items: [Item(12, 12, 136, 24, chart(136, 24, samples: 60, seed: 3, accent: oklch(0.68, 0.16, 245)))]),
            Fixture(name: "busybody_65_row_charts", description: "65 Busybody row charts, 3,900 samples",
                    viewport: Vec2(736, 380), background: oklch(0.14, 0.01, 260), items: charts, multiFormat: false),
            Fixture(name: "sparkline_hero_140pt", description: "Busybody 480x140 hero chart, 140 samples",
                    viewport: Vec2(512, 168), background: oklch(0.13, 0.01, 260),
                    items: [Item(16, 14, 480, 140, chart(480, 140, samples: 140, seed: 17, accent: oklch(0.70, 0.18, 160)))]),
            Fixture(name: "ramp_8px_bw", description: "8 px black-to-white quantization control",
                    viewport: Vec2(16, 16), background: Color(r: 0.2, g: 0.1, b: 0.3),
                    items: [Item(4, 4, 8, 8, ramp)], continuousControl: true),
            Fixture(name: "aa_subfan_fractional_8x8", description: "Fractional 8x8 antialiasing counterexample",
                    viewport: Vec2(16, 16), background: .black, items: [Item(0, 0, 16, 16, fan)], snap: false),
            Fixture(name: "ulp_large_axis_128x128", description: "Single-precision cut at a large axis distance",
                    viewport: Vec2(128, 128), background: .black, items: [Item(0, 0, 128, 128, large)], snap: false),
            Fixture(name: "rotated_fractional_125x", description: "Rotated unsnapped concave polygon at 1.25x",
                    viewport: Vec2(144, 108), background: oklch(0.16, 0.01, 250), items: [Item(11.35, 9.65, 120, 88, rotated)],
                    scale: 1.25, snap: false),
            Fixture(name: "slivers_and_before_stop_tip", description: "Unsnapped sliver and tip before the first stop",
                    viewport: Vec2(96, 40), background: Color(r: 0.08, g: 0.09, b: 0.12),
                    items: [Item(0, 0, 96, 40, slivers)], snap: false, multiFormat: false),
            Fixture(name: "hard_soft_edges_and_clip", description: "Reversed axes, shared diagonal and rounded soft clip",
                    viewport: Vec2(160, 84), background: oklch(0.15, 0.01, 260), items: [Item(10, 8, 140, 68, clipped)],
                    clip: Clip(origin: Vec2(10, 8), size: Vec2(140, 68), fade: 6, radius: 10))
        ]
    }
}
