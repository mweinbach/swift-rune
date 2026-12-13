import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite struct WebElementShaderPacketTests {
    private let shader = ShaderSpec("""
        // Non-ASCII UTF-8, β
        @fragment fn shade(in: RuneShaderIn) -> @location(0) vec4f {
            let src = rune_sample_srgb(in.uv);
            return rune_from_srgb(vec4f(rune_param(0u), in.uv.y, src.r, src.a));
        }
        """, entryPoint: "shade")

    private func scene(_ spec: ShaderSpec) -> RenderFrame {
        var frame = RenderFrame(width: 32, height: 16, srgbBlend: true,
                                clearColor: SIMD4(0, 0, 0, 1),
                                glyphs: R8Atlas(texels: [1]), images: RGBA8Atlas(texels: [2, 3, 4, 5]))
        for (x, amount) in [(4 as Float, 0.25 as Float), (20, 0.75)] {
            let rect = SIMD4<Float>(x, 2, 8, 12), clip = SIMD4<Float>(0, 0, 32, 16)
            let draw = ElementShaderDraw(layerInstance: UInt32(frame.instances.count), spec: spec,
                logicalSize: SIMD2(4, 6), elementRect: rect, scale: 2, time: 4,
                params: [SIMD4(amount, 0, 0, 0)], paramCount: 1)
            frame.elementShaders.insert(draw, at: 0)
            frame.instances += [
                RenderInstance(rect: rect, fill: SIMD4(0, 0, 0, 1),
                               params: SIMD4(0, KIND_LAYER, 0, layerShaderParam), clip: clip),
                RenderInstance(rect: rect, fill: SIMD4(1, 0, 0, 1), params: SIMD4(0, 0, 0, 1), clip: clip),
                RenderInstance(params: SIMD4(0, 9, 0, 0))
            ]
        }
        return frame
    }

    @Test func oneUTF8DefinitionCarriesTwoOrderedUniformBlocksBeforeAtlases() throws {
        let frame = scene(shader)
        let encoded = try WebScenePacket(scene: frame, sendGlyphs: true, sendImages: true)
        let packet = try #require(encoded)
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: packet.byteCount, alignment: 4)
        defer { bytes.deallocate() }
        packet.write(to: bytes.baseAddress!)
        var offset = 12
        func word() -> UInt32 {
            defer { offset += 4 }
            return bytes.load(fromByteOffset: offset, as: UInt32.self)
        }
        func utf8(_ count: UInt32) -> String {
            defer { offset += (Int(count) + 3) / 4 * 4 }
            return String(decoding: bytes[offset..<(offset + Int(count))], as: UTF8.self)
        }
        #expect(word() == 1031)
        offset = WebScenePacket.headerSize + 128 * frame.instances.count
        #expect(word() == 1)
        #expect(word() == 2)
        let low = word(), high = word()
        #expect((UInt64(high) << 32 | UInt64(low)) == shader.contentHash)
        let entry = word(), wgsl = word(), glsl = word()
        #expect(utf8(entry) == shader.entryPoint)
        #expect(utf8(wgsl) == elementShaderPreludeWGSL + "\n" + shader.source)
        let source = try ElementShaderGLSL.source(for: shader)
        #expect(utf8(glsl) == source)
        for draw in frame.elementShaders.reversed() {
            #expect(word() == draw.layerInstance)
            #expect(word() == 0)
            let words = (0..<76).map { _ in word() }
            // Captures without auxiliary textures retain their compact wire
            // format. Only the four all-zero texture descriptors are omitted.
            let block = draw.uniformBlock(layerRect: .zero, srgbBlend: true)
            #expect(block.count == 124)
            #expect(words == Array(block.prefix(76)))
            #expect(block.dropFirst(76).allSatisfy { $0 == 0 })
        }
        #expect(Array(bytes[offset...]) == [1, 2, 3, 4, 5])
    }

    @Test func standalonePrewarmBatchIsBoundedAndDoesNotNeedLayerMarkers() throws {
        var frame = scene(shader)
        frame.instances = []
        frame.elementShaders = []
        let encoded = try WebScenePacket(scene: frame, sendGlyphs: true, sendImages: true,
            prewarmShaders: [.msl("native only"), shader, shader])
        let packet = try #require(encoded)
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: packet.byteCount, alignment: 4)
        defer { bytes.deallocate() }
        packet.write(to: bytes.baseAddress!)
        let header = WebScenePacket.headerSize
        #expect(bytes.load(fromByteOffset: 12, as: UInt32.self) == 4103)
        #expect(bytes.load(fromByteOffset: header, as: UInt32.self) == 1)
        let low = bytes.load(fromByteOffset: header + 4, as: UInt32.self)
        let high = bytes.load(fromByteOffset: header + 8, as: UInt32.self)
        #expect((UInt64(high) << 32 | UInt64(low)) == shader.contentHash)
        #expect(Array(bytes.suffix(5)) == [1, 2, 3, 4, 5])
        #expect(WebElementShaderPacket.prewarmBytes([.msl("native only")]) == [])
    }

    @Test func unsupportedProgramsKeepTheirUnshadedContent() throws {
        let metal = scene(.msl("fragment float4 fs_main() { return 1; }"))
        let packet = try #require(WebElementShaderPacket(metal))
        #expect(packet.bytes.isEmpty)
        let wgslOnly = try #require(WebElementShaderPacket(scene(ShaderSpec("syntax error"))))
        #expect(!wgslOnly.bytes.isEmpty)
        #expect(Array(wgslOnly.bytes[24..<28]) == [0, 0, 0, 0])
    }

    @Test func rejectsMissingDuplicateAndWronglyTaggedLayerMarkers() {
        var bad = scene(shader)
        bad.elementShaders[0].layerInstance = 0
        #expect(WebElementShaderPacket(bad) == nil)
        bad.elementShaders[0].layerInstance = .max
        #expect(WebElementShaderPacket(bad) == nil)
        bad.elementShaders[0].layerInstance = 1
        #expect(WebElementShaderPacket(bad) == nil)
        bad.elementShaders[0].layerInstance = 3
        bad.instances[3].params.w = 1
        #expect(WebElementShaderPacket(bad) == nil)
        bad.instances[3].params.w = layerShaderParam
        bad.elementShaders[0].paramCount = 65
        #expect(WebElementShaderPacket(bad) == nil)
    }
}
