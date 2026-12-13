import Foundation
import Testing
@testable import Rune

@Suite("WebGPU grading packets")
struct WebGradePacketTests {
    @Test func identityBlitsAndExternalImagesUseOneDraw() throws {
        for (kind, entry) in [(WebGradeInput.texture2D, "fs_blit"), (.external, "fs_external")] {
            let packet = try WebGradePacket(chain: .init(), size: [13, 17], primary: kind)
            #expect(packet.bypassed && packet.passes.count == 1)
            #expect(packet.passes[0].entry == entry)
            #expect(packet.passes[0].uniforms == [UInt32](repeating: 0, count: 20))
            #expect(packet.secondaryIngest == nil)
        }
        #expect(throws: GradeError.zeroDimensions) { try WebGradePacket(chain: .init(), size: [0, 42]) }
        let wipe = GradeChain().withWipe(.difference(1))
        #expect(throws: GradeError.missingSecondaryInput) { try WebGradePacket(chain: wipe, size: [4, 3]) }
    }

    @Test func uniformOrderSecondaryAndCustomHeader() throws {
        let code = """
        fn grade_custom(a: vec4f, b: vec4f, uv: vec2f, params: array<vec4f,4>) -> vec4f {
            return mix(a, b, AMOUNT);
        }
        """
        let stage = CustomPass(code).withUsesSecondary(true).withDefine("AMOUNT", "0.25")
            .withParams([[.nan, 1, 0, -0.5]])
        let chain = GradeChain().withPrimary(.identity).withBlur(.init(radius: 1)).withCustom(stage)
        let packet = try WebGradePacket(chain: chain, size: [32, 16], primary: .external, secondary: .external)
        #expect(!packet.bypassed && packet.usesSecondary)
        #expect(packet.secondaryIngest?.entry == "fs_external")
        #expect(packet.passes.map(\.entry) == ["fs_external", "fs_blur", "fs_blur", "fs_custom"])
        #expect(Float(bitPattern: packet.passes[1].uniforms[0]) == 1.0 / 32)
        #expect(Float(bitPattern: packet.passes[2].uniforms[1]) == 1.0 / 16)
        let custom = packet.passes[3]
        #expect(custom.uniforms.suffix(4) == [32, 16, 4, 0])
        #expect(Float(bitPattern: custom.uniforms[0]).isNaN)
        #expect(custom.wgsl?.contains("const AMOUNT = 0.25;") == true)
        let data = try packet.json()
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect((object["passes"] as? [[String: Any]])?.count == 4)
    }

    @Test func lutPayloadsAreSharedAndResidentTablesCanBeOmitted() throws {
        let lut = try LUT3D.identity(size: 3)
        let chain = GradeChain().withLUT(.init(lut)).withLUT(.init(lut, interpolation: .trilinear))
        for format in [GpuTextureFormat.rgba16Float, .rgba8Unorm] {
            let packet = try WebGradePacket(chain: chain, size: [16, 8], lutFormat: format)
            #expect(packet.passes.map(\.entry) == ["fs_lut_tetrahedral", "fs_lut_trilinear"])
            #expect(packet.passes[0].lut == packet.passes[1].lut)
            #expect(packet.luts.count == 1)
            let table = try #require(packet.luts.values.first)
            #expect(table.size == 3)
            #expect(table.bytes.count == 27 * (format == .rgba16Float ? 8 : 4))
            let resident = try WebGradePacket(chain: chain, size: [16, 8], lutFormat: format,
                                              residentLUTs: [lut.contentHash])
            #expect(resident.passes == packet.passes && resident.luts.isEmpty)
        }
    }
}
