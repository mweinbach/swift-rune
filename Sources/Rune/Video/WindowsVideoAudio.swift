#if canImport(CRuneMedia)
import CRuneMedia
import Foundation

/// Confined to the decoder thread, including construction and destruction.
/// The WASAPI thread reads only the bounded PCM queue.
internal protocol WindowsAudioReader: AnyObject {
    var rate: UInt32 { get }
    var channels: UInt16 { get }
    func seek(to time: Double) throws
    func read() throws -> (pts: Double, samples: [Float])?
}

/// Video uses the device clock while sound is audible at normal speed. The
/// UI and decoder never wait for endpoint notifications or a hardware buffer.
internal final class WindowsVideoAudio: Sendable {
    typealias ReaderFactory = @Sendable () throws -> any WindowsAudioReader
    typealias SinkFactory = @Sendable (ValidatedAudioSpec) throws -> any AudioSinkDevice
    private let worker: Worker

    init(reader: @escaping ReaderFactory, sink: @escaping SinkFactory) {
        worker = Worker(reader: reader, sink: sink)
    }

    deinit { worker.stop() }

    func update(time: Double, playing: Bool, muted: Bool, rate: Double, volume: Float, seek: Bool) {
        let running = playing && abs(rate - 1) < 1e-6
        worker.update(position: time, gain: volume, active: running && !muted && volume > 0,
                      running: running, seek: seek)
    }

    struct Status: Sendable {
        var nudge: Double
        var draining: Bool
        var drained: Bool
        var failure: String?
    }
    func status() -> Status { worker.status() }

    /// Thread lifetime is independent from the owning Player. A stalled
    /// network read may return after disposal and must drop its sample.
    private final class Worker: @unchecked Sendable {
        let makeReader: ReaderFactory
        let makeSink: SinkFactory
        let condition = NSCondition()
        let wake = WindowsEndpointWake()
        let feed = VideoPlayout.Feed()
        var anchor: WindowsVideoState.Anchor?
        var readerClock: WindowsVideoState.Anchor?
        var readerEpoch: UInt64 = 0
        var openingSince: Double?
        var outputFailure: String?
        var pendingCorrection = 0.0
        var audioEnd: Double?
        var decodedEnd = false
        var terminalFailure: String?
        var format: ValidatedAudioSpec?
        var generation: UInt64 = 0
        var started = false
        var stopped = false

        init(reader: @escaping ReaderFactory, sink: @escaping SinkFactory) {
            makeReader = reader
            makeSink = sink
        }

        func update(position: Double, gain: Float, active: Bool, running: Bool, seek: Bool) {
            condition.lock()
            let launch = active && !started && !stopped
            started = started || launch
            let changed = (anchor != nil) != active
            let flush = seek || (active && (position < (feed.firstPTS ?? position) - 0.001 ||
                                             position > (audioEnd ?? position) + 0.1))
            if flush || changed {
                generation &+= 1
                feed.cursor = nil
                openingSince = nil
                outputFailure = nil
            }
            // A pause or short mute retains the device's unheard tail. An
            // explicit seek invalidates samples even if a read is in flight.
            if flush {
                readerEpoch &+= 1
                feed.flush()
                decodedEnd = false
                audioEnd = nil
            }
            feed.setGain(gain)
            pendingCorrection = 0
            readerClock = running ? .init(at: defaultAudioMonotonicNow(), pos: position, rate: 1) : nil
            anchor = active ? readerClock : nil
            condition.broadcast()
            condition.unlock()
            if changed || flush { wake.signal() }
            if launch {
                Thread.detachNewThread { [self] in decode() }
                Thread.detachNewThread { [self] in render() }
            }
        }

        func stop() {
            condition.lock()
            stopped = true
            anchor = nil
            wake.signal()
            condition.broadcast()
            condition.unlock()
        }

        func status() -> Status {
            condition.lock()
            defer { condition.unlock() }
            let correction = pendingCorrection
            pendingCorrection = 0
            let now = defaultAudioMonotonicNow()
            if let openingSince, now - openingSince > WindowsVideoState.wasapiStartupTimeoutSeconds {
                outputFailure = "opening sound output timed out"
                self.openingSince = nil
                generation &+= 1
                condition.broadcast()
            }
            let audible = anchor?.position(at: now)
            let open = audible != nil && terminalFailure == nil && outputFailure == nil
            let tail = (audioEnd ?? 0) > (audible ?? 0)
            return Status(nudge: correction, draining: open && tail,
                          drained: open && decodedEnd && !tail, failure: terminalFailure ?? outputFailure)
        }

        private func decode() {
            do {
                let reader = try makeReader()
                let spec = try AudioOutputSpec.new(format: .f32, sampleRate: reader.rate, channels: reader.channels)
                    .targetLatency(0.100).validate()
                let channels = Int(spec.channels), rate = Double(spec.sampleRate)
                condition.lock()
                format = spec
                condition.broadcast()
                condition.unlock()
                var seen: UInt64?
                while true {
                    condition.lock()
                    while !stopped {
                        guard let readerClock, !decodedEnd else { condition.wait(); continue }
                        let silent = anchor == nil || outputFailure != nil
                        if silent {
                            let before = readerClock.position(at: defaultAudioMonotonicNow()) - WindowsVideoState.muteMarginSeconds
                            feed.discard(before: before, channels: channels, rate: rate)
                        }
                        if !feed.isFull(channels: channels, rate: rate) { break }
                        if silent { _ = condition.wait(until: Date(timeIntervalSinceNow: 0.1)) }
                        else { condition.wait() }
                    }
                    guard !stopped, let readerClock else { condition.unlock(); return }
                    let current = readerEpoch
                    let target = max(0, readerClock.pos)
                    condition.unlock()
                    if seen != current {
                        if seen != nil || target > 0.001 { try reader.seek(to: target) }
                        seen = current
                    }
                    let chunk = try reader.read()
                    condition.lock()
                    if !stopped && current == readerEpoch {
                        if let chunk {
                            let end = feed.pushPCM(pts: chunk.pts, samples: chunk.samples, channels: channels,
                                                   rate: rate, skipBefore: target)
                            if let end { audioEnd = max(audioEnd ?? end, end) }
                        } else {
                            decodedEnd = true
                        }
                        condition.broadcast()
                    }
                    condition.unlock()
                }
            } catch {
                condition.lock()
                terminalFailure = String(describing: error)
                condition.broadcast()
                condition.unlock()
            }
        }

        private func startup() -> ValidatedAudioSpec? {
            condition.lock()
            defer { condition.unlock() }
            while !stopped && terminalFailure == nil && format == nil { condition.wait() }
            return stopped ? nil : format
        }

        private func render() {
            guard let format = startup() else { return }
            let rate = Double(format.sampleRate), channels = Int(format.channels)
            let render = VideoPlayout.Render(channels: channels, rate: rate)
            var sink: (any AudioSinkDevice)?
            var scratch = [Float]()
            var seen: UInt64?
            var written: UInt64 = 0
            var since: Double?
            var initialAttempt = true
            var drift = VideoPlayout.Drift()
            var recovery = WindowsEndpointRecovery()
            var epoch = WindowsStreamEpoch()
            var lastFlush: UInt64?
            wake.start()
            defer { wake.finish() }

            func nowMS() -> UInt64 { UInt64(defaultAudioMonotonicNow() * 1_000) }

            func waitDisconnected(_ milliseconds: UInt32, generation current: UInt64) {
                condition.lock()
                if let anchor, current == generation {
                    let position = anchor.position(at: defaultAudioMonotonicNow())
                    if epoch.prune(feed, at: position, channels: channels, rate: rate) != 0 {
                        condition.broadcast()
                    }
                }
                let waiting = current == generation && !stopped
                condition.unlock()
                if waiting { wake.wait(milliseconds) }
            }

            func reset(fade: Bool) {
                if let sink, written != 0 {
                    #if os(Windows)
                    if let endpoint = sink as? WindowsAudioSink {
                        if recovery.mayFade(broken: !fade, changed: endpoint.changed) {
                            endpoint.fadeOutAndStop()
                        }
                    } else {
                        _ = sink.flush()
                    }
                    #else
                    if recovery.mayFade(broken: !fade, changed: false) { render.fadeOut(to: sink) }
                    _ = sink.flush()
                    #endif
                }
                _ = wake.takeAvailable()
                sink = nil
                written = 0
                since = nil
                drift.reset()
                render.resetForStart()
                condition.lock()
                epoch.setAttached(false, at: anchor?.position(at: defaultAudioMonotonicNow()))
                pendingCorrection = 0
                feed.cursor = nil
                condition.broadcast()
                condition.unlock()
            }
            defer { reset(fade: true) }

            while true {
                condition.lock()
                if stopped || terminalFailure != nil { condition.unlock(); return }
                let current = generation
                if seen != current {
                    let flush = feed.flushGeneration
                    condition.unlock()
                    reset(fade: true)
                    if flush != lastFlush { epoch.flush() }
                    lastFlush = flush
                    seen = current
                    continue
                }
                if anchor == nil || outputFailure != nil || (decodedEnd && (audioEnd ?? 0) <= (anchor?.position(at: defaultAudioMonotonicNow()) ?? 0)) {
                    if sink != nil {
                        condition.unlock()
                        reset(fade: true)
                    } else {
                        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(WindowsEndpointRecovery.stoppedWait) / 1_000))
                        condition.unlock()
                    }
                    continue
                }
                if feed.samples == 0 && written == 0 {
                    condition.wait()
                    condition.unlock()
                    continue
                }
                condition.unlock()

                if sink == nil {
                    let delay = recovery.waitBeforeOpen(at: nowMS(), notified: wake.takeAvailable())
                    if delay != 0 {
                        waitDisconnected(delay, generation: current)
                        continue
                    }
                    condition.lock()
                    if initialAttempt && generation == current { openingSince = defaultAudioMonotonicNow() }
                    condition.unlock()
                    do {
                        let endpoint = try makeSink(format)
                        condition.lock()
                        openingSince = nil
                        let accepted = !stopped && current == generation && outputFailure == nil
                        if accepted { epoch.setAttached(true, at: anchor?.position(at: defaultAudioMonotonicNow())) }
                        condition.unlock()
                        guard accepted else { continue }
                        initialAttempt = false
                        recovery.opened()
                        sink = endpoint
                    } catch {
                        // Missing hardware or a restarting Windows Audio service is
                        // recoverable even if this was our very first open.
                        let kind = (error as? WasapiErrorKind) ?? .other
                        condition.lock()
                        openingSince = nil
                        let accepted = !stopped && generation == current && outputFailure == nil
                        if accepted && initialAttempt && !kind.requiresRebind {
                            outputFailure = String(describing: error)
                        }
                        let retry = accepted && outputFailure == nil
                        condition.broadcast()
                        condition.unlock()
                        guard retry else { continue }
                        initialAttempt = false
                        waitDisconnected(recovery.failed(kind, at: nowMS()), generation: current)
                        continue
                    }
                }
                guard let output = sink else { continue }
                let owner = epoch.id
                do {
                    var noSpaceFault = WindowsEndpointRecovery.Fault.noSpace
                    #if os(Windows)
                    if let native = output as? WindowsAudioSink {
                        if native.changed {
                            recovery.deviceSwitched(at: nowMS())
                            reset(fade: false)
                            continue
                        }
                        if written > 0 {
                            switch native.waitForBuffer(wake) {
                            case .control: continue
                            case .timedOut: noSpaceFault = .stalledTimeout
                            case .ready: break
                            case .failed: throw WindowsEndpointRecovery.Fault.endpoint(.deviceInvalidated)
                            }
                        }
                    }
                    #endif
                    let free = min(try output.availableFrames().get() ?? format.quantumFrames, format.capacityFrames)
                    guard free > 0 else { throw noSpaceFault }
                    let padding = UInt32(clamping: try output.latencyFrames().get())
                    let delay: Double
                    #if os(Windows)
                    if let native = output as? WindowsAudioSink {
                        delay = native.videoWait(rate: rate, padding: padding, written: written, bias: drift.bias)
                    } else {
                        delay = Double(padding) / rate
                    }
                    #else
                    delay = Double(padding) / rate
                    #endif
                    if scratch.count != free * channels { scratch = [Float](repeating: 0, count: free * channels) }
                    condition.lock()
                    guard !stopped, let clock = anchor, current == generation else { condition.unlock(); continue }
                    let now = defaultAudioMonotonicNow()
                    let offset = scratch.withUnsafeMutableBufferPointer {
                        feed.fill($0, render: render, want: clock.position(at: now + delay), heard: clock.position(at: now))
                    }
                    condition.broadcast()
                    condition.unlock()
                    let submitted = try scratch.withUnsafeBytes { try output.write($0.bindMemory(to: UInt8.self)).get() }
                    guard submitted == free else { throw WindowsEndpointRecovery.Fault.rejectedWrite }
                    recovery.committed()
                    written &+= UInt64(submitted)
                    if since == nil { since = now }
                    if let correction = drift.observe(offset, sinceStart: since.map { now - $0 }) {
                        condition.lock()
                        if current == generation && anchor == clock && epoch.allowsNudge(owner) {
                            anchor?.pos += correction
                            readerClock?.pos += correction
                            pendingCorrection += correction
                        }
                        condition.unlock()
                    }
                } catch {
                    var fault = (error as? WindowsEndpointRecovery.Fault) ?? .endpoint(.other)
                    if case AudioSinkError.rebind = error { fault = .endpoint(.deviceInvalidated) }
                    #if os(Windows)
                    if let endpoint = output as? WindowsAudioSink {
                        if endpoint.changed {
                            recovery.deviceSwitched(at: nowMS())
                            reset(fade: false)
                            continue
                        }
                        if endpoint.failureKind.requiresRebind { fault = .endpoint(endpoint.failureKind) }
                    }
                    #endif
                    switch recovery.handle(fault, at: nowMS()) {
                    case .detach: reset(fade: false)
                    case .wait(let ms): if ms > 0 { wake.wait(ms) }
                    }
                }
            }
        }
    }
}

#if os(Windows)
extension WindowsVideoAudio {
    convenience init(source: DesktopMediaSource, target: WindowsMediaSource) {
        self.init(reader: { try MediaFoundationReader(source: source, target: target) },
                  sink: { try WindowsAudioSink.video($0) })
    }
}

private final class MediaFoundationReader: WindowsAudioReader {
    let rate: UInt32
    let channels: UInt16
    private let handle: OpaquePointer
    private var error = [CChar](repeating: 0, count: 256)

    init(source: DesktopMediaSource, target: WindowsMediaSource) throws {
        var hz: UInt32 = 0, count: UInt16 = 0
        var diagnostic = [CChar](repeating: 0, count: 256)
        let value = source.withByteSource { bytes in
            diagnostic.withUnsafeMutableBufferPointer {
                rune_mf_audio_open(target.location, target.container, bytes, &hz, &count, $0.baseAddress, $0.count)
            }
        }
        guard let value else { throw Self.failure(diagnostic) }
        handle = value
        channels = count
        rate = hz
    }
    deinit { rune_mf_audio_close(handle) }

    private static func failure(_ error: [CChar]) -> NativeSurfaceError {
        .importFailed(String(decoding: error.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    }

    func seek(to time: Double) throws {
        let result = error.withUnsafeMutableBufferPointer {
            rune_mf_audio_seek(handle, time, $0.baseAddress, $0.count)
        }
        if result == 0 { throw Self.failure(error) }
    }

    private struct Block {
        var pts = 0.0
        var samples: [Float] = []
    }

    func read() throws -> (pts: Double, samples: [Float])? {
        var block = Block()
        let result = error.withUnsafeMutableBufferPointer { message in
            rune_mf_audio_read(handle, { opaque, pts, bytes, count in
                guard let opaque, let bytes, pts.isFinite, count > 0, count % 4 == 0 else { return 0 }
                let value = opaque.assumingMemoryBound(to: Block.self)
                value.pointee.pts = pts
                // The decoder's buffer may have less than Float alignment.
                value.pointee.samples = Array(unsafeUninitializedCapacity: count / 4) { buffer, initialized in
                    UnsafeMutableRawBufferPointer(buffer).copyMemory(from: .init(start: bytes, count: count))
                    initialized = count / 4
                }
                return 1
            }, &block, message.baseAddress, message.count)
        }
        if result < 0 { throw Self.failure(error) }
        return result == 0 ? nil : (block.pts, block.samples)
    }
}
#endif
#endif
