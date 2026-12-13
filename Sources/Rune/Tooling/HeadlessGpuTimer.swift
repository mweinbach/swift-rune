// crates/rune/src/tooling/headless/timings.rs
#if canImport(Metal)
import Metal
#elseif canImport(CRuneOffscreenGL)
import CRuneGL
#endif

/// A single synchronous query per stepped frame. The window timing ring is
/// asynchronous and must not consume or delay these samples.
final class HeadlessGpuTimer {
    static func milliseconds(begin: UInt64, end: UInt64, periodNs: Double) -> Double? {
        guard end >= begin, end != 0, end != .max, begin != .max,
              periodNs.isFinite, periodNs > 0 else { return nil }
        let result = Double(end - begin) * periodNs / 1_000_000
        return result.isFinite ? result : nil
    }

    #if canImport(Metal) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    private struct Samples {
        let queries: MetalQuerySet
        let result: MTLBuffer

        init?(_ device: MTLDevice) {
            guard let queries = try? MetalQuerySet(device: device, kind: .timestamp, count: 2,
                                                   label: "Rune stepped draw"),
                  queries.capabilities.timestampStage,
                  let buffer = device.makeBuffer(length: 16, options: .storageModeShared) else { return nil }
            self.queries = queries
            self.result = buffer
        }

        func end(_ command: MTLCommandBuffer) throws -> Bool {
            try queries.writeTimestamp(1, into: command)
            guard let encoder = command.makeRuneBlitCommandEncoder() else { return false }
            defer { encoder.endEncoding() }
            try queries.resolve(first: 0, count: 2, to: result, offset: 0, usage: .queryResolve, on: encoder)
            return true
        }
    }

    private var samples: Samples?
    private var unsupported = false
    private var pending = false
    #elseif canImport(CRuneOffscreenGL) && !canImport(Metal)
    private let renderer: OffscreenGPURenderer
    private var timer: OpaquePointer?
    private var unsupported = false
    private var pending = false
    #endif

    init(_ renderer: OffscreenGPURenderer) {
        #if canImport(CRuneOffscreenGL) && !canImport(Metal)
        self.renderer = renderer
        #endif
    }

    /// Sample around the entire UI or compositor draw. The alpha, HDR,
    /// readback and sink-supplied commands follow the closing timestamp.
    func measure<T>(on commands: GpuFrameCommands, _ draw: () throws -> T) rethrows -> T {
        #if canImport(Metal) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
        let command = commands.commandBuffer
        if pending { samples = nil; pending = false }
        if samples == nil && !unsupported {
            samples = Samples(command.device)
            unsupported = samples == nil
        }
        guard let pair = samples else { return try draw() }
        do { try pair.queries.writeTimestamp(0, into: command) }
        catch { samples = nil; return try draw() }
        let result = try draw()
        pending = (try? pair.end(command)) == true
        if !pending { samples = nil }
        return result
        #elseif canImport(CRuneOffscreenGL) && !canImport(Metal)
        if pending { reset() }
        if timer == nil && !unsupported {
            timer = rune_gl_frame_timer_open(renderer.gl.resolver)
            unsupported = timer == nil
        }
        guard let timer, rune_gl_timer_begin(timer) != 0 else { return try draw() }
        do {
            let result = try draw()
            if rune_gl_timer_mark(timer, 0) != 0 {
                rune_gl_timer_end(timer)
                pending = true
            } else {
                reset()
            }
            return result
        } catch {
            reset()
            throw error
        }
        #else
        return try draw()
        #endif
    }

    /// Consume the pair only once its submission fence has completed.
    func read(_ commands: GpuFrameCommands) -> Double? {
        #if canImport(Metal)
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        if pending, let pair = samples {
            pending = false
            let ticks = pair.result.contents()
            let value = Self.milliseconds(
                begin: ticks.load(as: UInt64.self), end: ticks.load(fromByteOffset: 8, as: UInt64.self),
                periodNs: Double(pair.queries.timestampPeriod)
            )
            if value == nil { samples = nil }
            return value
        }
        #endif
        // Preserve Swift's command-buffer timings on devices without
        // encoder-boundary samples. No CPU duration stands in for GPU time.
        let start = commands.commandBuffer.gpuStartTime, end = commands.commandBuffer.gpuEndTime
        guard start > 0, start.isFinite, end >= start, end.isFinite else { return nil }
        let ms = (end - start) * 1_000
        return ms.isFinite ? ms : nil
        #elseif canImport(CRuneOffscreenGL)
        guard pending, let timer else { return nil }
        pending = false
        var start: UInt64 = 0, end: UInt64 = 0
        guard rune_gl_timer_read_ticks(timer, &start, &end) != 0 else {
            // A disjoint or failed query has no mapping to unmap. Retire it
            // and acquire fresh storage next time, never reuse stale ticks.
            reset()
            return nil
        }
        return Self.milliseconds(begin: start, end: end, periodNs: 1)
        #else
        return nil
        #endif
    }

    #if canImport(CRuneOffscreenGL) && !canImport(Metal)
    private func reset() {
        guard let timer else { return }
        self.timer = nil
        pending = false
        do {
            try renderer.context.makeCurrent()
            if renderer.gl.gpuTracker.isLost { rune_gl_timer_abandon(timer) }
            else { rune_gl_timer_close(timer) }
        } catch {
            rune_gl_timer_abandon(timer)
        }
    }

    deinit { reset() }
    #endif
}
