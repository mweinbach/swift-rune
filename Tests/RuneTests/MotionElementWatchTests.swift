import RuneMotion
import Testing
@testable import Rune

@Suite("Motion element reports", .serialized)
struct MotionElementWatchTests {
    @Test func hashesMatchRustAtTheTwoByteWindows() {
        // Values emitted by runtime/motion/motion_elements.rs::text_hash.
        let cases: [(String, UInt64)] = [
            ("", 0), ("x", 0x8790_aed1_9ed4_d734), ("🦀", 0xfdb8_5724_a8e3_d69e),
            ("\0x\0", 0x75be_7c43_d732_740b),
            (String(repeating: "Rune", count: 16), 0x9b9b_fe0e_c89f_0d38),
            (String(repeating: "👩🏽‍💻", count: 7), 0x6a8f_fd55_4e35_f978),
            (String(repeating: "ē", count: 64), 0xa623_96ae_1e47_f62a),
            (String(repeating: "a", count: 64) + "🌲" + String(repeating: "z", count: 64), 0x22c4_6429_6180_0ed4),
            (String(repeating: "Aβ", count: 65_535), 0x0ed9_e400_e130_3e51)
        ]
        for (text, expected) in cases {
            let hash = MotionElement.computeTextHash(text)
            #expect(hash == expected)
        }
    }

    @Test(arguments: [false, true])
    func watcherInheritsAForwardAnchorsIntentWithoutChangingItsTreeParent(native: Bool) throws {
        let value = Live<Float>(1), ink = Live<Color>(.white)
        let blur = Live<Vec2>(.zero)
        let rt = Runtime(state: (), viewport: Vec2(300, 240)) { _, _ in
            col().key("root").sizeFull()
                .child(el().key("overlay").size(50, 26).above("target")
                    .child(text("🦀").key("caption")))
                .child(el().key("target").absolute(x: 30, y: 100).size(80, 32).liveScale(value))
                .child(el().key("paint").size(30, 30).liveFill(ink).liveMotionBlur(blur)
                    .child(text("secret").key("private").secure(true)))
        }
        var results: [MotionElement] = []
        for t in [0.0, 0.1] {
            if t > 0 { value.set(1.25) }
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
            rt.motionElements(&results)
            let names = results.map { rt.elementPath($0.id)?.key }
            func item(_ key: String) throws -> MotionElement { results[try #require(names.firstIndex(of: key))] }
            let overlay = try item("overlay"), label = try item("caption")
            #expect(overlay.is(MotionElement.LIVE))
            #expect(label.is(MotionElement.LIVE))
            #expect(label.is(MotionElement.TEXT))
            #expect(label.textHash == 0xfdb8_5724_a8e3_d69e)
            #expect(overlay.parent == names.firstIndex(of: "root"))
            #expect(label.parent == names.firstIndex(of: "overlay"))
            let paint = try item("paint"), secure = try item("private")
            #expect(!paint.is(MotionElement.LIVE))
            #expect(!secure.is(MotionElement.LIVE))
            #expect(secure.textHash == 0)
            #expect(!secure.is(MotionElement.PAINTS))
            for (index, element) in results.enumerated() {
                if let parent = element.parent { #expect(parent < index) }
            }
        }
    }
}
