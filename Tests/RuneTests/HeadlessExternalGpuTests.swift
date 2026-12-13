#if canImport(Metal)
import Foundation
import Metal
import RuneRef
import Testing
@testable import Rune

@Suite("Headless app-owned device selection", .serialized)
struct HeadlessExternalGpuTests {
    private func externalGpu() throws -> ExternalGpu? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        return try ExternalGpu.tryFrom(device: device, commandQueue: queue).get()
    }

    @Test func poolUsesSelectedDeviceThenFallsBackToTheFirstAvailableDevice() throws {
        guard let primary = try externalGpu(), let secondary = try externalGpu() else { return }
        let app = App(title: "gpu", size: Vec2(20, 20), state: 0) { _, _ in el() }
        let args = ToolingArgs.parse(["--window", "second"])
        let wake = HeadlessWakeSignal()
        func window(_ key: String, gpu: ExternalGpu?) -> HeadlessHostedWindow<Int> {
            var spec = AppWindowSpec.fromApp(key, app)
            if let gpu { spec = spec.withGpu(gpu) }
            return HeadlessHostedWindow(spec: spec, handle: nil, secondary: false,
                config: HeadlessPoolWindowConfig(args: args, selected: key == "second",
                    applyScene: false, scale: 1, dark: true, wake: wake))
        }
        for selected in [true, false] {
            let windows: [any HeadlessPoolWindow] = [
                window("first", gpu: primary), window("second", gpu: selected ? secondary : nil),
            ]
            let pool = HeadlessWindowPool(windows: windows, args: args, desktop: .single(scale: 1),
                                          scale: 1, dark: true, wake: wake)
            let expected = selected ? secondary : primary
            pool.withInitialGpu {
                #expect(HeadlessExternalGpu.current === expected)
                pool.capture = 0
                #expect(HeadlessExternalGpu.current === expected)
            }
            #expect(HeadlessExternalGpu.current == nil)
        }
    }

    @Test func aLostSelectedDeviceFailsStaticAndDesktopCaptureInsteadOfReplacingIt() throws {
        guard let gpu = try externalGpu() else { return }
        gpu.tracker.markLost(reason: "capture test")
        let app = App(title: "gpu", size: Vec2(20, 20), state: 0) { _, _ in el() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            HeadlessRun.clearCurrent()
        }
        let backdrop = directory.appendingPathComponent("backdrop.png")
        try Frame(width: 32, height: 32, rgba: Array(repeating: 255, count: 32 * 32 * 4)).writePNG(to: backdrop)
        for extra in [[], ["--desktop", backdrop.path]] {
            let spec = AppWindowSpec.fromApp("gpu", app).withGpu(gpu)
            let args = ToolingArgs.parse(["--snap", directory.appendingPathComponent("capture.png").path] + extra)
            do {
                _ = try RuneMultiWindow.runHeadless([spec.boxed()], args: args)
                Issue.record("The selected device was lost")
            } catch OffscreenRenderError.unavailable(let message) {
                #expect(message.contains("lost"))
            }
            #expect(HeadlessExternalGpu.current == nil)
        }
    }
}
#endif
