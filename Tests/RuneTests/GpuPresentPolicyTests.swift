import Testing
@testable import Rune

@Suite("DXGI adapter presentation policy")
struct GpuPresentPolicyTests {
    typealias Policy = GpuPresentPolicy

    @Test func driverVersionsAreExactlyFourUnsignedWords() {
        #expect(Policy.parseDx12DriverVersion("20.19.15.5126") == SIMD4(20, 19, 15, 5126))
        #expect(Policy.parseDx12DriverVersion("  32.0.101.6078\r\n") == SIMD4(32, 0, 101, 6078))
        #expect(Policy.parseDx12DriverVersion("65535.65535.65535.65535") == SIMD4(repeating: .max))
        for text in ["", "20", "20.0.0", "20.0.0.0.0", "1.2.3.", ".0.0.0", "20..2.3",
                     "20.0.0.+3", "-20.0.0.0", "20. 0.0.0", "1.2.3.65536", "Mesa 20.3.4"] {
            #expect(Policy.parseDx12DriverVersion(text) == nil)
        }
        for old in ["1.0.0.0", "10.18.15.4248", "20.19.15.4531", "20.19.15.5126", "20.99.99.9999"] {
            #expect(Policy.isLegacyIntelDx12Driver(old))
        }
        for current in ["", "0.0.0.0", "Mesa 20.3.4", "21.0.0.0", "21.20.16.4550", "32.0.101.6078"] {
            #expect(!Policy.isLegacyIntelDx12Driver(current))
        }
    }

    @Test func everyHaswellIDAndOnlyThoseIDsRequireWholeFrames() {
        let ids = (0...UInt32(0xffff)).filter(Policy.isIntelHaswellDeviceID)
        #expect(ids.count == 60)
        for id: UInt32 in [0x0402, 0x0412, 0x0a26, 0x0c1b, 0x0d2e] {
            #expect(ids.contains(id))
            let guardPolicy = Policy(backend: .dx12, deviceType: .integratedGpu,
                                     vendor: 0x8086, device: id, driver: "")
            #expect(guardPolicy.wholeFramesReason == "legacy intel dx12")
            #expect(guardPolicy.dx12HandoverSwapchainKind(override: nil) == .dxgiFromVisual)
        }
        for id: UInt32 in [0x0a36, 0x0b26, 0x0d0f, 0x10402, 0x1912, 0x9a49, .max] {
            #expect(!Policy.isIntelHaswellDeviceID(id))
        }
        for backend in [GpuBackend.vulkan, .gl, .metal, .software, .webGpu] {
            let intel = Policy(backend: backend, deviceType: .integratedGpu, vendor: 0x8086,
                               device: 0x0412, driver: "20.19.15.5126")
            let warp = Policy(backend: backend, deviceType: .cpu, vendor: 0x1414, device: 0x8c, driver: "")
            #expect(!intel.forcesWholeFrames && !warp.forcesWholeFrames)
        }
        let old = Policy(backend: .dx12, deviceType: .integratedGpu, vendor: 0x8086, device: 0x1912, driver: "20.19.1.101")
        #expect(old.isLegacyIntelDx12)
        let other = Policy(backend: .dx12, deviceType: .discreteGpu, vendor: 0x10de, device: 0x0412, driver: "20.19.1.101")
        #expect(!other.forcesWholeFrames)
    }

    @Test func warpUsesHwndUnlessOverridden() {
        let named = Policy(backend: .dx12, deviceType: .other, vendor: 0x1414, device: 0x8c, driver: "")
        let cpu = Policy(backend: .dx12, deviceType: .cpu, vendor: 0, device: 0, driver: "")
        for policy in [named, cpu] {
            #expect(policy.isDx12Warp && policy.wholeFramesReason == "dx12 warp")
            #expect(policy.dx12HandoverSwapchainKind(override: nil) == .dxgiFromHwnd)
            #expect(policy.dx12HandoverSwapchainKind(override: .environmentOverride("visual")) == .dxgiFromVisual)
            #expect(policy.dx12HandoverSwapchainKind(override: .environmentOverride("hwnd")) == .dxgiFromHwnd)
        }
        #expect(Policy.warpHandoverPrefersHwnd(override: nil))
        #expect(!Policy.warpHandoverPrefersHwnd(override: .dxgiFromVisual))
        #expect(Dx12SwapchainKind.environmentOverride("unknown") == nil)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test @MainActor func switchingPresentationPolicyInvalidatesPartialHistory() throws {
        try withTestGLTarget { gl, capture in
            let runtime = Runtime<Bool>(state: false, viewport: Vec2(512, 256), pixelScale: 1) { value, _ in
                el().sizeFull().bg(.black).child(el().key("dot").absolute(x: 24, y: 30)
                    .size(16, 16).bg(value ? .white : Color(r: 1, g: 0, b: 0)))
            }
            func draw(_ frame: RenderFrame) throws -> [UInt8] {
                try capture(512, 256) { try gl.draw(frame) }.rgba
            }
            gl.setWholeFramesReason("legacy intel dx12")
            let first = runtime.renderFrame(at: 0)
            let pixels = try draw(first)
            #expect(gl.presentedDamageRects() == nil)
            #expect(try draw(first) == pixels)
            #expect(gl.presentedDamageRects() == nil)
            gl.setWholeFramesReason(nil)
            #expect(try draw(first) == pixels)
            #expect(gl.presentedDamageRects() == nil)
            #expect(try draw(first) == pixels)
            // Unchanged content presents a 1x1 sentinel when partial frames are enabled.
            if FrameDamage.wholeFrames { #expect(gl.presentedDamageRects() == nil) }
            else { #expect(gl.presentedDamageRects() == [SIMD4<UInt32>(0, 0, 1, 1)]) }
            runtime.update(at: 0.1) { value, _ in value = true }
            _ = try draw(runtime.renderFrame(at: 0.1))
            let changed = runtime.renderFrame(at: 0.18)
            let updatedPixels = try draw(changed)
            #expect(updatedPixels != pixels)
            if !FrameDamage.wholeFrames {
                let dirty = try #require(gl.presentedDamageRects())
                #expect(dirty == [SIMD4<UInt32>(22, 28, 20, 20)])
            }
            gl.setWholeFramesReason("dx12 warp")
            #expect(try draw(changed) == updatedPixels)
            #expect(gl.presentedDamageRects() == nil)
        }
    }
    #endif
}
