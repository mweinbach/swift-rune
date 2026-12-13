import Testing
@testable import RuneRef

@Suite("Reference ownership and hash-only draws")
struct OracleProvenanceTests {
    private func base(_ kind: Float, width: Float = 16, height: Float = 16) -> OraclePrimitive {
        let zero: [Float] = [0, 0, 0, 0]
        return OraclePrimitive(node: 1, source: "marker", rect: [8, 8, width, height], radii: zero,
                               fill: [0, 0, 0, 1], border: zero, params: [0, kind, 0, 0],
                               uv: zero, clip: oracleNoClip, fade: zero)
    }

    private func matchesHashOnly(_ s: OracleScene) throws -> OracleFrame {
        try s.validate()
        var full = OracleFrame(width: s.width, height: s.height, provenance: true)
        var hashOnly = OracleFrame(width: s.width, height: s.height, provenance: false)
        let pixels = full.rgba.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        let owners = full.owners?.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        full.render(s)
        hashOnly.render(s)
        #expect(hashOnly.owners == nil)
        #expect(hashOnly.rgba == full.rgba)
        #expect(hashOnly.hash() == full.hash())
        #expect(hashOnly.blame(s, x: 18, y: 12) == nil)
        // Reuse both backing stores and clear old ownership when the new frame has no draws.
        var empty = s
        empty.primitives = []
        full.render(empty)
        #expect(full.owners?.allSatisfy { $0 == nil } == true)
        #expect(pixels == full.rgba.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) })
        #expect(owners == full.owners?.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) })
        full.render(s)
        #expect(hashOnly.rgba == full.rgba)
        return full
    }

    @Test(arguments: UInt64(0)..<8)
    func seededHash(_ seed: UInt64) throws {
        _ = try matchesHashOnly(OracleGenerator.seeded(seed: seed, count: 8))
    }

    @Test(arguments: [false, true])
    func isolatedChildProvenance(_ rotated: Bool) throws {
        var open = base(8)
        open.fill[3] = 0.5
        if rotated { open.turn = [0.4, 24, 24] }
        var child = base(0)
        child.fill = [0.2, 0.7, 0.4, 1]
        child.node = 42
        child.source = "child"
        let s = OracleScene(width: 48, height: 48, clear: [0, 0, 0, 1], primitives: [open, child, base(9)],
                            atlas: .init(width: 1, height: 1, data: [0]))
        let full = try matchesHashOnly(s)
        #expect(full.blame(s, x: 18, y: 12) == child)
        #expect(full.blame(s, x: 0, y: 0) == nil)
    }

    @Test func slantedBorderAndGradient() throws {
        var p = base(0)
        p.rect = [0, 0, 100, 40]
        p.fill = [1, 0, 0, 1]
        p.border = [0, 1, 0, 1]
        p.params = [4, 0, 0, 1]
        p.uv = [0.5, 0, 0, -1]
        var s = OracleScene(width: 100, height: 40, clear: [0, 0, 0, 0], primitives: [p],
                            atlas: .init(width: 1, height: 1, data: [0]))
        var frame = try matchesHashOnly(s)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let i = (y * 100 + x) * 4
            return Array(frame.rgba[i..<(i + 4)])
        }
        #expect(pixel(4, 2)[3] == 0 && pixel(95, 37)[3] == 0)
        #expect(pixel(50, 20) == [255, 0, 0, 255])
        #expect(pixel(12, 20) == [0, 255, 0, 255])
        #expect(pixel(87, 20) == [0, 255, 0, 255])

        p.border = [0, 0, 1, 1]
        p.params = [0, 11, 0, 1]
        p.uv = [0.01, 0, 0, -0.5]
        s.primitives = [p]
        frame = try matchesHashOnly(s)
        #expect(pixel(95, 2)[3] == 0 && pixel(4, 37)[3] == 0)
        #expect(pixel(4, 2)[3] == 255 && pixel(95, 37)[3] == 255)
        #expect(pixel(50, 20)[3] == 255)
        s.primitives[0].uv[3] = 0.5
        try s.validate()
        s.primitives[0].uv = [0, 0, -1, 0]
        #expect(throws: OracleValidationError.self) { try s.validate() }
        s.primitives[0].uv = [0, 0, 1, 0]
        #expect(throws: OracleValidationError.self) { try s.validate() }
    }
}
