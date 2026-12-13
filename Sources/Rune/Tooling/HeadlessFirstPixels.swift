import Foundation

/// Measured from the start of a headless session to its first completed readback.
/// Emit a single machine-readable line before disk or video delivery.
struct HeadlessFirstPixels {
    private let launched = RuneExecutionContext.hostUptime
    private var state = 0.0
    private var runtime = 0.0
    private var gpuStart = 0.0
    private var gpu = 0.0

    mutating func stateReady() { state = RuneExecutionContext.hostUptime - launched }
    mutating func runtimeReady() { runtime = RuneExecutionContext.hostUptime - launched - state }
    mutating func preparingGPU() { gpuStart = RuneExecutionContext.hostUptime }
    mutating func gpuReady() { gpu += RuneExecutionContext.hostUptime - gpuStart }

    func marker(bytes: Int, frameCpuMs: Double, readbackStarted: Double) -> Data? {
        let now = RuneExecutionContext.hostUptime
        let record: [String: Any] = [
            "headless_ms": (now - launched) * 1000, "state_ms": state * 1000,
            "runtime_ms": runtime * 1000, "gpu_init_ms": gpu * 1000,
            "frame_cpu_ms": frameCpuMs, "readback_ms": (now - readbackStarted) * 1000,
            "pixel_bytes": bytes,
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: record, options: .sortedKeys) else { return nil }
        return Data("rune-first-pixels ".utf8) + json + Data([10])
    }

    func report(bytes: Int, frameCpuMs: Double, readbackStarted: Double) {
        if let line = marker(bytes: bytes, frameCpuMs: frameCpuMs, readbackStarted: readbackStarted) {
            FileHandle.standardOutput.write(line)
        }
    }
}
