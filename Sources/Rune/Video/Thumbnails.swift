import Foundation
#if canImport(AVFoundation) && canImport(CoreGraphics) && !os(watchOS)
@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
#endif

/// Default longest-side thumbnail cap in pixels (`DEFAULT_MAX_SIZE`).
public let THUMBNAIL_DEFAULT_MAX_SIZE: UInt32 = 320
/// Hard ceiling on thumbnail dimensions matching `IMAGE_MAX_SIDE` (`MAX_THUMBNAIL_SIDE`).
public let THUMBNAIL_MAX_SIDE: UInt32 = 8_192

private let thumbnailMaxWorkers: Int = 4
private let thumbnailInvalidTimestampMessage = "invalid timestamp"
private let thumbnailCancelledMessage = "cancelled"
private let thumbnailUnsupportedMessage = "video thumbnails aren't supported on this platform yet"

/// Decoded RGBA8 still frame returned by a platform thumbnail decoder or test decoder.
internal struct ThumbnailDecodedFrame: Sendable {
    let width: UInt32
    let height: UInt32
    let rgba: [UInt8]
    let actualTime: Double
}

internal protocol ThumbnailDecoderProtocol: AnyObject, Sendable {
    func decode(at time: Double, maxSize: UInt32, precision: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError>
    func decodeThrowing(at time: Double, maxSize: UInt32, precision: ThumbnailPrecision) throws -> Result<ThumbnailDecodedFrame, ThumbnailError>
}

extension ThumbnailDecoderProtocol {
    func decodeThrowing(at time: Double, maxSize: UInt32, precision: ThumbnailPrecision) throws -> Result<ThumbnailDecodedFrame, ThumbnailError> {
        decode(at: time, maxSize: maxSize, precision: precision)
    }
}

internal typealias ThumbnailTestOpener = @Sendable (
    MediaSource,
    [(String, String)],
    UInt32,
    ThumbnailPrecision
) -> Result<any ThumbnailDecoderProtocol, ThumbnailError>

internal typealias ThumbnailTestThrowingOpener = @Sendable (
    MediaSource,
    [(String, String)],
    UInt32,
    ThumbnailPrecision
) throws -> Result<any ThumbnailDecoderProtocol, ThumbnailError>

internal struct ThumbnailDecodeStep: Sendable {
    let at: Double
    let slots: [Int]
}

private enum ThumbnailPhase: UInt8 {
    case queued = 0
    case running = 1
    case done = 2
}

/// Shared execution state for one `Thumbnails` batch (`rune_media::video::thumbnails::BatchState`).
internal final class ThumbnailBatchState: @unchecked Sendable {
    let source: MediaSource
    let headers: [(String, String)]
    let maxSize: UInt32
    let precision: ThumbnailPrecision
    let frames: [Thumbnail]
    let testOpener: ThumbnailTestThrowingOpener?
    weak var owner: Thumbnails?

    private let plan: [ThumbnailDecodeStep]
    private let lock = NSLock()
    private let doneCondition = NSCondition()
    private var isDoneFlag: Bool = false
    private var cancelledFlag: Bool = false
    private var phase: ThumbnailPhase = .queued
    private var completedCount: Int = 0
    private var generation: UInt64 = 0
    private var waker: Waker?
    private var throwingWaker: (@Sendable () throws -> Void)?
    private var lastWokenGeneration: UInt64 = 0

    init(
        source: MediaSource,
        headers: [(String, String)],
        maxSize: UInt32,
        precision: ThumbnailPrecision,
        frames: [Thumbnail],
        plan: [ThumbnailDecodeStep],
        waker: Waker?,
        throwingWaker: (@Sendable () throws -> Void)? = nil,
        settled: Bool = false,
        testOpener: ThumbnailTestThrowingOpener? = nil
    ) {
        self.source = source
        self.headers = headers
        self.maxSize = maxSize
        self.precision = precision
        self.frames = frames
        self.plan = plan
        self.waker = waker
        self.throwingWaker = throwingWaker
        self.phase = settled ? .done : .queued
        self.isDoneFlag = settled
        self.testOpener = testOpener
    }

    var completed: Int {
        syncOwnerCancellation()
        return lock.withLock { completedCount }
    }

    var isDone: Bool {
        syncOwnerCancellation()
        return lock.withLock { phase == .done }
    }

    func syncOwnerCancellation() {
        if let owner, owner.lock.withLock({ owner.cancelled }) {
            cancel()
        }
    }

    func isCancelled() -> Bool {
        if let owner, owner.lock.withLock({ owner.cancelled }) {
            lock.withLock { cancelledFlag = true }
            return true
        }
        return lock.withLock { cancelledFlag }
    }

    func cancel() {
        let shouldFailQueued: Bool = lock.withLock {
            cancelledFlag = true
            if phase == .queued {
                phase = .done
                return true
            }
            return false
        }
        if shouldFailQueued {
            failRemaining(thumbnailCancelledMessage)
        }
    }

    func setWaker(_ newWaker: Waker?) {
        let (previous, shouldFire, fireWaker): (Waker?, Bool, Waker?) = lock.withLock {
            let prev = waker
            waker = newWaker
            if let nw = newWaker, generation > 0 {
                lastWokenGeneration = generation
                return (prev, true, nw)
            }
            return (prev, false, nil)
        }
        withExtendedLifetime(previous) {}
        if shouldFire {
            fireWaker?.wake()
        }
    }

    private func notifyWaker() {
        let (wake, throwWake): (Waker?, (@Sendable () throws -> Void)?) = lock.withLock {
            guard generation != lastWokenGeneration else { return (nil, nil) }
            guard waker != nil || throwingWaker != nil else { return (nil, nil) }
            lastWokenGeneration = generation
            return (waker, throwingWaker)
        }
        wake?.wake()
        if let throwWake {
            try? throwWake()
        }
    }

    func settleError(slot index: Int, message: String) -> Bool {
        let slot = frames[index]
        let settled: Bool = slot.lock.withLock {
            guard slot.outcomeStorage == nil else { return false }
            slot.outcomeStorage = .failure(ThumbnailError(message))
            return true
        }
        guard settled else { return false }
        lock.withLock {
            completedCount += 1
            generation &+= 1
        }
        return true
    }

    func settleOk(slots: [Int], frame: ThumbnailDecodedFrame) {
        var any = false
        for idx in slots {
            let slot = frames[idx]
            let alreadySettled = slot.lock.withLock { slot.outcomeStorage != nil }
            if alreadySettled { continue }
            // Publish pixels BEFORE outcome so observers seeing outcome observe populated pixels.
            slot.pixels.set(width: frame.width, height: frame.height, rgba: frame.rgba)
            let didSet: Bool = slot.lock.withLock {
                guard slot.outcomeStorage == nil else { return false }
                slot.outcomeStorage = .success(frame.actualTime)
                return true
            }
            if didSet {
                lock.withLock {
                    completedCount += 1
                    generation &+= 1
                }
                any = true
            }
        }
        if any {
            notifyWaker()
        }
    }

    func failRemaining(_ message: String) {
        for idx in frames.indices {
            _ = settleError(slot: idx, message: message)
        }
        finishDone()
    }

    func finishDone() {
        lock.withLock {
            phase = .done
            generation &+= 1
        }
        doneCondition.lock()
        isDoneFlag = true
        doneCondition.broadcast()
        doneCondition.unlock()
        notifyWaker()
    }

    func wait() {
        syncOwnerCancellation()
        #if !os(WASI)
        doneCondition.lock()
        while !isDoneFlag {
            doneCondition.wait()
        }
        doneCondition.unlock()
        #endif
    }

    func run() {
        let started: Bool = lock.withLock {
            guard phase == .queued else { return false }
            phase = .running
            return true
        }
        guard started else { return }
        // `RunGuard` (`video/thumbnails.rs`, `1a3eb449f`): guarantee remaining slots settle and
        // `wait()` wakes even if an opener or decoder throws mid-batch.
        defer {
            let done = lock.withLock { phase == .done }
            if !done {
                let msg = isCancelled() ? thumbnailCancelledMessage : "thumbnail decoder panicked"
                failRemaining(msg)
            }
        }
        if isCancelled() {
            failRemaining(thumbnailCancelledMessage)
            return
        }

        if let opener = testOpener {
            do {
                switch try opener(source, headers, maxSize, precision) {
                case .success(let decoder):
                    try driveDecoder(decoder)
                case .failure(let err):
                    failRemaining(err.message)
                }
            } catch {
                // Handled by `RunGuard` defer above (`thumbnail decoder panicked`).
                return
            }
            return
        }

        #if canImport(AVFoundation) && canImport(CoreGraphics) && !os(watchOS)
        switch AppleThumbnailDecoder.open(source: source, headers: headers, maxSize: maxSize, precision: precision) {
        case .success(let decoder):
            try? driveDecoder(decoder)
        case .failure(let err):
            failRemaining(err.message)
        }
        #else
        failRemaining(thumbnailUnsupportedMessage)
        #endif
    }

    private func driveDecoder(_ decoder: any ThumbnailDecoderProtocol) throws {
        for step in plan {
            if isCancelled() {
                failRemaining(thumbnailCancelledMessage)
                return
            }
            let decoded = try decoder.decodeThrowing(at: step.at, maxSize: maxSize, precision: precision)
            if isCancelled() {
                failRemaining(thumbnailCancelledMessage)
                return
            }
            switch decoded {
            case .success(let frame):
                settleOk(slots: step.slots, frame: frame)
            case .failure(let err):
                var any = false
                for idx in step.slots {
                    if settleError(slot: idx, message: err.message) {
                        any = true
                    }
                }
                if any {
                    notifyWaker()
                }
            }
        }
        finishDone()
    }
}

/// Lifetime owner stored in `Thumbnails.backendStorage`; cancels remaining work on `deinit`.
internal final class ThumbnailBatchOwner: @unchecked Sendable {
    let state: ThumbnailBatchState

    init(state: ThumbnailBatchState) {
        self.state = state
    }

    deinit {
        state.cancel()
    }
}

/// Bounded FIFO queue for pending thumbnail batches (`video/thumbnails.rs::Queue`, `f73a2eaa6`).
/// Prunes already-cancelled batches on enqueue (collecting them into `pruned` so callers release
/// them outside the queue lock) and shrinks oversized empty buffers after bursts.
internal struct ThumbnailQueue {
    var jobs: [ThumbnailBatchState] = []
    var workers: Int = 0

    mutating func push(_ state: ThumbnailBatchState, pruned: inout [ThumbnailBatchState]) {
        if !jobs.isEmpty {
            var kept: [ThumbnailBatchState] = []
            kept.reserveCapacity(jobs.count + 1)
            for j in jobs {
                if j.isCancelled() {
                    pruned.append(j)
                } else {
                    kept.append(j)
                }
            }
            jobs = kept
        }
        jobs.append(state)
    }

    mutating func popFront() -> ThumbnailBatchState? {
        if jobs.isEmpty {
            if jobs.capacity > 64 {
                jobs = []
                jobs.reserveCapacity(16)
            }
            return nil
        }
        let job = jobs.removeFirst()
        if jobs.isEmpty && jobs.capacity > 64 {
            jobs = []
            jobs.reserveCapacity(16)
        }
        return job
    }

    mutating func shrinkEmptyIfOversized() {
        if jobs.isEmpty && jobs.capacity > 64 {
            jobs = []
            jobs.reserveCapacity(16)
        }
    }
}

/// Process-wide FIFO thumbnail worker queue capped at 4 concurrent threads (`rune-thumbnails`), zero idle threads.
private final class ThumbnailWorkerPool: @unchecked Sendable {
    static let shared = ThumbnailWorkerPool()

    private let lock = NSLock()
    private var queue = ThumbnailQueue()

    func enqueue(_ state: ThumbnailBatchState) {
        #if os(WASI)
        state.run()
        #else
        var pruned: [ThumbnailBatchState] = []
        let shouldSpawn: Bool = lock.withLock {
            queue.push(state, pruned: &pruned)
            let limit = min(thumbnailMaxWorkers, max(1, ProcessInfo.processInfo.activeProcessorCount))
            if queue.workers >= limit {
                return false
            }
            queue.workers += 1
            return true
        }
        // Release pruned batches strictly OUTSIDE `lock` so a reentrant `deinit`/waker drop
        // calling `Thumbnails.request(...).start()` cannot deadlock (`thumbnails.rs`, `f73a2eaa6`).
        pruned.removeAll()
        guard shouldSpawn else { return }
        let thread = Thread {
            Thread.current.name = "rune-thumbnails"
            self.workerLoop()
        }
        thread.start()
        #endif
    }

    private func workerLoop() {
        var guardActive = true
        defer {
            if guardActive {
                let respawn: Bool = lock.withLock {
                    if queue.jobs.isEmpty {
                        queue.shrinkEmptyIfOversized()
                        queue.workers = max(0, queue.workers - 1)
                        return false
                    }
                    return true
                }
                if respawn {
                    let thread = Thread {
                        Thread.current.name = "rune-thumbnails"
                        self.workerLoop()
                    }
                    thread.start()
                }
            }
        }
        while true {
            let next: ThumbnailBatchState? = lock.withLock {
                if let job = queue.popFront() {
                    return job
                }
                queue.workers = max(0, queue.workers - 1)
                guardActive = false
                return nil
            }
            guard let job = next else { return }
            job.run()
        }
    }
}

/// Exercises `ThumbnailQueue` burst growth and empty-queue capacity shrink (`thumbnails.rs::shrink_oversized_empty_queue_sample`).
internal func shrinkOversizedEmptyThumbnailQueueSample(burst: Int) -> (peakCapacity: Int, shrunkCapacity: Int) {
    var q = ThumbnailQueue()
    var pruned: [ThumbnailBatchState] = []
    for i in 0..<burst {
        let state = ThumbnailBatchState(
            source: MediaSource.parse("burst-\(i).mp4"),
            headers: [],
            maxSize: THUMBNAIL_DEFAULT_MAX_SIZE,
            precision: .exact,
            frames: [],
            plan: [],
            waker: nil,
            settled: true
        )
        q.push(state, pruned: &pruned)
    }
    let peakCap = q.jobs.capacity
    while q.popFront() != nil {}
    return (peakCap, q.jobs.capacity)
}

#if canImport(AVFoundation) && canImport(CoreGraphics) && !os(watchOS)
/// Apple AVFoundation `AVAssetImageGenerator` thumbnail decoder (`video/macos/asset.rs::ThumbnailDecoder`).
private final class AppleThumbnailDecoder: ThumbnailDecoderProtocol, @unchecked Sendable {
    private let generator: AVAssetImageGenerator
    private let duration: Double
    private let frameDuration: Double?

    private init(generator: AVAssetImageGenerator, duration: Double, frameDuration: Double?) {
        self.generator = generator
        self.duration = duration
        self.frameDuration = frameDuration
    }

    static func open(
        source: MediaSource,
        headers: [(String, String)],
        maxSize: UInt32,
        precision: ThumbnailPrecision
    ) -> Result<AppleThumbnailDecoder, ThumbnailError> {
        if let reason = Player.unsupportedFormatReason(for: source) {
            return .failure(ThumbnailError(reason))
        }
        let url: URL
        switch source {
        case .file(let fileURL):
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir) else {
                return .failure(ThumbnailError("no such file: \(fileURL.path)"))
            }
            guard !isDir.boolValue else {
                return .failure(ThumbnailError("not a file: \(fileURL.path)"))
            }
            url = fileURL.standardizedFileURL
        case .url(let remoteURL):
            if remoteURL.isFileURL, let host = remoteURL.host, !host.isEmpty, host.lowercased() != "localhost" {
                return .failure(ThumbnailError("unsupported file URL host: \(remoteURL.absoluteString)"))
            }
            url = remoteURL
        }

        var options: [String: Any] = [:]
        if source.isFile || url.isFileURL {
            options[AVURLAssetReferenceRestrictionsKey] = AVAssetReferenceRestrictions.forbidAll.rawValue
            #if os(macOS)
            options[AVURLAssetShouldSupportAliasDataReferencesKey] = false
            #endif
        } else if !headers.isEmpty {
            var dict: [String: String] = [:]
            for (k, v) in headers { dict[k] = v }
            options["AVURLAssetHTTPHeaderFieldsKey"] = dict
        }

        let asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)

        final class MetaBox: @unchecked Sendable {
            var error: String?
            var duration: Double = 0
            var size: (UInt32, UInt32)?
            var frameDuration: Double?
        }
        let box = MetaBox()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard let track = tracks.first else {
                    box.error = "no playable video track"
                    sem.signal()
                    return
                }
                let cmDur = try await asset.load(.duration)
                let durSec = CMTimeGetSeconds(cmDur)
                box.duration = durSec.isFinite ? max(0.0, durSec) : 0.0
                let natSize = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let w = abs(natSize.width * transform.a + natSize.height * transform.c).rounded()
                let h = abs(natSize.width * transform.b + natSize.height * transform.d).rounded()
                if w < 1.0 || h < 1.0 {
                    box.error = "video track has no size"
                    sem.signal()
                    return
                }
                box.size = (UInt32(w), UInt32(h))
                let minFD = try await track.load(.minFrameDuration)
                let minFDSec = CMTimeGetSeconds(minFD)
                if minFDSec.isFinite && minFDSec > 0 {
                    box.frameDuration = minFDSec
                } else {
                    let nominal = Double(try await track.load(.nominalFrameRate))
                    if nominal.isFinite && nominal > 0 {
                        box.frameDuration = 1.0 / nominal
                    }
                }
            } catch {
                box.error = error.localizedDescription
            }
            sem.signal()
        }
        sem.wait()
        if let err = box.error {
            return .failure(ThumbnailError(err))
        }

        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        switch precision {
        case .exact:
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
        case .nearestKeyframe:
            gen.requestedTimeToleranceBefore = .positiveInfinity
            gen.requestedTimeToleranceAfter = .positiveInfinity
        }
        if let (nw, nh) = box.size, max(nw, nh) > maxSize {
            let cap = CGFloat(maxSize)
            gen.maximumSize = CGSize(width: cap, height: cap)
        }
        return .success(AppleThumbnailDecoder(generator: gen, duration: box.duration, frameDuration: box.frameDuration))
    }

    func decode(at time: Double, maxSize: UInt32, precision _: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
        let target = max(0.0, duration > 0 ? min(time, duration) : time)
        let first = copyCGImage(at: target)
        let cgAndTime: (CGImage, Double)
        switch first {
        case .success(let pair):
            cgAndTime = pair
        case .failure(let firstErr):
            if duration > 0 {
                let fallback = max(0.0, duration - (frameDuration ?? VIDEO_DEFAULT_FRAME))
                if case .success(let pair) = copyCGImage(at: fallback) {
                    cgAndTime = pair
                } else if fallback > 0, case .success(let pair) = copyCGImage(at: 0.0) {
                    cgAndTime = pair
                } else {
                    return .failure(firstErr)
                }
            } else {
                return .failure(firstErr)
            }
        }

        switch Self.cgImageToOpaqueRGBA(cgAndTime.0) {
        case .failure(let err):
            return .failure(err)
        case .success(let (w, h, bytes)):
            if max(w, h) > maxSize {
                let (tw, th) = LinearMipGenerator.scaledDimensions(width: w, height: h, maxPx: maxSize)
                do {
                    let (sw, sh, scaled) = try LinearMipGenerator.downsampleRGBATo(
                        width: w,
                        height: h,
                        bytes: bytes,
                        targetWidth: tw,
                        targetHeight: th
                    )
                    return .success(ThumbnailDecodedFrame(width: sw, height: sh, rgba: scaled, actualTime: cgAndTime.1))
                } catch {
                    return .failure(ThumbnailError(error.localizedDescription))
                }
            }
            return .success(ThumbnailDecodedFrame(width: w, height: h, rgba: bytes, actualTime: cgAndTime.1))
        }
    }

    private func copyCGImage(at seconds: Double) -> Result<(CGImage, Double), ThumbnailError> {
        let cmTarget = CMTime(seconds: seconds, preferredTimescale: 600_000)
        final class CopyBox: @unchecked Sendable {
            var result: Result<(CGImage, Double), ThumbnailError> = .failure("thumbnail decode failed")
        }
        let box = CopyBox()
        let sem = DispatchSemaphore(value: 0)
        let gen = generator
        Task.detached {
            do {
                let res = try await gen.image(at: cmTarget)
                let actual = CMTimeGetSeconds(res.actualTime)
                let pts = actual.isFinite ? max(0.0, actual) : max(0.0, seconds)
                box.result = .success((res.image, pts))
            } catch {
                box.result = .failure(ThumbnailError(error.localizedDescription))
            }
            sem.signal()
        }
        sem.wait()
        return box.result
    }

    private static func cgImageToOpaqueRGBA(_ image: CGImage) -> Result<(UInt32, UInt32, [UInt8]), ThumbnailError> {
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        switch drawVideoCGImage(image, bitmapInfo: bitmapInfo) {
        case .failure(let err):
            return .failure(err)
        case .success(let (w, h, raw)):
            var bytes = raw
            var i = 3
            while i < bytes.count {
                bytes[i] = 255
                i += 4
            }
            return .success((w, h, bytes))
        }
    }
}

/// Draws `image` into an 8-bpc 32-bpp sRGB bitmap context configured with `bitmapInfo`
/// (`video/macos/asset.rs::draw_cgimage`, shared by poster BGRA and thumbnail RGBA, `f73a2eaa6`).
internal func drawVideoCGImage(_ image: CGImage, bitmapInfo: UInt32) -> Result<(UInt32, UInt32, [UInt8]), ThumbnailError> {
    let w = image.width
    let h = image.height
    guard w > 0, h > 0 else { return .failure("decoded an empty frame") }
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else {
        return .failure("sRGB color space unavailable")
    }
    let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
        guard let ptr = raw.baseAddress,
              let ctx = CGContext(
                data: ptr,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: bitmapInfo
              ) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    guard ok else { return .failure("CGBitmapContextCreate failed") }
    return .success((UInt32(w), UInt32(h), bytes))
}
#endif

// MARK: - Plan Builder

private func buildThumbnailPlan(_ times: [Double]) -> (plan: [ThumbnailDecodeStep], invalid: [Int]) {
    var invalid: [Int] = []
    var byBits: [UInt64: [Int]] = [:]
    for (idx, t) in times.enumerated() {
        guard t.isFinite else {
            invalid.append(idx)
            continue
        }
        let clamped = t <= 0.0 ? 0.0 : t
        byBits[clamped.bitPattern, default: []].append(idx)
    }
    let sortedKeys = byBits.keys.sorted { Double(bitPattern: $0) < Double(bitPattern: $1) }
    let plan = sortedKeys.map { bits in
        ThumbnailDecodeStep(at: Double(bitPattern: bits), slots: byBits[bits] ?? [])
    }
    return (plan, invalid)
}

// MARK: - Public Extensions on Wave 1A Stub Types

extension ThumbnailRequest: CustomDebugStringConvertible {
    public var debugDescription: String {
        let names = headers.map(\.0)
        return "ThumbnailRequest(source: \(source), headers: \(names), times: \(times), maxSize: \(maxSize), precision: \(precision), hasWaker: \(waker != nil))"
    }

    public static func new(_ source: MediaSource) -> ThumbnailRequest {
        ThumbnailRequest(source: source, maxSize: THUMBNAIL_DEFAULT_MAX_SIZE, precision: .exact)
    }

    public static func new(_ pathOrUrl: String) -> ThumbnailRequest {
        .new(MediaSource.parse(pathOrUrl))
    }

    public func times(_ values: [Double]) -> ThumbnailRequest {
        var copy = self
        copy.times.append(contentsOf: values)
        return copy
    }

    public func at(_ seconds: Double) -> ThumbnailRequest {
        var copy = self
        copy.times.append(seconds)
        return copy
    }

    public func maxSize(_ px: UInt32) -> ThumbnailRequest {
        var copy = self
        copy.maxSize = min(max(px, 1), THUMBNAIL_MAX_SIDE)
        return copy
    }

    public func precision(_ value: ThumbnailPrecision) -> ThumbnailRequest {
        var copy = self
        copy.precision = value
        return copy
    }

    public func header(_ name: String, _ value: String) -> ThumbnailRequest {
        var copy = self
        MediaRequest.setHeader(&copy.headers, name, value)
        return copy
    }

    public func waker(_ value: Waker?) -> ThumbnailRequest {
        var copy = self
        copy.waker = value
        return copy
    }

    /// Starts decoding thumbnails off the UI thread and returns the batch handle (`ThumbnailRequest::start`).
    public func start() -> Thumbnails {
        #if canImport(AVFoundation) && canImport(CoreGraphics) && !os(watchOS)
        return startInner(testOpener: nil)
        #else
        return startUnsupported()
        #endif
    }

    internal func startUnsupported() -> Thumbnails {
        let frames = times.map { Thumbnail(requestedTime: $0) }
        let state = ThumbnailBatchState(
            source: source,
            headers: headers,
            maxSize: min(max(maxSize, 1), THUMBNAIL_MAX_SIDE),
            precision: precision,
            frames: frames,
            plan: [],
            waker: waker,
            settled: true
        )
        let batch = Thumbnails(items: frames)
        state.owner = batch
        batch.lock.withLock {
            batch.backendStorage = ThumbnailBatchOwner(state: state)
        }
        if frames.isEmpty {
            state.finishDone()
        } else {
            state.failRemaining(thumbnailUnsupportedMessage)
        }
        return batch
    }

    internal func startWithDecoder(_ opener: @escaping ThumbnailTestOpener) -> Thumbnails {
        startInner(testOpener: { src, hdrs, px, prec in opener(src, hdrs, px, prec) }, throwingWaker: nil)
    }

    internal func startWithThrowingDecoder(
        throwingWaker: (@Sendable () throws -> Void)? = nil,
        _ opener: @escaping ThumbnailTestThrowingOpener
    ) -> Thumbnails {
        startInner(testOpener: opener, throwingWaker: throwingWaker)
    }

    private func startInner(
        testOpener: ThumbnailTestThrowingOpener?,
        throwingWaker: (@Sendable () throws -> Void)? = nil
    ) -> Thumbnails {
        let frames = times.map { Thumbnail(requestedTime: $0) }
        let (plan, invalid) = buildThumbnailPlan(times)
        let clampedMax = min(max(maxSize, 1), THUMBNAIL_MAX_SIDE)
        let state = ThumbnailBatchState(
            source: source,
            headers: headers,
            maxSize: clampedMax,
            precision: precision,
            frames: frames,
            plan: plan,
            waker: waker,
            throwingWaker: throwingWaker,
            settled: false,
            testOpener: testOpener
        )
        let batch = Thumbnails(items: frames)
        state.owner = batch
        batch.lock.withLock {
            batch.backendStorage = ThumbnailBatchOwner(state: state)
        }
        for idx in invalid {
            _ = state.settleError(slot: idx, message: thumbnailInvalidTimestampMessage)
        }
        if plan.isEmpty {
            state.finishDone()
        } else {
            ThumbnailWorkerPool.shared.enqueue(state)
        }
        return batch
    }
}

extension Thumbnail {
    /// Actual presentation timestamp (in seconds) of the decoded frame, once ready (`Thumbnail::actual_time`).
    public var actualTime: Double? {
        guard case .success(let t)? = outcome else { return nil }
        return t
    }

    /// Decoded pixel dimensions `(width, height)`, once ready (`Thumbnail::size`).
    public var size: (UInt32, UInt32)? {
        guard case .success? = outcome else { return nil }
        return pixels.size
    }

    /// Whether this frame succeeded with pixels (distinct from a settled error).
    public var hasSucceeded: Bool {
        if case .success? = outcome { return true }
        return false
    }

    /// Why this frame failed, if it failed (`Thumbnail::error`).
    public var error: String? {
        guard case .failure(let err)? = outcome else { return nil }
        return err.message
    }
}

extension Thumbnails {
    /// Starts building a thumbnail request for `source` (`Thumbnails::request`).
    public static func request(_ source: MediaSource) -> ThumbnailRequest {
        ThumbnailRequest.new(source)
    }

    public static func request(_ pathOrUrl: String) -> ThumbnailRequest {
        ThumbnailRequest.new(pathOrUrl)
    }

    private var batchState: ThumbnailBatchState? {
        lock.withLock { (backendStorage as? ThumbnailBatchOwner)?.state }
    }

    public var frames: [Thumbnail] { items }

    public func frame(_ index: Int) -> Thumbnail? {
        guard index >= 0 && index < items.count else { return nil }
        return items[index]
    }

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }

    public var completed: Int {
        batchState?.completed ?? items.filter(\.isReady).count
    }

    public var isDone: Bool {
        batchState?.isDone ?? true
    }

    public func setWaker(_ waker: Waker?) {
        batchState?.setWaker(waker)
    }

    public func wait() {
        batchState?.wait()
    }
}
