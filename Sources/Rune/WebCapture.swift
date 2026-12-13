import Foundation

/// Browser readbacks are issued after all UI passes have drawn. A WebGPU map may
/// complete later, including out of order relative to other requests or resizes.
@MainActor
final class WebCaptureQueue {
    struct Request {
        let token: UInt32
        let region: SIMD4<UInt32>
        let packetLength: UInt32
    }

    private struct Readback {
        let request: Request
        let frame: PendingFrameCapture?
        let subtreeID: UInt64?
        let scale: Float
    }

    private var next: UInt32 = 0
    private var outstanding: [UInt32: Readback] = [:]
    private var packets: [UInt32: WebScenePacket] = [:]
    private let setHosted: (Bool) -> Void
    private let takeFrames: () -> [PendingFrameCapture]
    private let scale: () -> Float
    private let takeSubtrees: (Int) -> [(UInt64, RenderFrame)]
    private let answerFrame: (UInt64, Result<CapturedData, CaptureError>) -> Void
    private let answerSubtree: (UInt64, SubtreeReadback) -> Void

    private(set) var enabled = false

    init<State>(_ host: WebAppHost<State>) {
        let runtime = host.runtime
        setHosted = { [weak host] value in
            host?.browserCaptures = value
            runtime.setCaptureHosted(value)
        }
        takeFrames = {
            runtime.hasPendingFrameCaptures ? runtime.takeFrameCaptures() : []
        }
        scale = { max(0.5, runtime.pixelScale) }
        takeSubtrees = { maxDimension in
            guard runtime.hasPendingSubtreeCaptures else { return [] }
            return runtime.preparePendingSubtreeCaptures(maxDimension: maxDimension).prepared
        }
        answerFrame = { runtime.answerCapturedData(id: $0, result: $1) }
        answerSubtree = { runtime.resolveSubtreeCapture($0, $1) }
    }

    func enable() {
        guard !enabled else { return }
        enabled = true
        setHosted(true)
    }

    private func reserveToken() -> UInt32 {
        repeat { next &+= 1 } while next == 0 || outstanding[next] != nil
        return next
    }

    /// Cropping happens before GPU allocation. Serialize subtree scenes against
    /// a fresh atlas history so they never depend on the visible window's cache.
    func begin(width: UInt32, height: UInt32, maxDimension: Int) -> [Request] {
        guard enabled else { return [] }
        let frames = takeFrames()
        let subtrees = takeSubtrees(maxDimension)
        guard !frames.isEmpty || !subtrees.isEmpty else { return [] }
        let scale = scale()
        var result = [Request]()
        result.reserveCapacity(frames.count + subtrees.count)
        for frame in frames {
            switch FrameCapture.cropRect(frame.rect, scale: scale, size: (width, height)) {
            case let .failure(error):
                answerFrame(frame.id, .failure(error))
            case let .success(region):
                guard let count = pixelsRGBAByteLen(region.z, region.w), count <= Int32.max else {
                    answerFrame(frame.id, .failure(.failed("capture buffer size overflow")))
                    continue
                }
                let request = Request(token: reserveToken(), region: region, packetLength: 0)
                outstanding[request.token] = Readback(request: request, frame: frame, subtreeID: nil, scale: scale)
                result.append(request)
            }
        }
        for (id, scene) in subtrees {
            do {
                let uploads = WebAtlasHistory().prepare(scene, force: true, patches: false)
                guard let packet = try WebScenePacket(scene: scene, glyphUpdate: uploads.glyph, imageUpdate: uploads.image,
                                                      sequence: uploads.sequence, pageUpdates: uploads.images,
                                                      glyphTransfers: uploads.glyphs),
                      let count = UInt32(exactly: packet.byteCount), count <= Int32.max else {
                    throw SubtreeCaptureError("subtree exceeds the browser packet limit")
                }
                let region = SIMD4<UInt32>(0, 0, UInt32(scene.width), UInt32(scene.height))
                let request = Request(token: reserveToken(), region: region, packetLength: count)
                outstanding[request.token] = Readback(request: request, frame: nil, subtreeID: id, scale: scale)
                packets[request.token] = packet
                result.append(request)
            } catch {
                answerSubtree(id, .failure(SubtreeCaptureError("could not prepare the subtree: \(error)")))
            }
        }
        return result
    }

    func takePacket(_ token: UInt32) -> WebScenePacket? { packets.removeValue(forKey: token) }

    /// Both browser GPU backends present premultiplied sRGB bytes, including
    /// when shader blending itself was performed in a linear intermediate.
    @discardableResult
    func finish(_ token: UInt32, format: CaptureFormat, bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let read = outstanding[token] else { return false }
        let region = read.request.region
        guard let count = pixelsRGBAByteLen(region.z, region.w), count == bytes.count,
              format == .rgba8Unorm || format == .bgra8Unorm else {
            return fail(token, .unsupportedFormat)
        }
        let result = FrameCapture.decodeData(bytes, rowBytes: Int(region.z) * 4,
            region: SIMD4<UInt32>(0, 0, region.z, region.w), format: format, srgbBlend: true,
            scale: read.scale, kind: read.frame?.kind ?? .srgb8)
        return resolve(token, result)
    }

    @discardableResult
    func fail(_ token: UInt32, _ error: CaptureError) -> Bool {
        resolve(token, .failure(error))
    }

    private func resolve(_ token: UInt32, _ result: Result<CapturedData, CaptureError>) -> Bool {
        guard let read = outstanding.removeValue(forKey: token) else { return false }
        packets.removeValue(forKey: token)
        if let frame = read.frame {
            answerFrame(frame.id, result)
        } else if let id = read.subtreeID {
            let pixels = result.flatMap { $0.bytes() }.map {
                Pixels.fromRGBA(width: $0.width, height: $0.height, rgba: $0.rgba)
            }
            answerSubtree(id, pixels.mapError { SubtreeCaptureError("subtree readback failed: \($0)") })
        }
        return true
    }

    func discard(_ error: CaptureError) {
        for token in Array(outstanding.keys) { fail(token, error) }
    }

    func close() {
        guard enabled else { return }
        enabled = false
        discard(.windowClosed)
        setHosted(false)
    }
}

#if os(WASI)
@MainActor @_cdecl("rune_web_enable_captures")
func runeWebEnableCaptures() { RuneWebReactor.session?.captures.enable() }

/// Six little-endian words per request. A zero packet length selects the
/// visible framebuffer. Nonzero lengths describe self-contained subtree scenes.
@MainActor @_cdecl("rune_web_capture_requests")
func runeWebCaptureRequests(_ width: UInt32, _ height: UInt32, _ maxDimension: Int) -> Int {
    guard let queue = RuneWebReactor.session?.captures else { return 0 }
    let requests = queue.begin(width: width, height: height, maxDimension: maxDimension)
    guard !requests.isEmpty else { return 0 }
    guard requests.count <= Int.max / 24, let raw = RuneWebReactor.reserve(requests.count * 24) else {
        for request in requests { queue.fail(request.token, .failed("could not allocate the capture request list")) }
        return 0
    }
    let words = raw.assumingMemoryBound(to: UInt32.self)
    for (i, request) in requests.enumerated() {
        words[6 * i] = request.token.littleEndian
        for j in 0..<4 { words[6 * i + j + 1] = request.region[j].littleEndian }
        words[6 * i + 5] = request.packetLength.littleEndian
    }
    return requests.count
}

@MainActor @_cdecl("rune_web_capture_packet")
func runeWebCapturePacket(_ token: UInt32) -> Int {
    guard let queue = RuneWebReactor.session?.captures, let packet = queue.takePacket(token),
          let bytes = RuneWebReactor.reserve(packet.byteCount) else { return 0 }
    packet.write(to: bytes)
    return packet.byteCount
}

@MainActor @_cdecl("rune_web_capture_result")
func runeWebCaptureResult(_ token: UInt32, _ format: Int32, _ length: Int) -> Int32 {
    guard let queue = RuneWebReactor.session?.captures else { return 0 }
    guard format == 0 || format == 1, length > 0, length <= RuneWebReactor.capacity,
          let bytes = RuneWebReactor.buffer else {
        let error: CaptureError = format == -2 ? .deviceLost : .unsupportedSurface
        return queue.fail(token, error) ? 1 : 0
    }
    let source = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: length)
    return queue.finish(token, format: format == 1 ? .bgra8Unorm : .rgba8Unorm, bytes: source) ? 1 : 0
}
#endif
