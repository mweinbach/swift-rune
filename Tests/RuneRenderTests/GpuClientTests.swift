import RuneGPU
import Testing

@Suite("Standalone RuneGPU client")
struct GpuClientTests {
    @Test func adapterSkipsRequireAnExplicitOptInAndAnAbsentAdapter() throws {
        let missing = "no GPU adapter: adapter enumeration unavailable"
        #expect(ALLOW_NO_GPU_ENV == "RUNE_ALLOW_NO_GPU")
        #expect(isMissingAdapterError(missing))
        #expect(!isMissingAdapterError("device removed"))
        #expect(try skipTestWithoutGpuWith(true, error: missing))
        #expect(throws: GpuPickError.self) { try skipTestWithoutGpuWith(false, error: missing) }
        #expect(throws: GpuPickError.self) { try skipTestWithoutGpuWith(true, error: "device removed") }
    }

    @Test func hostDescriptionsHaveARealBackendAndRequireALiveDevice() {
        #expect(describeGpu(.detached()) == nil)
        #expect(describeGpu(.detached(lost: true)) == nil)
        if GpuBackendPolicy.defaultBackend == .gl {
            #expect(GpuBackendPolicy.describe(deviceName: "Example", native: false) == "OpenGL on Example")
            #expect(GpuBackendPolicy.describe(deviceName: "Example", native: false, env: "gl")
                == "OpenGL on Example (RUNE_GPU_BACKEND=gl)")
        }
        #expect(GpuBackendPolicy.describe(deviceName: "Example", native: true, env: "metal")
            == "Rune's Metal backend on Example (RUNE_GPU_BACKEND=metal)")
    }
}
