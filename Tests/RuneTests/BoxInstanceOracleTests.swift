import Foundation
import Testing

@testable import Rune

#if os(Linux) && arch(x86_64) && canImport(Glibc)
/// FNV-1a hashes of complete little-endian 128-byte instances from Rune
/// eb55b61a1. Slant geometry uses the platform's single-precision tangent.
@Suite("Border and shadow instances against Rune Rust")
struct BoxInstanceOracleTests {
    private static func card(_ name: String) -> El<String> {
        let red = Color(r: 1, g: 0, b: 0, a: 1)
        let blue = Color(r: 0, g: 0, b: 1, a: 1)
        let inset = Shadow(x: -2, y: 3, blur: 8, spread: 1, color: .black, inset: true)
        let outer = Shadow(x: 4, y: 8, blur: 10, spread: 2, color: blue)
        let base: El<String> = el().absolute(x: 10, y: 15).size(80, 40).radius(12)
        let box = base.bg(.white).shadow(inset)
        switch name {
        case "normal": return box.border(4, red)
        case "sides": return box.borderSides(top: 2, right: 3, bottom: 4, left: 5, color: red)
        case "dash": return box.dashedBorder(4, red, dash: 4, gap: 2, phase: 2)
        case "gradient": return box.borderGradient(width: 4, top: blue, bottom: red)
        case "gradientAlpha": return box.borderGradient(width: 4, top: blue, bottom: red.alpha(0.5))
        case "alpha": return box.border(4, red.alpha(0.5))
        case "transparent": return base.shadow(inset).border(4, red)
        case "tilted": return box.border(4, red).slant(0.5)
        case "squircle": return box.continuousCorners().border(4, red)
        case "drop": return box.border(4, red).shadow(outer)
        case "deep": return box.border(44, red)
        case "dim": return box.border(4, red).dim(0.5)
        case "outerOnly": return base.bg(.white.alpha(0.5)).shadow(outer)
        default: return base.bg(.white).shadow(Shadow(x: 0, y: 0, blur: 0, spread: 2, color: blue))
        }
    }

    @Test func completeStreams() {
        let cases: [(String, Int, UInt64)] = [
            ("normal", 3, 0x8aac_2bc3_2646_aa38),
            ("sides", 3, 0x03a8_6a59_0b95_1470),
            ("dash", 3, 0x6e5e_8a03_91b6_cbae),
            ("gradient", 3, 0x410a_58e1_4af7_f529),
            ("gradientAlpha", 3, 0x0138_9728_3a3b_d2a6),
            ("alpha", 3, 0xe160_6e97_8754_fd1b),
            ("transparent", 2, 0xcca6_7db3_8552_59fc),
            ("tilted", 3, 0xedc8_8477_2d9d_8a9a),
            ("squircle", 3, 0xe985_4443_4891_4a38),
            ("drop", 4, 0xfd4e_18f7_6572_9661),
            ("deep", 1, 0x93f2_f8b8_d516_e4eb),
            ("dim", 3, 0x1dbf_d8eb_c41d_dc48),
            ("outerOnly", 2, 0x1b3a_64f8_6c7c_0be1),
            ("crisp", 2, 0x74d2_ac0a_b211_a03d),
        ]
        for (name, count, expected) in cases {
            let runtime = Runtime(state: name, viewport: Vec2(100, 80), pixelScale: 1) { n, _ in
                el().size(100, 80).bg(.black).child(Self.card(n))
            }
            // The black background precedes the tested subtree in both streams.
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
