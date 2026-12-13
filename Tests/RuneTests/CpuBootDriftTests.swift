import Testing
@testable import Rune

@Suite("CPU to GPU handover drift")
struct CpuBootDriftTests {
    @Test func enabledByNonzeroEnvironment() {
        #expect(!CpuBootDriftMeter.wantsDrift(nil))
        #expect(!CpuBootDriftMeter.wantsDrift("0"))
        for value in ["1", "", "yes", "false", "-1"] {
            #expect(CpuBootDriftMeter.wantsDrift(value))
        }
    }

    @Test func paddedRowsAndAlphaSpace() {
        let straight: [UInt8] = [255, 0, 0, 128, 0, 64, 255, 0, 5, 20, 200, 255]
        var gamma = straight
        CpuBootDriftMeter.premultiplyPresented(&gamma, srgbBlend: true)
        #expect(gamma == [128, 0, 0, 128, 0, 0, 0, 0, 5, 20, 200, 255])
        var linear = straight
        CpuBootDriftMeter.premultiplyPresented(&linear, srgbBlend: false)
        #expect(linear == [188, 0, 0, 128, 0, 0, 0, 0, 5, 20, 200, 255])
        let cpu: [UInt8] = [0,0,128,128, 88,88,88,88, 0,0,0,0, 88,88,88,88, 200,20,5,255]
        let exact = CpuBootDriftMeter.drift(.bgra(cpu, width: 1, height: 3, stride: 8),
                                            .rgba(gamma, width: 1, height: 3))
        #expect(exact == CpuBootDrift(pixels: 3))
        let truncated = CpuBootDriftMeter.drift(.bgra(Array(cpu.dropLast()), width: 1, height: 3, stride: 8),
                                                .rgba(gamma, width: 1, height: 3))
        #expect(truncated == CpuBootDrift(pixels: 3, differ: 1, overTwo: 1, max: 255))
    }
}
