import Foundation
import Testing
@testable import Rune

@Suite("Android hardware buffer import contract")
struct HardwareBufferTests {
    @Test func descriptorUsesNDKLayout() {
        typealias Desc = AHardwareBufferDesc
        #expect(MemoryLayout<Desc>.size == 40)
        #expect(MemoryLayout<Desc>.alignment == 8)
        #expect(MemoryLayout<Desc>.offset(of: \.width) == 0)
        #expect(MemoryLayout<Desc>.offset(of: \.height) == 4)
        #expect(MemoryLayout<Desc>.offset(of: \.layers) == 8)
        #expect(MemoryLayout<Desc>.offset(of: \.format) == 12)
        #expect(MemoryLayout<Desc>.offset(of: \.usage) == 16)
        #expect(MemoryLayout<Desc>.offset(of: \.stride) == 24)
        #expect(MemoryLayout<Desc>.offset(of: \.rfu0) == 28)
        #expect(MemoryLayout<Desc>.offset(of: \.rfu1) == 32)
    }

    @Test func descriptorValidation() throws {
        typealias Desc = AHardwareBufferDesc
        let valid = Desc(width: 1920, height: 1080, format: Desc.rgba8,
                         usage: Desc.gpuSampledImage | Desc.gpuFramebuffer)
        #expect(try valid.validatedLayout() == .rgba8)
        let invalid: [Desc] = [
            Desc(width: 0, height: 1, format: Desc.rgba8),
            Desc(width: 1, height: 0, format: Desc.rgba8),
            Desc(width: 1, height: 16_385, format: Desc.rgba8),
            Desc(width: 16_385, height: 1, format: Desc.rgba8),
            Desc(width: 1, height: 1, layers: 2, format: Desc.rgba8),
            Desc(width: 1, height: 1, format: 0),
            Desc(width: 1, height: 1, format: Desc.blob),
            Desc(width: 1, height: 1, format: Desc.rgba8, usage: Desc.gpuFramebuffer),
            Desc(width: 1, height: 1, format: Desc.rgba8, usage: Desc.gpuSampledImage | Desc.protectedContent)
        ]
        for desc in invalid {
            #expect(throws: Error.self) { try desc.validatedLayout() }
        }
    }

    @Test func externalCodecFormatsKeepTransferAndPrecision() throws {
        typealias Desc = AHardwareBufferDesc
        let formats: [(UInt32, Desc.Layout, SurfaceTransfer, Bool, Bool)] = [
            (1, .rgba8, .srgb, false, false),
            (2, .rgbx8, .srgb, true, false),
            (0x16, .rgba16Float, .linear, false, false),
            (0x2b, .rgb10a2, .srgb, false, false),
            (0x23, .yuv420, .bt709, true, true),
            (0x36, .p010, .bt709, true, true),
            (0x22, .externalOpaque, .bt709, true, true),
            (3, .externalOpaque, .bt709, true, true),
            (4, .externalOpaque, .bt709, true, true),
            (0x7f000789, .externalOpaque, .bt709, true, true)
        ]
        for (code, layout, transfer, opaque, external) in formats {
            let desc = Desc(width: 1279, height: 719, format: code)
            #expect(try desc.validatedLayout() == layout)
            #expect(layout.surfaceFormat == (code == 0x16 ? .rgba16Float : .bgra))
            #expect(layout.defaultTransfer == transfer)
            #expect(layout.opaqueAlpha == opaque)
            #expect(layout.requiresExternalSampler == external)
        }
    }

    @Test func capabilityGating() {
        for memory in [true, false] {
            for sampler in [true, false] {
                let caps = HardwareBufferImportCapabilities(externalMemoryAHB: memory,
                                                             externalSemaphoreFD: true,
                                                             samplerYCbCrConversion: sampler)
                #expect(caps.canImport == memory)
                #expect(caps.canDirectSample == memory)
                #expect(caps.canImportExternalYCbCr == (memory && sampler))
            }
        }
    }

    #if os(Android) && canImport(CRuneGL)
    @Test func nullNDKHandlesAreRejected() {
        #expect(throws: NativeSurfaceError.self) { try HardwareBuffer.fromRaw(nil) }
        #expect(throws: NativeSurfaceError.self) { try HardwareBuffer.fromRawOwned(nil) }
    }
    #endif
}
