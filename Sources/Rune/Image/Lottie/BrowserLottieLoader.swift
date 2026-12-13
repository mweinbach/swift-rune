#if os(WASI)
import Foundation

/// A per-reactor queue. Each request is delivered in the shared WASI transfer
/// buffer only after other frame readers have finished. Cancellation is also
/// queued because a handle can go away while Swift is drawing a frame.
enum BrowserLottieLoader {
    struct Request {
        weak var handle: Lottie?
        let maxBytes: Int
        let finish: @Sendable (Result<Data, LottieError>) -> Void
    }

    nonisolated(unsafe) static var enabled = false
    nonisolated(unsafe) private static var nextId: UInt32 = 0
    nonisolated(unsafe) private static var pending: [UInt32: Request] = [:]
    nonisolated(unsafe) private static var queue = QueueDeque<(UInt32, String?)>()
    static var canStart: Bool { enabled && !queue.isEmpty }

    static func fetch(_ url: String, maxBytes: Int, handle: Lottie,
                      finish: @escaping @Sendable (Result<Data, LottieError>) -> Void) {
        guard enabled else {
            finish(.failure(.io("Lottie fetch requires a mounted browser host")))
            return
        }
        repeat { nextId &+= 1 } while nextId == 0 || pending[nextId] != nil
        handle.fetchId = nextId
        pending[nextId] = Request(handle: handle, maxBytes: max(0, maxBytes), finish: finish)
        queue.pushBack((nextId, url))
        WASIEventLoop.wake(after: 0)
    }

    static func cancel(_ id: UInt32) {
        if pending.removeValue(forKey: id) != nil {
            queue.pushBack((id, nil))
            WASIEventLoop.wake(after: 0)
        }
    }

    @MainActor static func next() -> Int {
        while let (id, url) = queue.popFront() {
            if url != nil, pending[id] == nil { continue }
            let bytes = (url ?? "").utf8
            guard bytes.count <= Int.max - 12, let buffer = RuneWebReactor.reserve(12 + bytes.count) else {
                let request = pending.removeValue(forKey: id)
                request?.handle?.fetchId = 0
                request?.finish(.failure(.io("Lottie request exceeds the browser buffer limit")))
                continue
            }
            let words = buffer.assumingMemoryBound(to: UInt32.self)
            words[0] = id
            words[1] = UInt32(clamping: pending[id]?.maxBytes ?? 0)
            words[2] = url == nil ? 1 : 0
            Array(bytes).withUnsafeBytes { raw in
                if let start = raw.baseAddress, !raw.isEmpty {
                    buffer.advanced(by: 12).copyMemory(from: start, byteCount: raw.count)
                }
            }
            return 12 + bytes.count
        }
        return 0
    }

    @MainActor static func settle(_ id: UInt32, status: Int32, length: Int) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.handle?.fetchId = 0
        if status == 0, length > request.maxBytes {
            request.finish(.failure(.archiveSizeLimitExceeded(bytes: length, max: request.maxBytes)))
        } else if length >= 0, length <= RuneWebReactor.capacity, let buffer = RuneWebReactor.buffer {
            if status == 0 {
                request.finish(.success(Data(bytes: buffer, count: length)))
            } else {
                let message = String(decoding: UnsafeRawBufferPointer(start: buffer, count: min(1024, length)), as: UTF8.self)
                request.finish(.failure(status == 2 ? .urlRejected(message) : .io(message)))
            }
        } else {
            request.finish(.failure(.io("invalid browser Lottie response")))
        }
        RuneWebReactor.session?.requestPaint()
        WASIEventLoop.wake(after: 0)
    }

    static func reset() {
        enabled = false
        let requests = pending.values
        pending.removeAll()
        queue = .init()
        for request in requests {
            request.handle?.fetchId = 0
            request.finish(.failure(.cancelled))
        }
    }
}

@MainActor @_cdecl("rune_web_lottie_enable")
func runeWebLottieEnable() { BrowserLottieLoader.enabled = true }

@MainActor @_cdecl("rune_web_lottie_next")
func runeWebLottieNext() -> Int { BrowserLottieLoader.next() }

@MainActor @_cdecl("rune_web_lottie_finish")
func runeWebLottieFinish(_ id: UInt32, _ status: Int32, _ length: Int) {
    BrowserLottieLoader.settle(id, status: status, length: length)
}
#endif
