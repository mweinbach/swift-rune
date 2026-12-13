/// Completed GPU measurements only. Quantiles use the nearest-rank
/// convention, so an incomplete or expired query never contributes a zero.
struct GpuTimingSummary: Equatable, Sendable {
    let samples: Int
    let meanUs: UInt64
    let p50Us: UInt32
    let p95Us: UInt32
    let maxUs: UInt32

    init?(_ frames: [ExportFrame]) {
        let values = frames.compactMap(\.gpuUs).sorted()
        let count = values.count
        guard count > 0 else { return nil }
        samples = count
        let sum = values.reduce(UInt64(0)) { $0.addingClamped(UInt64($1)) }
        meanUs = sum.addingClamped(UInt64(count / 2)) / UInt64(count)
        p50Us = values[(count - 1) / 2]
        p95Us = values[count - 1 - count / 20]
        maxUs = values[count - 1]
    }
}
