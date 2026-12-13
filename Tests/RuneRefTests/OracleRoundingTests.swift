import Testing
@testable import RuneRef

@Suite("CPU oracle rounding")
struct OracleRoundingTests {
    @Test("The seeded glyph, sRGB boundary, dashed corners and gradient axes match rune-ref")
    func roundingSensitiveScenes() throws {
        // Generated with rune-ref at 132f834ae5. Each entry exercises a
        // byte that previously varied with the platform math library.
        let scenes: [(OracleScene, String)] = [
            (
                OracleGenerator.seeded(seed: 3_889_007_562_575_427_435, count: 8),
                "1365e0d054876b0b65ac2325d979bb7c3b834dfb177c4f4ca67cabc90ddcccdb"
            ),
            (
                OracleGenerator.seeded(seed: 14_504_578_321_991_775_954, count: 8),
                "e5a039c0612beba6af6065e1f60d21de1dfa781b821c7abe703dcc631bbb818c"
            ),
            (
                OracleGenerator.seeded(seed: 16_863_895_096_878_542_536, count: 4),
                "ce2a9bbee9146e9dd112720cba85c6f1c4e6c048cc1bc30041e1fcb609886673"
            ),
            (
                OracleGenerator.dashed(seed: 8_586_774_101_321_096_912, count: 8),
                "aacce85b8aee6a951e6945b7d5df27e4437edb9ed6a2c1fa76f3f95f649e48d1"
            ),
            (
                OracleGenerator.dashed(seed: 13_360_668_820_813_918_368, count: 18),
                "e92aa8823ba132b0d199f32455d7666a0fdd8b8d2ccf3e26c588efd00d1c4ee3"
            ),
            (
                OracleGenerator.radial(seed: 852_722_809_750_003_631, count: 21),
                "29b7a6e946640a51bd4d58fc1d309ba9fa8c7c99561d4089223ccbb7f442751a"
            ),
            (
                OracleGenerator.radial(seed: 16_072_755_599_245_812_550, count: 15),
                "0e2a8be1e1c0850214b9c5b8f5bc84fcdbc18f281f47497810e238ba1072bf9e"
            ),
        ]
        for (scene, hash) in scenes {
            try scene.validate()
            var frame = OracleFrame(width: scene.width, height: scene.height, provenance: false)
            frame.render(scene)
            #expect(frame.hash() == hash)
        }
    }

    @Test("Linear sRGB and alpha round-trip at every byte and straddle the half-byte transition")
    func colorQuantization() {
        for byte in UInt8.min...UInt8.max {
            let (r, g, b, a) = OracleFrame.decode4(byte, byte, byte, byte)
            #expect(OracleFrame.encode([r, g, b, a]) == [byte, byte, byte, byte])
        }
        let threshold = Float(bitPattern: 0x3ed1_dca3)
        #expect(OracleFrame.encode([threshold.nextDown, threshold, 1, 0.5]) == [171, 172, 255, 128])
    }

    @Test("Rust libm rounding at corner, shadow, text and rotation boundaries")
    func scalarRounding() {
        #expect(OracleMath.pi.bitPattern == 0x4049_0fdb)
        #expect(OracleMath.cornerAngle(0.123, 0.963).bitPattern == 0x3e02_1640)
        #expect(OracleMath.falloff(-0.7853693).bitPattern == 0x3ee9_7273)
        #expect(OracleMath.falloff(-89.64881).bitPattern == 0x000c_ad3b)
        #expect(OracleMath.unitPower(4.3333594e-23, 1.7680879).bitPattern == 0x0003_23d7)
        #expect(OracleMath.unitPower(1, .infinity) == 1)
        #expect(OracleMath.unitPower(0, 0) == 1)
        #expect(OracleMath.sinCos(0.7853693).sin.bitPattern == 0x3f35_039d)
        #expect(OracleMath.sinCos(0.7853983).cos.bitPattern == 0x3f35_04f2)
        let (s, c) = OracleMath.sinCos(-Float.greatestFiniteMagnitude)
        #expect(s.bitPattern == 0x3f05_99b3)
        #expect(c.bitPattern == 0x3f5a_5f96)
    }
}
