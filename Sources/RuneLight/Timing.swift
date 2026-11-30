import Foundation
#if canImport(Metal)
import Metal
#endif

// Opt-in GPU pass times: `LightRenderer.setTiming(_:)`, `LightRenderer.timing()`, and `LightRenderer.readTimings(...)`.
// Mirrors upstream `crates/rune-light/src/timing.rs`.

#if canImport(Metal)
extension LightRenderer {
    /// Record pass times from the next frame on (off by default).
    /// Requires stage-boundary timestamp counter sampling support on the Metal device (`supportsTimestamps`).
    public func setTiming(_ on: Bool) {
        timingLock.lock()
        timingEnabled = on
        timingLock.unlock()
    }

    /// Whether frames record pass times.
    public func timing() -> Bool {
        timingLock.lock()
        let on = timingEnabled
        timingLock.unlock()
        return on
    }

    /// Blocking read of the last submitted frame's pass times. Call after the command buffer from `render` was submitted.
    /// Turns timing on, so with timing off this returns `nil` and the next frame is timed.
    public func readTimings(commandBuffer: MTLCommandBuffer? = nil) -> LightTimings? {
        setTiming(true)
        guard lastFrameTimed else {
            return nil
        }
        guard let counterSampleBuffer else {
            return nil
        }
        let cb = commandBuffer ?? lastCommandBuffer
        guard let cb, cb.status != .notEnqueued, cb.status != .enqueued else {
            return nil
        }
        if cb.status != .completed && cb.status != .error {
            cb.waitUntilCompleted()
        }
        guard cb.status == .completed else {
            return nil
        }
        let elapsedMs = max((cb.gpuEndTime - cb.gpuStartTime) * 1000.0, 0.0)
        var t = LightTimings()
        t.total = elapsedMs
        if let data = try? counterSampleBuffer.resolveCounterRange(0..<22),
           data.count >= 22 * MemoryLayout<MTLCounterResultTimestamp>.stride {
            let totalSpan = data.withUnsafeBytes { raw -> Double in
                let stamps = raw.bindMemory(to: MTLCounterResultTimestamp.self)
                let start = stamps[0].timestamp
                let end = stamps[21].timestamp
                guard start != UInt64.max, end != UInt64.max, end > start else { return 0.0 }
                return Double(end - start)
            }
            func sampleMs(_ a: Int, _ b: Int) -> Double {
                guard totalSpan > 0.0 else { return 0.0 }
                return data.withUnsafeBytes { raw in
                    let stamps = raw.bindMemory(to: MTLCounterResultTimestamp.self)
                    let ta = stamps[a].timestamp
                    let tb = stamps[b].timestamp
                    guard ta != UInt64.max, tb != UInt64.max, tb >= ta else { return 0.0 }
                    return Double(tb - ta) / totalSpan * elapsedMs
                }
            }
            t.field = sampleMs(2, 3)
            t.shadows = sampleMs(4, 5)
            if timedGI {
                t.giScene = sampleMs(6, 7)
                for n in 0..<Int(lightCascades) {
                    t.cascades[n] = sampleMs(8 + 2 * n, 9 + 2 * n)
                }
                t.fluence = sampleMs(18, 19)
                t.gi = t.giScene + t.cascades.reduce(0.0, +) + t.fluence
            }
            t.raster = max(0.0, t.total - t.field - t.shadows - t.gi)
        } else {
            t.raster = elapsedMs
        }
        return t
    }

    internal static func makeCounterSampleBuffer(device: MTLDevice) -> MTLCounterSampleBuffer? {
        guard device.supportsCounterSampling(.atStageBoundary),
              let tsSet = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) else {
            return nil
        }
        let csDesc = MTLCounterSampleBufferDescriptor()
        csDesc.label = "light timings"
        csDesc.counterSet = tsSet
        csDesc.storageMode = .shared
        csDesc.sampleCount = 22
        return try? device.makeCounterSampleBuffer(descriptor: csDesc)
    }
}
#endif

#if canImport(CRuneGL)
extension LightGLRenderer {
    /// Record pass times from the next frame on (off by default).
    /// Queries are lazily created on the next timed `render` while the GL context is current.
    public func setTiming(_ on: Bool) {
        timingEnabled = on
    }

    /// Whether frames record pass times.
    public func timing() -> Bool {
        timingEnabled
    }

    /// Consume the oldest completed GPU frame in milliseconds, optionally waiting for it.
    /// Turns timing on, so with timing off this returns `nil` and the next frame is timed.
    /// Up to three samples queue; the renderer skips timing while that queue is full.
    public func readTimings(wait: Bool = false) -> LightTimings? {
        timingEnabled = true
        guard lastFrameTimed else {
            return nil
        }
        return glTiming?.read(wait: wait)
    }
}
#endif

#if !canImport(Metal) && !(canImport(CRuneGL) && (os(Linux) || os(Windows)))
extension LightRenderer {
    /// Record pass times from the next frame on (off by default).
    public func setTiming(_ on: Bool) {
        _ = on
    }

    /// Whether frames record pass times.
    public func timing() -> Bool {
        false
    }

    public func readTimings() -> LightTimings? {
        nil
    }
}
#endif
