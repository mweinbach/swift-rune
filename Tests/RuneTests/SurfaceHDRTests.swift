import Testing
@testable import Rune

@Suite("Metal surface color spaces and EDR")
struct SurfaceHDRTests {
    @Test func imageColorDefaultsAndPQEndpoints() {
        #expect(SurfaceColorInfo() == .srgb)
        #expect(SurfaceColorInfo().matrix == .bt709)
        #expect(SurfaceHDR.sdrReferenceWhiteNits == 203)
        #expect(SurfaceHDR.pqPeakNits == 10_000)
        #expect(SurfaceHDR.defaultHDRPeakNits == 1_000)
        for value in [Float.nan, -Float.infinity, -0.1, 0] {
            #expect(SurfaceHDR.pqEOTF(value) == 0)
            #expect(SurfaceHDR.pqInvEOTF(value) == 0)
        }
        for value in [Float(1), 1.1, Float.infinity] {
            #expect(SurfaceHDR.pqEOTF(value) == 1)
            #expect(SurfaceHDR.pqInvEOTF(value) == 1)
        }
        #expect(abs(SurfaceHDR.pqInvEOTF(0.01) - 0.5080784) < 2e-5)
        #expect(abs(SurfaceHDR.pqEOTF(0.5) - 0.00922457) < 1e-6)
        for value: Float in [0.0001, 0.001, 0.0203, 0.1, 0.4] {
            let reconstructed = SurfaceHDR.pqEOTF(SurfaceHDR.pqInvEOTF(value))
            #expect(abs(reconstructed - value) < value * 0.0002)
        }
    }

    @Test func idleAndActiveHDRDifferFromMissingDisplayData() {
        let idle = DisplayHdrInfo(current: 1, potential: 16, reference: 0)
        #expect(idle.headroom == .init(current: 1, potential: 16, reference: nil))
        #expect(idle.highDynamicRange == false)
        let active = DisplayHdrInfo(current: 4.5, potential: 16, reference: 2)
        #expect(active.headroom == .init(current: 4.5, potential: 16, reference: 2))
        #expect(active.highDynamicRange == true)
        #expect(DisplayHdrInfo(current: 1.75).headroom == .init(current: 1.75, potential: nil, reference: nil))
        #expect(DisplayHdrInfo().headroom == nil)
        let invalid = DisplayHdrInfo(current: .nan, potential: .greatestFiniteMagnitude, reference: -.infinity)
        #expect(invalid.headroom == .init(current: nil, potential: nil, reference: nil))
        #expect(invalid.highDynamicRange == nil)
        let overflow = DisplayHdrInfo(current: .greatestFiniteMagnitude, reference: Double.leastNonzeroMagnitude)
        #expect(overflow.highDynamicRange == true)
        #expect(overflow.headroom == .init(current: nil, potential: nil, reference: nil))
    }

    @Test func allAdvertisedPairsValidateAndUnavailableExtensionsAreOmitted() {
        let formats = SurfaceHDRSupport.formats
        #expect(formats == [.bgra8Unorm, .bgra8UnormSrgb, .rgba16Float, .rgb10a2Unorm])
        for p3 in [false, true] {
            for bt in [false, true] {
                let support = SurfaceHDRSupport(bt2100: bt, extendedDisplayP3: p3)
                #expect(support.colorSpaces(for: .rgba8Unorm).isEmpty)
                for format in formats {
                    let advertised = support.colorSpaces(for: format)
                    #expect(advertised.isSuperset(of: [.srgb, .displayP3]))
                    #expect(advertised.contains(.extendedDisplayP3) == (format == .rgba16Float && p3))
                    #expect(advertised.contains(.extendedSrgb) == (format == .rgba16Float))
                    #expect(advertised.contains(.extendedSrgbLinear) == (format == .rgba16Float))
                    #expect(advertised.contains(.bt2100Pq) == (bt && (format == .rgba16Float || format == .rgb10a2Unorm)))
                    #expect(advertised.contains(.bt2100Hlg) == advertised.contains(.bt2100Pq))
                    for space in SurfaceColorSpace.allCases {
                        let valid = (try? support.validate(space, format: format)) != nil
                        #expect(valid == (space == .auto || advertised.contains(space)))
                        #expect(space.wantsEDR == ![.auto, .srgb, .displayP3].contains(space))
                        #expect((space.symbolName == nil) == (space == .auto))
                    }
                }
            }
        }
    }

    @Test func validatesLuminanceScaleAndRawPayloadLengths() throws {
        let display = [UInt8](repeating: 0, count: 24)
        let content = [UInt8](repeating: 0, count: 4)
        let ambient = [UInt8](repeating: 0, count: 8)
        let valid: [EdrMetadata] = [
            .hdr10(minNits: 0, maxNits: 1_000, opticalOutputScale: 100),
            .hdr10Raw(displayInfo: display, contentInfo: content, opticalOutputScale: 1),
            .hdr10Raw(displayInfo: nil, contentInfo: nil, opticalOutputScale: 1),
            .hlg, .hlgWithAmbientViewingEnvironment(ambient)
        ]
        for value in valid {
            try value.validate()
            #expect(value.isValid)
        }
        let invalid: [EdrMetadata] = [
            .hdr10(minNits: -1, maxNits: 2, opticalOutputScale: 1),
            .hdr10(minNits: .nan, maxNits: 2, opticalOutputScale: 1),
            .hdr10(minNits: 10, maxNits: 10, opticalOutputScale: 1),
            .hdr10(minNits: 0, maxNits: .infinity, opticalOutputScale: 1),
            .hdr10(minNits: 0, maxNits: 1, opticalOutputScale: .nan),
            .hdr10Raw(displayInfo: content, contentInfo: content, opticalOutputScale: 1),
            .hdr10Raw(displayInfo: display, contentInfo: ambient, opticalOutputScale: 1),
            .hdr10Raw(displayInfo: display, contentInfo: nil, opticalOutputScale: 0),
            .hlgWithAmbientViewingEnvironment([]), .hlgWithAmbientViewingEnvironment(display)
        ]
        for value in invalid {
            #expect(!value.isValid)
            #expect(throws: GpuValidationError.self) { try value.validate() }
        }
    }
}
