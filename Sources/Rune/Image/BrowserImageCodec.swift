#if os(WASI)
import Foundation

/// The DOM drives this queue on its single WebAssembly thread. Standalone WASI
/// commands never enable it and continue to use the portable PNG decoder.
enum BrowserImageCodec {
    enum Source {
        case bytes(Data), url(String), thumbnailURL(String)

        var payload: (kind: UInt32, bytes: Data) {
            switch self {
            case .bytes(let data): (0, data)
            case .url(let url): (1, Data(url.utf8))
            case .thumbnailURL(let url): (2, Data(url.utf8))
            }
        }
    }

    typealias Completion = @Sendable (Result<DecodedImage, ImageLoadError>) -> Void

    private final class Request {
        let name: String
        let limit: UInt32
        let limits: ImageLimits
        let maxRasterPx: UInt32?
        let preserveAnimation: Bool
        var animate: Bool
        var intrinsicSize: (Float, Float)?
        let completion: Completion
        var source: Source?
        var frames: [AnimatedImageFrame] = []
        var finishing = false

        init(_ source: Source, name: String, limit: Int?, limits: ImageLimits,
             preserveAnimation: Bool, completion: @escaping Completion) {
            self.source = source
            self.name = name
            self.limit = UInt32(min(Int(IMAGE_MAX_SIDE), max(0, limit ?? 0)))
            self.limits = limits
            if case .url = source { self.maxRasterPx = nil }
            else { self.maxRasterPx = self.limit == 0 ? nil : self.limit }
            self.preserveAnimation = preserveAnimation
            self.animate = preserveAnimation ? !limits.firstFrameOnly
                : WebAnimatedImage.allowBrowserAnimation(maxRasterPx: self.maxRasterPx, limits: limits)
            self.completion = completion
        }
    }

    nonisolated(unsafe) static var enabled = false
    nonisolated(unsafe) private static var sequence: UInt32 = 0
    nonisolated(unsafe) private static var requests: [UInt32: Request] = [:]
    nonisolated(unsafe) private static var queue: [UInt32] = []
    nonisolated(unsafe) private static var cancellations: [UInt32] = []
    nonisolated(unsafe) private static var head = 0
    nonisolated(unsafe) private static var decoding = 0

    static var canStart: Bool {
        enabled && (!cancellations.isEmpty || (decoding < IMAGE_DECODERS && head < queue.count))
    }

    static func submit(_ source: Source, name: String, limit: Int? = nil, limits: ImageLimits = .new(),
                       owner: ImageDecoderPool.WeakState? = nil, completion: @escaping Completion) {
        guard owner?.isWanted != false else { return }
        var source = source
        if case .bytes(let data) = source, data.starts(with: IconContainer.signature) {
            do {
                source = .bytes(try IconContainer.image(data, limits: (limit ?? 0) > 0 ? limits.forSourceDecode : limits))
            } catch {
                completion(.failure(ImageLoadError(String(describing: error))))
                return
            }
        }
        repeat { sequence &+= 1 } while sequence == 0 || requests[sequence] != nil
        let id = sequence
        // The Swift media pool has always kept scaled animated previews. The
        // ImageCache APIs follow Rune's scaled and first-frame policy instead.
        requests[id] = Request(source, name: name, limit: limit, limits: limits,
                               preserveAnimation: owner == nil, completion: completion)
        let hadReadyWork = canStart
        queue.append(id)
        owner?.onAbandon { cancel(id) }
        if !hadReadyWork && canStart { WASIEventLoop.wake(after: 0) }
    }

    private static func cancel(_ id: UInt32) {
        guard let request = requests.removeValue(forKey: id) else { return }
        if request.source == nil {
            decoding -= 1
            if !request.finishing { cancellations.append(id) }
            WASIEventLoop.wake(after: 0)
        }
    }

    @MainActor static func next() -> Int {
        while canStart {
            if let id = cancellations.popLast() {
                guard let packet = RuneWebReactor.reserve(12) else { return 0 }
                let fields = packet.assumingMemoryBound(to: UInt32.self)
                fields[0] = id
                fields[1] = 0
                fields[2] = 3
                return 12
            }
            let id = queue[head]
            head += 1
            if head == queue.count {
                queue.removeAll(keepingCapacity: true)
                head = 0
            }
            guard let job = requests[id], let source = job.source else { continue }
            let (kind, bytes) = source.payload
            job.source = nil
            guard bytes.count <= Int.max - 12, let buffer = RuneWebReactor.reserve(12 + bytes.count) else {
                requests.removeValue(forKey: id)
                job.completion(.failure(ImageLoadError("\(job.name): browser image request is too large")))
                continue
            }
            decoding += 1
            let fields = buffer.assumingMemoryBound(to: UInt32.self)
            fields[0] = id
            fields[1] = job.limit
            fields[2] = kind
            bytes.copyBytes(to: (buffer + 12).assumingMemoryBound(to: UInt8.self), count: bytes.count)
            return 12 + bytes.count
        }
        return 0
    }

    /// Validate the actual response before asking a browser codec to allocate
    /// its pixels. The reply is eight UInt32 fields followed by sanitized SVG,
    /// when applicable. The browser must copy it before yielding the reactor.
    @MainActor static func preflight(_ id: UInt32, length: Int, svg: Bool) -> Int {
        guard let job = requests[id], job.source == nil, !job.finishing else { return 0 }
        do {
            guard length > 0, length <= RuneWebReactor.capacity, let input = RuneWebReactor.buffer else {
                throw ImageLoadError("empty or invalid browser image input")
            }
            let data = Data(bytes: input, count: length)
            // KTX2 has no browser bitmap decoder. Keep its compressed mips
            // and transfer metadata for both byte loads and fetched responses.
            if data.starts(with: KTX2Codec.signature) {
                let image = try KTX2Codec.decode(data, id: job.name, maxPx: job.maxRasterPx,
                                                limits: job.limits, alive: { requests[id] === job })
                settle(id, .success(image))
                return 0
            }
            var resize: SIMD2<UInt32> = .zero
            var document = Data()
            if svg || ImageCache.isSVGContent(data) {
                let svg = try SVGBrowserHeader.prepare(data, px: job.limit, limits: job.limits)
                job.intrinsicSize = (svg.intrinsic.x, svg.intrinsic.y)
                resize = svg.target
                document = svg.markup
                job.animate = false
            } else {
                let plan = try BrowserRasterPlan(Array(data), maxRasterPx: job.maxRasterPx, limits: job.limits,
                                                 preserveAnimation: job.preserveAnimation)
                if let size = plan.resize { resize = size }
                job.animate = plan.animate
            }
            guard document.count <= Int.max - 32, let buffer = RuneWebReactor.reserve(32 + document.count) else {
                throw ImageLoadError("image preflight output is too large")
            }
            let fields = buffer.assumingMemoryBound(to: UInt32.self)
            fields[0] = job.limits.effectiveMaxSide
            fields[1] = job.maxRasterPx == nil ? job.limits.effectiveMaxSide : job.limits.maxSourceSide
            fields[2] = job.maxRasterPx ?? 0
            fields[3] = resize.x
            fields[4] = resize.y
            fields[5] = job.animate ? 1 : 0
            fields[6] = UInt32(clamping: WebAnimatedImage.eagerAnimationBudget(limits: job.limits))
            fields[7] = UInt32(document.count)
            document.copyBytes(to: (buffer + 32).assumingMemoryBound(to: UInt8.self), count: document.count)
            return 32 + document.count
        } catch {
            finish(id, error: String(describing: error), plays: 0)
            return 0
        }
    }

    @MainActor static func append(_ id: UInt32, width: UInt32, height: UInt32, duration: Double) -> Int32 {
        guard let job = requests[id], job.source == nil, !job.finishing else { return 0 }
        guard job.limits.fits(width: width, height: height),
              UInt64(width) * UInt64(height) * 4 <= UInt64(RuneWebReactor.capacity),
              let buffer = RuneWebReactor.buffer else {
            finish(id, error: "invalid browser image frame", plays: 0)
            return 0
        }
        if let first = job.frames.first {
            guard first.width == width, first.height == height else {
                finish(id, error: nil, plays: 1)
                return 0
            }
            let budget = WebAnimatedImage.eagerAnimationBudget(limits: job.limits)
            let frameCost = WebAnimatedImage.eagerFrameBytes(width: width, height: height)
            guard job.animate, WebAnimatedImage.fitsEagerBudget(
                frameCount: job.frames.count + 1, perFrame: frameCost, eagerBudget: budget
            ) else {
                job.frames = [first]
                finish(id, error: nil, plays: 1)
                return 0
            }
        }
        let count = UInt64(width) * UInt64(height)
        job.frames.append(AnimatedImageFrame(decodedWidth: width, height: height,
            rgba: Data(bytes: buffer, count: Int(count * 4)), durationSeconds: duration))
        return 1
    }

    @MainActor static func finish(_ id: UInt32, error: String?, plays: UInt32) {
        guard let job = requests[id], job.source == nil, !job.finishing else { return }
        if let error {
            settle(id, .failure(ImageLoadError("\(job.name): \(error)")))
            return
        }
        job.finishing = true
        let work = BrowserMipWork(name: job.name, frames: job.frames, plays: Int(clamping: plays),
                                  intrinsicSize: job.intrinsicSize, generateMips: job.limits.mips)
        work.schedule(alive: { requests[id] != nil }) { result in
            Task { @MainActor in settle(id, result) }
        }
    }

    /// Fetched APNGs use the same compositor as byte-based loads, including on browsers
    /// whose image element can only expose the default PNG canvas.
    @MainActor static func portablePNG(_ id: UInt32, length: Int, limit: UInt32) -> Int32 {
        guard let job = requests[id], job.source == nil, length > 0, length <= RuneWebReactor.capacity,
              let buffer = RuneWebReactor.buffer,
              let image = try? AnimatedPNG.decodeIfAnimated(Data(bytes: buffer, count: length),
                id: job.name, maxDimension: limit == 0 ? nil : Int(clamping: limit),
                  limits: job.limits.withFirstFrameOnly(!job.animate)) else { return 0 }
        settle(id, .success(image))
        return 1
    }

    @MainActor private static func settle(_ id: UInt32, _ result: Result<DecodedImage, ImageLoadError>) {
        guard let job = requests.removeValue(forKey: id) else { return }
        decoding -= 1
        job.completion(result)
        RuneWebReactor.session?.requestPaint()
        WASIEventLoop.wake(after: 0)
    }

    static func reset() {
        enabled = false
        let jobs = requests.values
        requests.removeAll()
        queue.removeAll()
        cancellations.removeAll()
        head = 0
        decoding = 0
        for job in jobs { job.completion(.failure(ImageLoadError("\(job.name): browser image request cancelled"))) }
    }
}

@MainActor @_cdecl("rune_web_image_enable")
func runeWebImageEnable() { BrowserImageCodec.enabled = true }

@MainActor @_cdecl("rune_web_image_next")
func runeWebImageNext() -> Int { BrowserImageCodec.next() }

@MainActor @_cdecl("rune_web_image_preflight")
func runeWebImagePreflight(_ id: UInt32, _ length: Int, _ svg: Int32) -> Int {
    BrowserImageCodec.preflight(id, length: length, svg: svg != 0)
}

@MainActor @_cdecl("rune_web_image_frame")
func runeWebImageFrame(_ id: UInt32, _ width: UInt32, _ height: UInt32, _ duration: Double) -> Int32 {
    BrowserImageCodec.append(id, width: width, height: height, duration: duration)
}

@MainActor @_cdecl("rune_web_image_apng")
func runeWebImageAPNG(_ id: UInt32, _ length: Int, _ limit: UInt32) -> Int32 {
    BrowserImageCodec.portablePNG(id, length: length, limit: limit)
}

@MainActor @_cdecl("rune_web_image_finish")
func runeWebImageFinish(_ id: UInt32, _ plays: UInt32, _ errorLength: Int) {
    var message: String?
    if errorLength != 0 {
        if errorLength > 0, errorLength <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer {
            message = String(decoding: UnsafeRawBufferPointer(start: bytes, count: errorLength), as: UTF8.self)
        } else {
            message = "browser image decoder failed"
        }
    }
    BrowserImageCodec.finish(id, error: message, plays: plays)
}
#endif
