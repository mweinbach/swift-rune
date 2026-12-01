import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Streaming Animated GIF / WebP / APNG (`crates/rune-image/src/animated/{mod,scan,stream,worker}.rs`)

/// Lightweight O(N) frame-timing scanners for GIF, WebP, and APNG without pixel decompression
/// (`crates/rune-image/src/animated/scan.rs`).
public enum AnimationScanner: Sendable {
    public enum Format: String, Sendable, Equatable {
        case gif
        case webp
        case png
    }

    public static func sniff(_ data: Data) -> Format? {
        let b = Array(data.prefix(12))
        if b.count >= 4 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38 {
            return .gif
        }
        if b.count >= 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
            && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
            return .webp
        }
        if b.count >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4e && b[3] == 0x47
            && b[4] == 0x0d && b[5] == 0x0a && b[6] == 0x1a && b[7] == 0x0a {
            return .png
        }
        return nil
    }

    /// Browser timing rule: non-finite or delays <= 10 ms display for 100 ms (`scan.rs`, `25ba6d944`).
    public static func frameDurationSeconds(ms: Double) -> Double {
        (!ms.isFinite || ms <= 10.0) ? 0.1 : (ms / 1000.0)
    }

    /// Computes `(frameIndex, nextChangeSeconds)` at `t` seconds after start (`animated::at_ends`).
    public static func frameAt(ends: [Double], plays: UInt32?, at t: Double) -> (index: Int, next: Double?) {
        guard !ends.isEmpty else { return (0, nil) }
        let last = ends.count - 1
        let period = ends[last]
        guard period.isFinite && period > 0 else { return (0, nil) }
        let clampedT = t.isFinite ? max(0.0, t) : 0.0
        let play = (clampedT / period).rounded(.down)
        if let plays, play >= Double(plays) {
            return (last, nil)
        }
        let within = clampedT - play * period
        var lo = 0, hi = last
        while lo < hi {
            let mid = (lo + hi) / 2
            if ends[mid] <= within { lo = mid + 1 } else { hi = mid }
        }
        let i = min(lo, last)
        return (i, play * period + ends[i])
    }

    /// Scans a GIF's block structure for cumulative frame end times without LZW decompression.
    public static func scanGifEnds(_ data: Data) -> [Double]? {
        let bytes = Array(data)
        guard bytes.count >= 13,
              (bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8))) else {
            return nil
        }
        let packed = bytes[10]
        var pos = 13
        if (packed & 0x80) != 0 {
            let gctLen = 3 << (Int(packed & 0x07) + 1)
            pos += gctLen
            guard pos <= bytes.count else { return nil }
        }
        var ends: [Double] = []
        var elapsed = 0.0
        var pendingDelayMs: Double?
        while pos < bytes.count {
            let tag = bytes[pos]
            if tag == 0x3b { break }
            if tag == 0x21 {
                pos += 1
                guard pos < bytes.count else { return nil }
                let label = bytes[pos]
                pos += 1
                if label == 0xf9 {
                    guard pos < bytes.count else { return nil }
                    let blockSize = Int(bytes[pos])
                    if blockSize >= 4 && pos + 1 + blockSize <= bytes.count {
                        let delayCS = UInt16(bytes[pos + 2]) | (UInt16(bytes[pos + 3]) << 8)
                        pendingDelayMs = Double(delayCS) * 10.0
                    }
                }
                pos = skipGifSubBlocks(bytes, pos: pos)
            } else if tag == 0x2c {
                guard pos + 10 <= bytes.count else { break }
                let imgPacked = bytes[pos + 9]
                pos += 10
                if (imgPacked & 0x80) != 0 {
                    let lctLen = 3 << (Int(imgPacked & 0x07) + 1)
                    pos += lctLen
                    if pos >= bytes.count { break }
                }
                if pos >= bytes.count { break }
                pos += 1
                pos = skipGifSubBlocks(bytes, pos: pos)
                let ms = pendingDelayMs ?? 0.0
                pendingDelayMs = nil
                elapsed += frameDurationSeconds(ms: ms)
                ends.append(elapsed)
            } else if tag == 0x00 {
                pos += 1
            } else {
                break
            }
        }
        return ends
    }

    private static func skipGifSubBlocks(_ bytes: [UInt8], pos start: Int) -> Int {
        var pos = start
        while pos < bytes.count {
            let len = Int(bytes[pos])
            pos += 1
            if len == 0 { return pos }
            pos += len
            if pos >= bytes.count { return bytes.count }
        }
        return bytes.count
    }

    /// Scans an animated WebP's RIFF `ANMF` chunks for cumulative frame end times without decoding VP8/VP8L.
    public static func scanWebpEnds(_ data: Data) -> [Double]? {
        let bytes = Array(data)
        guard bytes.count >= 12,
              bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
              bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 else {
            return nil
        }
        var pos = 12
        var ends: [Double] = []
        var elapsed = 0.0
        while pos + 8 <= bytes.count {
            let len = Int(UInt32(bytes[pos + 4]) | (UInt32(bytes[pos + 5]) << 8) | (UInt32(bytes[pos + 6]) << 16) | (UInt32(bytes[pos + 7]) << 24))
            let dataStart = pos + 8
            let (dataEnd, ov) = dataStart.addingReportingOverflow(len)
            guard !ov && dataEnd <= bytes.count else { break }
            if bytes[pos] == 0x41 && bytes[pos + 1] == 0x4e && bytes[pos + 2] == 0x4d && bytes[pos + 3] == 0x46 && len >= 16 {
                let durMs = UInt32(bytes[dataStart + 12]) | (UInt32(bytes[dataStart + 13]) << 8) | (UInt32(bytes[dataStart + 14]) << 16)
                elapsed += frameDurationSeconds(ms: Double(durMs))
                ends.append(elapsed)
            }
            let (next, ov2) = dataEnd.addingReportingOverflow(len & 1)
            guard !ov2 else { break }
            pos = next
        }
        return ends
    }

    /// Scans an APNG's `fcTL` chunks for cumulative frame end times without decompressing IDAT/fdAT.
    public static func scanApngEnds(_ data: Data) -> [Double]? {
        let bytes = Array(data)
        guard bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) else {
            return nil
        }
        var pos = 8
        var ends: [Double] = []
        var elapsed = 0.0
        while pos + 12 <= bytes.count {
            let len = Int((UInt32(bytes[pos]) << 24) | (UInt32(bytes[pos + 1]) << 16) | (UInt32(bytes[pos + 2]) << 8) | UInt32(bytes[pos + 3]))
            let dataStart = pos + 8
            let (dataEnd, ov1) = dataStart.addingReportingOverflow(len)
            let (next, ov2) = dataEnd.addingReportingOverflow(4)
            guard !ov1 && !ov2 && next <= bytes.count else { break }
            if bytes[pos + 4] == 0x66 && bytes[pos + 5] == 0x63 && bytes[pos + 6] == 0x54 && bytes[pos + 7] == 0x4c && len == 26 {
                let num = UInt16(bytes[dataStart + 20]) << 8 | UInt16(bytes[dataStart + 21])
                let den = UInt16(bytes[dataStart + 22]) << 8 | UInt16(bytes[dataStart + 23])
                let denom = den == 0 ? 100.0 : Double(den)
                let ms = Double(num) * 1000.0 / denom
                elapsed += frameDurationSeconds(ms: ms)
                ends.append(elapsed)
            } else if bytes[pos + 4] == 0x49 && bytes[pos + 5] == 0x45 && bytes[pos + 6] == 0x4e && bytes[pos + 7] == 0x44 {
                break
            }
            pos = next
        }
        return ends
    }

    public static func scanEnds(_ data: Data, format: Format) -> [Double]? {
        switch format {
        case .gif: return scanGifEnds(data)
        case .webp: return scanWebpEnds(data)
        case .png: return scanApngEnds(data)
        }
    }
}

// MARK: - Pure Deterministic Stream Slot State Machine (`crates/rune-image/src/animated/stream.rs`)

/// Pure, deterministic state machine for one streamed animation's bounded 2-frame store (`SlotState`).
public struct StreamAnimationSlotState: Sendable {
    public struct DecodedFrame: Sendable {
        public let index: Int
        public let mips: [ImageMipLevel]
        public init(index: Int, mips: [ImageMipLevel]) {
            self.index = index
            self.mips = mips
        }
    }

    public struct PendingTarget: Sendable, Equatable {
        public let target: Int
        public let wake: Bool
        public init(target: Int, wake: Bool) {
            self.target = target
            self.wake = wake
        }
    }

    public enum Phase: Sendable, Equatable {
        case idle
        case requested(target: Int, wake: Bool)
        case decoding(target: Int, wake: Bool, pending: PendingTarget?)
    }

    public enum FinishOutcome: Sendable {
        case frame(index: Int, mips: [ImageMipLevel], reachedTarget: Bool)
        case failed(failedIndex: Int)
    }

    public enum Event: Sendable {
        case request(target: Int, wake: Bool)
        case finish(generation: UInt64, outcome: FinishOutcome)
        case trim
    }

    public enum BeginDecision: Sendable, Equatable {
        case skip
        case decode(target: Int)
    }

    public enum Effect: Sendable, Equatable {
        case enqueue(generation: UInt64)
        case release(beforeGeneration: UInt64)
        case notify
    }

    public enum SelectedFrame: Sendable {
        case first
        case streamed(index: Int, mips: [ImageMipLevel])
    }

    public enum Snapshot: Sendable {
        case exact([ImageMipLevel])
        case fallback(actualFrame: Int, mips: [ImageMipLevel]?)
    }

    public private(set) var generation: UInt64 = 0
    public private(set) var validFrames: Int
    public private(set) var shown: DecodedFrame?
    public private(set) var next: DecodedFrame?
    public private(set) var phase: Phase = .idle

    public init(totalFrames: Int) {
        self.validFrames = max(1, totalFrames)
    }

    public var heldIndices: (shown: Int?, next: Int?) {
        (shown?.index, next?.index)
    }

    public static func isStrictlyBetween(shown: Int, candidate: Int, target: Int, len: Int) -> Bool {
        guard len >= 2, shown >= 0, shown < len, candidate >= 0, candidate < len, target >= 0, target < len else {
            return false
        }
        let toCand = (candidate + len - shown) % len
        let toTarget = (target + len - shown) % len
        return toCand > 0 && toCand < toTarget
    }

    private func hasFrame(_ index: Int) -> Bool {
        index == 0 || shown?.index == index || next?.index == index
    }

    public mutating func step(_ event: Event) -> [Effect] {
        switch event {
        case .request(let target, let wake):
            guard target > 0 && target < validFrames && !hasFrame(target) else {
                return []
            }
            switch phase {
            case .idle:
                phase = .requested(target: target, wake: wake)
                return [.enqueue(generation: generation)]
            case .requested(let curTarget, let curWake):
                let newWake = curTarget == target ? (curWake || wake) : wake
                phase = .requested(target: target, wake: newWake)
                return []
            case .decoding(let curTarget, let curWake, let pending):
                if target == curTarget {
                    phase = .decoding(target: curTarget, wake: curWake || wake, pending: nil)
                } else {
                    let pWake = (pending?.target == target) ? (pending!.wake || wake) : wake
                    phase = .decoding(target: curTarget, wake: curWake, pending: PendingTarget(target: target, wake: pWake))
                }
                return []
            }

        case .finish(let gen, let outcome):
            guard gen == generation, case .decoding(let target, let wake, let pending) = phase else {
                return []
            }
            switch outcome {
            case .frame(let index, let mips, let reachedTarget):
                if index > 0 && index < validFrames {
                    next = DecodedFrame(index: index, mips: mips)
                }
                let shownIdx = shown?.index ?? 0
                if let p = pending {
                    if p.target > 0 && p.target < validFrames && !hasFrame(p.target) {
                        phase = .requested(target: p.target, wake: p.wake)
                        var fx: [Effect] = [.enqueue(generation: generation)]
                        if (wake || p.wake) && Self.isStrictlyBetween(shown: shownIdx, candidate: index, target: p.target, len: validFrames) {
                            fx.append(.notify)
                        }
                        return fx
                    } else {
                        phase = .idle
                        return (wake || p.wake) ? [.notify] : []
                    }
                } else if reachedTarget {
                    phase = .idle
                    return wake ? [.notify] : []
                } else {
                    phase = .requested(target: target, wake: wake)
                    var fx: [Effect] = [.enqueue(generation: generation)]
                    if wake && Self.isStrictlyBetween(shown: shownIdx, candidate: index, target: target, len: validFrames) {
                        fx.append(.notify)
                    }
                    return fx
                }

            case .failed(let failedIndex):
                validFrames = min(validFrames, max(1, failedIndex))
                if let s = shown, s.index >= validFrames { shown = nil }
                if let n = next, n.index >= validFrames { next = nil }
                if let p = pending, p.target > 0 && p.target < validFrames && !hasFrame(p.target) {
                    phase = .requested(target: p.target, wake: p.wake)
                    var fx: [Effect] = [.enqueue(generation: generation)]
                    if wake { fx.append(.notify) }
                    return fx
                } else {
                    phase = .idle
                    return (wake || (pending?.wake ?? false)) ? [.notify] : []
                }
            }

        case .trim:
            shown = nil
            next = nil
            generation &+= 1
            phase = .idle
            return [.release(beforeGeneration: generation)]
        }
    }

    public mutating func begin(generation gen: UInt64) -> BeginDecision {
        guard gen == generation else { return .skip }
        switch phase {
        case .requested(let target, let wake):
            if target == 0 || target >= validFrames || hasFrame(target) {
                phase = .idle
                return .skip
            } else {
                phase = .decoding(target: target, wake: wake, pending: nil)
                return .decode(target: target)
            }
        case .idle, .decoding:
            return .skip
        }
    }

    public mutating func select(target: Int, nextFrame: Int?) -> (SelectedFrame, [Effect]) {
        if target == 0 {
            if let prev = shown {
                shown = nil
                if nextFrame == prev.index && next == nil {
                    next = prev
                }
            }
            let fx = (nextFrame.flatMap { $0 > 0 ? $0 : nil }).map { step(.request(target: $0, wake: false)) } ?? []
            return (.first, fx)
        }
        if let s = shown, s.index == target {
            let fx = (nextFrame.flatMap { $0 > 0 ? $0 : nil }).map { step(.request(target: $0, wake: false)) } ?? []
            return (.streamed(index: target, mips: s.mips), fx)
        }
        if let n = next, n.index == target {
            next = nil
            shown = n
            let fx = (nextFrame.flatMap { $0 > 0 ? $0 : nil }).map { step(.request(target: $0, wake: false)) } ?? []
            return (.streamed(index: target, mips: n.mips), fx)
        }
        let shownIdx = shown?.index ?? 0
        if let n = next, Self.isStrictlyBetween(shown: shownIdx, candidate: n.index, target: target, len: validFrames) {
            shown = n
            next = nil
        }
        let fx = step(.request(target: target, wake: true))
        if let s = shown {
            return (.streamed(index: s.index, mips: s.mips), fx)
        }
        return (.first, fx)
    }

    public var decodedBytes: Int {
        let sBytes = shown?.mips.reduce(0) { $0 + $1.rgba.count } ?? 0
        let nBytes = next?.mips.reduce(0) { $0 + $1.rgba.count } ?? 0
        return sBytes + nBytes
    }

    public func snapshotOrFallback(frame: Int) -> Snapshot {
        if let s = shown, s.index == frame { return .exact(s.mips) }
        if let n = next, n.index == frame { return .exact(n.mips) }
        if let s = shown { return .fallback(actualFrame: s.index, mips: s.mips) }
        return .fallback(actualFrame: 0, mips: nil)
    }
}

// MARK: - Shared StreamAnimationMotion Handle

/// Shared handle for a memory-bounded streamed animation (`crates/rune-image/src/animated/stream.rs`).
public final class StreamAnimationMotion: @unchecked Sendable {
    private static let idLock = NSLock()
    private nonisolated(unsafe) static var nextIDValue: UInt64 = 1

    public let id: UInt64
    public let format: AnimationScanner.Format
    public let encodedBytes: Data
    public let maxPx: UInt32?
    public let limits: ImageLimits
    public let iccTransform: ImageICCTransform?
    public let ends: [Double]
    public let plays: UInt32?

    private let lock = NSLock()
    private var slot: StreamAnimationSlotState
    private var notifyCallback: (@Sendable () throws -> Void)?

    public init(
        format: AnimationScanner.Format,
        encodedBytes: Data,
        maxPx: UInt32?,
        limits: ImageLimits,
        iccTransform: ImageICCTransform?,
        ends: [Double],
        plays: UInt32?
    ) {
        self.id = Self.idLock.withLock {
            let v = Self.nextIDValue
            Self.nextIDValue &+= 1
            return v
        }
        self.format = format
        self.encodedBytes = encodedBytes
        self.maxPx = maxPx
        self.limits = limits
        self.iccTransform = iccTransform
        self.ends = ends
        self.plays = plays
        self.slot = StreamAnimationSlotState(totalFrames: ends.count)
    }

    public func attachNotifier(_ callback: @escaping @Sendable () -> Void) {
        let old = lock.withLock { () -> (@Sendable () throws -> Void)? in
            let prev = notifyCallback
            notifyCallback = { callback() }
            return prev
        }
        withExtendedLifetime(old) {}
    }

    /// Test seam allowing a throwing notifier to verify worker/engine isolation (`worker.rs`, r573).
    internal func attachThrowingNotifier(_ callback: @escaping @Sendable () throws -> Void) {
        let old = lock.withLock { () -> (@Sendable () throws -> Void)? in
            let prev = notifyCallback
            notifyCallback = callback
            return prev
        }
        withExtendedLifetime(old) {}
    }

    public func notify() {
        let cb = lock.withLock { notifyCallback }
        if let cb {
            try? cb()
        }
    }

    internal func isGeneration(_ generation: UInt64) -> Bool {
        lock.withLock { slot.generation == generation }
    }

    internal func begin(generation: UInt64) -> StreamAnimationSlotState.BeginDecision {
        lock.withLock { slot.begin(generation: generation) }
    }

    internal func finish(generation: UInt64, outcome: StreamAnimationSlotState.FinishOutcome) -> [StreamAnimationSlotState.Effect] {
        lock.withLock { slot.step(.finish(generation: generation, outcome: outcome)) }
    }

    /// Selects the frame to show at animation time `t` seconds after start and dispatches decode/prefetch.
    public func select(at t: Double) -> (index: Int, nextChange: Double?, mips: [ImageMipLevel]?) {
        let (selected, change, effects): (StreamAnimationSlotState.SelectedFrame, Double?, [StreamAnimationSlotState.Effect]) = lock.withLock {
            let valid = min(slot.validFrames, ends.count)
            if valid <= 1 {
                let (sel, fx) = slot.select(target: 0, nextFrame: nil)
                return (sel, nil, fx)
            } else {
                let (target, nextTime) = AnimationScanner.frameAt(ends: Array(ends.prefix(valid)), plays: plays, at: t)
                let nextFrame = nextTime != nil ? (target + 1) % valid : nil
                let (sel, fx) = slot.select(target: target, nextFrame: nextFrame)
                return (sel, nextTime, fx)
            }
        }
        for effect in effects {
            switch effect {
            case .enqueue(let generation):
                StreamAnimationWorker.enqueue(stream: self, generation: generation)
            case .release(let beforeGeneration):
                StreamAnimationWorker.releaseIfRunning(id: id, beforeGeneration: beforeGeneration)
            case .notify:
                notify()
            }
        }
        switch selected {
        case .first:
            return (0, change, nil)
        case .streamed(let index, let mips):
            return (index, change, mips)
        }
    }

    public func trim() {
        let effects = lock.withLock { slot.step(.trim) }
        for effect in effects {
            if case .release(let beforeGeneration) = effect {
                StreamAnimationWorker.releaseIfRunning(id: id, beforeGeneration: beforeGeneration)
            }
        }
    }

    /// CPU bytes retained beyond frame 0: encoded bytes + up to two currently decoded frames (`shown` and `next`).
    public var decodedBytes: Int {
        let held = lock.withLock { slot.decodedBytes }
        return encodedBytes.count + held
    }

    public func snapshotOrFallback(frame: Int) -> StreamAnimationSlotState.Snapshot {
        lock.withLock { slot.snapshotOrFallback(frame: frame) }
    }

    internal var debugState: (generation: UInt64, validFrames: Int, phase: StreamAnimationSlotState.Phase, shown: Int?, next: Int?) {
        lock.withLock {
            let (s, n) = slot.heldIndices
            return (slot.generation, slot.validFrames, slot.phase, s, n)
        }
    }

    internal func stepForTest(_ event: StreamAnimationSlotState.Event) -> [StreamAnimationSlotState.Effect] {
        lock.withLock { slot.step(event) }
    }

    deinit {
        StreamAnimationWorker.releaseIfRunning(id: id, beforeGeneration: UInt64.max)
    }
}

// MARK: - Bounded LRU Animation Decoder Worker (`crates/rune-image/src/animated/worker.rs`)

public protocol AnimationFrameCursor {
    associatedtype RawFrame
    mutating func nextRaw() throws -> RawFrame?
    func finishRaw(stream: StreamAnimationMotion, raw: RawFrame) throws -> [ImageMipLevel]
    var retainedBytes: Int { get }
}

public protocol AnimationFrameSource {
    associatedtype Cursor: AnimationFrameCursor
    func open(stream: StreamAnimationMotion) throws -> Cursor
}

/// Single-threaded command processor owning open animation decoders with bounded count & bytes (`WorkerEngine`).
public final class AnimationWorkerEngine<Source: AnimationFrameSource> {
    public enum Command: Sendable {
        case decode(stream: StreamAnimationMotion, generation: UInt64)
        case release(id: UInt64, beforeGeneration: UInt64)
    }

    private struct ActiveDecoder {
        var generation: UInt64
        var nextIndex: Int
        var cursor: Source.Cursor
        var bytes: Int
        var lastUsed: UInt64
    }

    public static var contendedTurnFrames: Int { 4 }
    public static var maxDecoders: Int { 32 }
    public static var maxDecoderBytes: Int { 128 * 1024 * 1024 }

    private let source: Source
    private var decoders: [UInt64: ActiveDecoder] = [:]
    private var totalBytes: Int = 0
    private var uses: UInt64 = 0

    public init(source: Source) {
        self.source = source
    }

    public func hasDecoder(id: UInt64) -> Bool {
        decoders[id] != nil
    }

    public var decoderLoad: (count: Int, bytes: Int) {
        (decoders.count, totalBytes)
    }

    public func decoderNextIndex(id: UInt64) -> Int? {
        decoders[id]?.nextIndex
    }

    private func removeDecoder(id: UInt64) {
        if let removed = decoders.removeValue(forKey: id) {
            totalBytes -= removed.bytes
        }
    }

    private func releaseOlder(id: UInt64, beforeGeneration: UInt64) {
        if let dec = decoders[id], dec.generation < beforeGeneration {
            removeDecoder(id: id)
        }
    }

    private func insertDecoder(id: UInt64, generation: UInt64, cursor: Source.Cursor) {
        let bytes = cursor.retainedBytes
        while decoders.count >= Self.maxDecoders
            || (!decoders.isEmpty && totalBytes + bytes > Self.maxDecoderBytes) {
            guard let lru = decoders.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else { break }
            removeDecoder(id: lru)
        }
        uses &+= 1
        totalBytes += bytes
        decoders[id] = ActiveDecoder(generation: generation, nextIndex: 0, cursor: cursor, bytes: bytes, lastUsed: uses)
    }

    public func handle(
        _ cmd: Command,
        hasWaiters: () -> Bool,
        requeue: (Command) -> Void
    ) {
        switch cmd {
        case .release(let id, let beforeGeneration):
            releaseOlder(id: id, beforeGeneration: beforeGeneration)
        case .decode(let stream, let generation):
            guard case .decode(let target) = stream.begin(generation: generation) else {
                return
            }
            let outcome = decodeTurn(stream: stream, generation: generation, target: target, hasWaiters: hasWaiters)
            let effects = stream.finish(generation: generation, outcome: outcome)
            var shouldNotify = false
            for effect in effects {
                switch effect {
                case .enqueue(let gen):
                    requeue(.decode(stream: stream, generation: gen))
                case .release(let beforeGen):
                    releaseOlder(id: stream.id, beforeGeneration: beforeGen)
                case .notify:
                    shouldNotify = true
                }
            }
            if shouldNotify {
                stream.notify()
            }
        }
    }

    private func decodeTurn(
        stream: StreamAnimationMotion,
        generation: UInt64,
        target: Int,
        hasWaiters: () -> Bool
    ) -> StreamAnimationSlotState.FinishOutcome {
        var needOpen = true
        if var dec = decoders[stream.id], dec.nextIndex <= target {
            dec.generation = generation
            uses &+= 1
            dec.lastUsed = uses
            decoders[stream.id] = dec
            needOpen = false
        }
        if needOpen {
            removeDecoder(id: stream.id)
            guard let cursor = try? source.open(stream: stream) else {
                return .failed(failedIndex: 1)
            }
            insertDecoder(id: stream.id, generation: generation, cursor: cursor)
        }

        var steps = 0
        var lastRaw: (Int, Source.Cursor.RawFrame)?
        while true {
            guard var dec = decoders[stream.id] else {
                return .failed(failedIndex: target)
            }
            if dec.nextIndex > target {
                break
            }
            if steps >= Self.contendedTurnFrames && hasWaiters() {
                break
            }
            if !stream.isGeneration(generation) {
                return .failed(failedIndex: Int.max)
            }
            let currentIdx = dec.nextIndex
            do {
                if let raw = try dec.cursor.nextRaw() {
                    dec.nextIndex += 1
                    decoders[stream.id] = dec
                    steps += 1
                    lastRaw = (currentIdx, raw)
                } else {
                    removeDecoder(id: stream.id)
                    return .failed(failedIndex: currentIdx)
                }
            } catch {
                removeDecoder(id: stream.id)
                return .failed(failedIndex: currentIdx)
            }
        }

        guard let (index, raw) = lastRaw, let dec = decoders[stream.id] else {
            return .failed(failedIndex: target)
        }
        let reachedTarget = index == target
        do {
            let mips = try dec.cursor.finishRaw(stream: stream, raw: raw)
            return .frame(index: index, mips: mips, reachedTarget: reachedTarget)
        } catch {
            removeDecoder(id: stream.id)
            return .failed(failedIndex: index)
        }
    }
}

/// Real frame cursor backed by O(1)-frame `CGImageSource` on Apple platforms, or eager fallback
/// with `streamAnimationsOver` cleared on non-ImageIO platforms.
#if canImport(ImageIO) && canImport(CoreGraphics)
private struct RealAnimationCursor: AnimationFrameCursor {
    typealias RawFrame = (width: UInt32, height: UInt32, rgba: [UInt8])
    let source: CGImageSource
    let frameCount: Int
    let limits: ImageLimits
    var index: Int = 0
    let retainedBytes: Int

    mutating func nextRaw() throws -> RawFrame? {
        guard index < frameCount else { return nil }
        guard let cgImg = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw ImageLoadError("failed to decode streamed animation frame \(index)")
        }
        let w = cgImg.width
        let h = cgImg.height
        guard w > 0, h > 0 else {
            throw ImageLoadError("invalid zero-sized streamed animation frame")
        }
        guard limits.fits(width: UInt32(w), height: UInt32(h), bytesPerPixel: 4) else {
            throw ImageLoadError("streamed animation frame \(w)x\(h) exceeds decode limits")
        }
        let rgba = try DecodedImage.straightRGBA(cgImg, byteCount: w * h * 4)
        index += 1
        return (UInt32(w), UInt32(h), Array(rgba))
    }

    func finishRaw(stream: StreamAnimationMotion, raw: RawFrame) throws -> [ImageMipLevel] {
        var bytes = raw.rgba
        if let transform = stream.iccTransform {
            transform.applyRGBA(&bytes)
        }
        let (w, h, scaled) = try LinearMipGenerator.maybeDownsampleRGBA(
            width: raw.width,
            height: raw.height,
            bytes: bytes,
            maxPx: stream.maxPx
        )
        return LinearMipGenerator.generateChain(width: w, height: h, straightRGBA: Data(scaled))
    }
}

private struct RealAnimationSource: AnimationFrameSource {
    typealias Cursor = RealAnimationCursor

    func open(stream: StreamAnimationMotion) throws -> RealAnimationCursor {
        guard let source = CGImageSourceCreateWithData(stream.encodedBytes as CFData, nil) else {
            throw ImageLoadError("failed to open CGImageSource for streamed animation")
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            throw ImageLoadError("streamed animation contains no frames")
        }
        var retained = 64 * 1024
        if let props0 = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let pw = props0[kCGImagePropertyPixelWidth] as? Int,
           let ph = props0[kCGImagePropertyPixelHeight] as? Int,
           pw > 0, ph > 0 {
            guard stream.limits.fits(width: UInt32(pw), height: UInt32(ph), bytesPerPixel: 4) else {
                throw ImageLoadError("streamed animation dimensions \(pw)x\(ph) exceed decode limits")
            }
            retained = pw * ph * 4 * 2
        }
        return RealAnimationCursor(
            source: source,
            frameCount: count,
            limits: stream.limits,
            index: 0,
            retainedBytes: retained
        )
    }
}
#else
private struct RealAnimationCursor: AnimationFrameCursor {
    typealias RawFrame = (width: UInt32, height: UInt32, rgba: [UInt8])
    let frames: [AnimatedImageFrame]
    var index: Int = 0
    let retainedBytes: Int

    mutating func nextRaw() throws -> RawFrame? {
        guard index < frames.count else { return nil }
        let f = frames[index]
        index += 1
        return (f.width, f.height, Array(f.rgba))
    }

    func finishRaw(stream _: StreamAnimationMotion, raw: RawFrame) throws -> [ImageMipLevel] {
        // Non-ImageIO `DecodedImage.decode` already applied ICC conversion and `maxDimension` scaling.
        LinearMipGenerator.generateChain(width: raw.width, height: raw.height, straightRGBA: Data(raw.rgba))
    }
}

private struct RealAnimationSource: AnimationFrameSource {
    typealias Cursor = RealAnimationCursor

    func open(stream: StreamAnimationMotion) throws -> RealAnimationCursor {
        // Clear `streamAnimationsOver` so decoding frames 1.. does not re-enter streaming mode.
        var eagerLimits = stream.limits
        eagerLimits.streamAnimationsOver = nil
        let decoded = try DecodedImage.decode(
            data: stream.encodedBytes,
            id: "stream-\(stream.id)",
            maxDimension: stream.maxPx.map { Int($0) },
            limits: eagerLimits
        )
        let retained = Int(decoded.width) * Int(decoded.height) * 4 * 2
        return RealAnimationCursor(frames: decoded.frames, retainedBytes: retained)
    }
}
#endif

/// Shared lazily-started `rune-anim` thread driving streamed animations with a 3s idle exit.
public enum StreamAnimationWorker: Sendable {
    #if !os(WASI)
    private static let idleExitSeconds: TimeInterval = 3.0
    private static let condition = NSCondition()
    private nonisolated(unsafe) static var queue = QueueDeque<AnimationWorkerEngine<RealAnimationSource>.Command>()
    private nonisolated(unsafe) static var running = false

    public static func enqueue(stream: StreamAnimationMotion, generation: UInt64) {
        enqueueWith(stream: stream, generation: generation) {
            let thread = Thread {
                workerLoop()
            }
            thread.name = "rune-anim"
            thread.stackSize = 8 * 1024 * 1024
            thread.start()
            return true
        }
    }

    /// Stops the running worker state and takes back any queued commands under lock so callers
    /// can drop them AFTER releasing `condition` — dropping the last `StreamAnimationMotion`
    /// invokes `deinit -> releaseIfRunning`, which takes this same lock (`5a228fe80`).
    private static func stopAndTakeQueue() -> [AnimationWorkerEngine<RealAnimationSource>.Command] {
        condition.lock()
        running = false
        var stale: [AnimationWorkerEngine<RealAnimationSource>.Command] = []
        while let cmd = queue.popFront() {
            stale.append(cmd)
        }
        condition.unlock()
        return stale
    }

    /// Testable enqueue path allowing injection of a spawn failure without deadlocking on drop (`5a228fe80`).
    internal static func enqueueWith(
        stream: StreamAnimationMotion,
        generation: UInt64,
        spawn: () -> Bool
    ) {
        condition.lock()
        queue.pushBack(.decode(stream: stream, generation: generation))
        if running {
            condition.signal()
            condition.unlock()
            return
        }
        running = true
        condition.unlock()

        if !spawn() {
            let stale = stopAndTakeQueue()
            withExtendedLifetime(stale) {}
        }
    }

    public static func releaseIfRunning(id: UInt64, beforeGeneration: UInt64) {
        condition.lock()
        guard running else {
            condition.unlock()
            return
        }
        queue.pushBack(.release(id: id, beforeGeneration: beforeGeneration))
        condition.signal()
        condition.unlock()
    }

    /// Isolated queue state mirroring `animated/worker.rs::QueueState` + `AnimWorkerGuard` (`1a3eb449f`).
    internal final class GuardedQueueForTest: @unchecked Sendable {
        let condition = NSCondition()
        private var cmds: [AnimationWorkerEngine<RealAnimationSource>.Command] = []
        var running: Bool = false

        init(running: Bool = true, queuedReleaseIDs: [UInt64] = []) {
            self.cmds = queuedReleaseIDs.map { .release(id: $0, beforeGeneration: 1) }
            self.running = running
        }

        func runWithGuard(spawn: () -> Bool = { false }, body: () throws -> Void) -> Bool {
            var guardActive = true
            defer {
                if guardActive {
                    condition.lock()
                    let respawn: Bool
                    if cmds.isEmpty {
                        running = false
                        respawn = false
                    } else {
                        respawn = true
                    }
                    condition.unlock()
                    if respawn && !spawn() {
                        condition.lock()
                        running = false
                        let stale = cmds
                        cmds.removeAll()
                        condition.unlock()
                        withExtendedLifetime(stale) {}
                    }
                }
            }
            do {
                try body()
                guardActive = false
                return true
            } catch {
                return false
            }
        }

        func state() -> (queued: Int, running: Bool) {
            condition.lock()
            defer { condition.unlock() }
            return (cmds.count, running)
        }
    }

    private static func workerLoop() {
        var guardActive = true
        defer {
            if guardActive {
                condition.lock()
                let respawn: Bool
                if queue.isEmpty {
                    running = false
                    respawn = false
                } else {
                    respawn = true
                }
                condition.unlock()
                if respawn {
                    let thread = Thread {
                        workerLoop()
                    }
                    thread.name = "rune-anim"
                    thread.stackSize = 8 * 1024 * 1024
                    thread.start()
                }
            }
        }
        let engine = AnimationWorkerEngine(source: RealAnimationSource())
        while true {
            var nextCmd: AnimationWorkerEngine<RealAnimationSource>.Command?
            condition.lock()
            while true {
                if let cmd = queue.popFront() {
                    nextCmd = cmd
                    break
                }
                let deadline = Date().addingTimeInterval(idleExitSeconds)
                let signaled = condition.wait(until: deadline)
                if let cmd = queue.popFront() {
                    nextCmd = cmd
                    break
                }
                if !signaled {
                    running = false
                    guardActive = false
                    condition.unlock()
                    return
                }
            }
            condition.unlock()

            guard let cmd = nextCmd else { continue }
            engine.handle(
                cmd,
                hasWaiters: {
                    condition.lock()
                    defer { condition.unlock() }
                    return !queue.isEmpty
                },
                requeue: { cmd in
                    condition.lock()
                    queue.pushBack(cmd)
                    condition.signal()
                    condition.unlock()
                }
            )
        }
    }
    #else
    public static func enqueue(stream: StreamAnimationMotion, generation: UInt64) {
        _ = (stream, generation)
    }
    public static func releaseIfRunning(id: UInt64, beforeGeneration: UInt64) {
        _ = (id, beforeGeneration)
    }
    #endif
}
