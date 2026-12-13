import Foundation
import Testing

@testable import Rune

// These hashes come from Rune Rust eb55b61a1's Runtime::frame for the scenes
// below. The fixture is specific to glibc's single-precision trig functions.
// ShapeFillParityTests and ShapeGradientParityTests compare native values
// without relying on one platform's implementation of sinf and cosf.
#if os(Linux) && arch(x86_64) && canImport(Glibc)
    @Suite("Shape instance bytes against Rune Rust")
    struct ShapeInstanceOracleTests {
        private static let red = Color(r: 1, g: 0, b: 0, a: 1)
        private static let blue = Color(r: 0, g: 0, b: 1, a: 1)
        private static let white = Color.white

        private static func leaf(_ name: String) -> El<String> {
            func view() -> El<String> { el().absolute(x: 30, y: 50).size(80, 40).rotate(0.7) }
            func paint(_ shape: Shape) -> El<String> { canvas(shape).absolute(x: 30, y: 50).size(80, 40) }
            let poly = [Vec2(0, 0), Vec2(80, 0), Vec2(80, 30), Vec2(55, 15), Vec2(25, 40), Vec2(0, 40)]
            let path = "M0 0 H80 V40 H0 Z M10 10 H40 V30 H10 Z"
            let grad = ShapeGradient.linear(Vec2(0, 0), Vec2(80, 40), [(0, red), (1, blue)])
            switch name {
            case "pill": return view().radius(20).bg(white)
            case "sharp": return view().bg(white)
            case "round": return view().radius(8).bg(white)
            case "mixed": return view().corners(20, 0, 12, 0).bg(white)
            case "ring": return view().radius(10).bg(white).border(6, red)
            case "ringOnly": return view().radius(8).border(4, red)
            case "overlap": return view().radius(8).bg(white).border(4, red).opacity(0.5)
            case "solid": return paint(Shape().fill(poly, color: red))
            case "crisp": return paint(Shape().fillCrisp(poly, color: red))
            case "turn": return paint(Shape().fill(poly, color: red)).rotate(0.7)
            case "compoundSolid": return paint(Shape().fillSvgWith(path, rule: .evenOdd, color: red))
            case "linear": return paint(Shape().fillGradient(poly, gradient: .vertical(red, blue)))
            case "linearHull": return paint(Shape().fillGradient(poly, gradient: grad))
            case "alpha":
                return paint(Shape().fillGradient(poly, gradient: .vertical(red.alpha(0.32), red.alpha(0.01))))
            case "compound": return paint(Shape().fillSvgGradientWith(path, rule: .evenOdd, gradient: grad))
            case "radial":
                return paint(
                    Shape().fillGradient(poly, gradient: .radial(Vec2(40, 20), radius: 30, [(0, red), (1, blue)])))
            case "ellipse":
                return paint(
                    Shape().fillGradient(
                        poly,
                        gradient: ShapeGradient.radial(Vec2(40, 20), radii: Vec2(18, 12), [(0, red), (1, blue)])
                            .rotated(0.5, pivot: Vec2(40, 20))))
            case "cuts":
                return paint(
                    Shape().fillGradient(
                        poly,
                        gradient: .linear(Vec2(0, 0), Vec2(80, 40), [(0, red), (0.5, red), (0.5, blue), (1, blue)]))
                )
            case "threeStops":
                return paint(
                    Shape().fillGradient(poly, gradient: .linearAngle(0.65, [(0, red), (0.5, white), (1, blue)])))
            case "turnedGradient": return paint(Shape().fillGradient(poly, gradient: grad)).rotate(0.7)
            default: preconditionFailure("Missing shape fixture")
            }
        }

        @Test("Every draw lane matches, including fade, clip and packed edge masks")
        func instanceBytes() {
            let cases: [(String, Int, UInt64)] = [
                ("pill", 1, 0xc992_319c_d6ca_d9af),
                ("sharp", 1, 0xd1ed_f7ca_1109_1eb0),
                ("round", 26, 0x909b_73e5_ba16_f10a),
                ("mixed", 18, 0x407f_1446_7589_9c89),
                ("ring", 78, 0xe566_6c61_6873_3f42),
                ("ringOnly", 48, 0x44d6_f985_ee9f_cb8b),
                ("overlap", 72, 0x94be_0ee1_b6f4_deee),
                ("solid", 4, 0x02b8_fb6a_fa30_e619),
                ("crisp", 4, 0xbfd5_ad9e_c52c_4b99),
                ("turn", 4, 0xb062_2802_dbc4_2a25),
                ("compoundSolid", 8, 0xd93f_6afc_058d_3728),
                ("linear", 140, 0x8713_38d7_21c6_ef86),
                ("linearHull", 190, 0x39fe_2a75_b0ed_5873),
                ("alpha", 140, 0xf3e8_b6d0_e91c_f6ee),
                ("compound", 330, 0x06b0_61b6_aaf4_66b8),
                ("radial", 351, 0xb26f_1f40_ad5d_9f9e),
                ("ellipse", 242, 0xe25a_3509_5d07_2381),
                ("cuts", 10, 0xc578_6443_7e8b_67ef),
                ("threeStops", 250, 0x4082_c95c_de47_a5f6),
                ("turnedGradient", 190, 0xd6e0_5f87_2fc4_6099),

            ]
            #expect(MemoryLayout<RenderInstance>.stride == 128)
            for (name, count, expected) in cases {
                let runtime = Runtime(state: name, viewport: Vec2(140, 140), pixelScale: 1) { n, _ in
                    el().size(140, 140).bg(.black).child(Self.leaf(n))
                }
                // Omit the opaque black backing rectangle in both runtimes.
                let entries = Array(runtime.renderFrame(at: 0).instances.dropFirst())
                #expect(entries.count == count, "\(name)")
                let hash = entries.withUnsafeBytes { bytes in
                    bytes.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
                }
                #expect(hash == expected, "\(name)")
            }
        }
    }
#endif
