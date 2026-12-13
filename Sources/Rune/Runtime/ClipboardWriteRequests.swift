import Foundation

/// Native image sources retain the same storage as their view. Conversion
/// happens at clipboard time, where a pending or failed decode can be reported.
internal enum PendingClipboardImage: Sendable {
    case pixels(Pixels)
    case image(CachedImage)

    func extractPixels() -> Result<CopyPixels, CopyImageError> {
        func convert(_ data: CopyPixels) -> Result<CopyPixels, CopyImageError> {
            guard ClipboardImage.validSize(width: data.width, height: data.height) else { return .failure(.tooLarge) }
            return .success(data)
        }
        switch self {
        case .pixels(let raster):
            return raster.withCopyPixels(convert) ?? .failure(.notReady)
        case .image(let image):
            if let error = image.error { return .failure(.decodeFailed(ImageError(error.message))) }
            guard image.isReady else { return .failure(.notReady) }
            return image.withCopyPixels(convert) ?? .failure(.notReady)
        }
    }

    func encode() -> Result<ClipboardImage, CopyImageError> {
        extractPixels().flatMap { data in
            ClipboardImage.encodeRGBA(width: data.width, height: data.height, rgba: Data(data.toStraightRGBA()))
        }
    }
}

internal final class ClipboardWriteReply {
    typealias Callback = (inout Any, Result<Void, CopyImageError>, inout Tx) -> Void
    private var callback: Callback?
    init(_ callback: @escaping Callback) { self.callback = callback }
    func take() -> Callback? {
        defer { callback = nil }
        return callback
    }
}

/// The last request in a merged transaction owns the write. Earlier
/// callbacks remain in order and receive superseded instead.
internal struct TxCopyImageRequest {
    var source: PendingClipboardImage?
    var reply: ClipboardWriteReply?
    var superseded = false
}

extension Tx {
    internal var hasPendingCopy: Bool {
        clipboardWrite != nil || runtimeActions[txSecretCopyKey] != nil || copyImageRequests.last?.superseded == false
    }

    internal mutating func supersedeCopy() {
        if let previous = runtimeActions["richClipboardWrite"] as? RichClipboardPayload {
            previous.offer?.fireLost()
        }
        if let previous = runtimeActions[txSecretCopyKey] as? TxSecretCopy {
            previous.slot.markReleased(.replaced)
        }
        clipboardWrite = nil
        runtimeActions["richClipboardWrite"] = nil
        runtimeActions[txSecretCopyKey] = nil
        if let last = copyImageRequests.indices.last, !copyImageRequests[last].superseded {
            if copyImageRequests[last].reply == nil {
                copyImageRequests.removeLast()
            } else {
                copyImageRequests[last].source = nil
                copyImageRequests[last].superseded = true
            }
        }
    }

    public mutating func copy(_ text: String) { copyText(text) }

    public mutating func copyRich(_ content: ClipboardContent) { copyRich(RichClipboardPayload(content: content)) }

    public mutating func copyThen<S>(
        _ text: String, _ onResult: @escaping (inout S, Result<Void, CopyError>, inout Tx) -> Void
    ) {
        copyText(text)
        attachCopyReply(onResult)
    }

    public mutating func copyRichThen<S>(
        _ content: ClipboardContent, _ onResult: @escaping (inout S, Result<Void, CopyError>, inout Tx) -> Void
    ) {
        copyRich(content)
        attachCopyReply(onResult)
    }

    internal mutating func attachCopyReply<S>(
        _ onResult: @escaping (inout S, Result<Void, CopyError>, inout Tx) -> Void
    ) {
        copyImageRequests.append(TxCopyImageRequest(source: nil, reply: ClipboardWriteReply { app, result, tx in
            guard var state = app as? S else { return }
            let status = result.mapError { failure -> CopyError in
                switch failure {
                case .superseded: .superseded
                case .failed(let message): .failed(message)
                default: .failed(String(describing: failure))
                }
            }
            onResult(&state, status, &tx)
            app = state
        }))
    }

    public mutating func copyImage(_ image: CachedImage) {
        enqueueImage(.image(image), reply: nil)
    }

    public mutating func copyImageThen<S>(
        _ image: CachedImage,
        _ onResult: @escaping (inout S, Result<Void, CopyImageError>, inout Tx) -> Void
    ) {
        enqueueImage(.image(image), then: onResult)
    }

    internal mutating func enqueueImage(_ image: PendingClipboardImage, reply: ClipboardWriteReply?) {
        supersedeCopy()
        copyImageRequests.append(TxCopyImageRequest(source: image, reply: reply))
    }

    internal mutating func enqueueImage<S>(
        _ image: PendingClipboardImage, then onResult: @escaping (inout S, Result<Void, CopyImageError>, inout Tx) -> Void
    ) {
        enqueueImage(image, reply: ClipboardWriteReply { app, status, tx in
            guard var state = app as? S else { return }
            onResult(&state, status, &tx)
            app = state
        })
    }

    /// Clears the secret currently owned by this application. A later copy
    /// in the same transaction is evaluated after the clear.
    public mutating func clearSecretClipboard() {
        if let secret = runtimeActions[txSecretCopyKey] as? TxSecretCopy {
            runtimeActions[txSecretCopyKey] = nil
            secret.slot.markReleased(.cleared)
        }
        runtimeActions["clearSecretClipboard"] = true
    }
}

extension Tx {
    public mutating func copyThenErased(
        _ text: String, _ onResult: @escaping (inout StateAccess, Result<Void, CopyError>, inout Tx) -> Void
    ) {
        copyThen(text) { (app: inout Any, status, tx) in StateAccess.erased(&app) { onResult(&$0, status, &tx) } }
    }

    public mutating func copyRichThenErased(
        _ content: ClipboardContent, _ onResult: @escaping (inout StateAccess, Result<Void, CopyError>, inout Tx) -> Void
    ) {
        copyRichThen(content) { (app: inout Any, status, tx) in StateAccess.erased(&app) { onResult(&$0, status, &tx) } }
    }

    public mutating func copyFormatsThenErased(
        _ offer: ClipboardOffer, _ onResult: @escaping (inout StateAccess, Result<Void, CopyError>, inout Tx) -> Void
    ) {
        copyFormatsThen(offer) { (app: inout Any, status, tx) in StateAccess.erased(&app) { onResult(&$0, status, &tx) } }
    }

    public mutating func copyImageThenErased(
        _ image: CachedImage, _ onResult: @escaping (inout StateAccess, Result<Void, CopyImageError>, inout Tx) -> Void
    ) {
        copyImageThen(image) { (app: inout Any, status, tx) in StateAccess.erased(&app) { onResult(&$0, status, &tx) } }
    }

    public mutating func copyImageThenErased(
        _ pixels: Pixels, _ onResult: @escaping (inout StateAccess, Result<Void, CopyImageError>, inout Tx) -> Void
    ) {
        copyImageThen(pixels) { (app: inout Any, status, tx) in StateAccess.erased(&app) { onResult(&$0, status, &tx) } }
    }

    public mutating func readClipboardErased(
        _ body: @escaping (inout StateAccess, ClipboardContent, inout Tx) -> Void
    ) {
        readClipboard { (app: inout Any, content, tx) in StateAccess.erased(&app) { body(&$0, content, &tx) } }
    }

    public mutating func clipboardFormatsErased(
        _ body: @escaping (inout StateAccess, [String], inout Tx) -> Void
    ) {
        clipboardFormats { (app: inout Any, types, tx) in StateAccess.erased(&app) { body(&$0, types, &tx) } }
    }

    public mutating func readClipboardFormatErased(
        _ mime: String, _ body: @escaping (inout StateAccess, Data?, inout Tx) -> Void
    ) {
        readClipboardFormat(mime) { (app: inout Any, value, tx) in StateAccess.erased(&app) { body(&$0, value, &tx) } }
    }

    public mutating func readPrimarySelectionErased(
        _ body: @escaping (inout StateAccess, String?, inout Tx) -> Void
    ) {
        readPrimarySelection { (app: inout Any, value, tx) in StateAccess.erased(&app) { body(&$0, value, &tx) } }
    }

    public mutating func readPrimarySelectionFormatErased(
        _ mime: String, _ body: @escaping (inout StateAccess, Data?, inout Tx) -> Void
    ) {
        readPrimarySelectionFormat(mime) { (app: inout Any, value, tx) in StateAccess.erased(&app) { body(&$0, value, &tx) } }
    }
}

/// Encoded image results cross to the host through this queue. State
/// closures and native pasteboard commits stay on the owning runtime.
internal final class ClipboardImageReplies: @unchecked Sendable {
    struct Reply: Sendable {
        var stamp: ClipboardWriteStamp
        var board: Clipboard
        var result: Result<ClipboardImage, CopyImageError>
    }
    private let lock = NSLock()
    private var ready: [Reply] = []
    var hasReplies: Bool { lock.withLock { !ready.isEmpty } }
    func send(_ reply: Reply) { lock.withLock { ready.append(reply) } }
    func take() -> [Reply] {
        lock.withLock {
            defer { ready = [] }
            return ready
        }
    }
}

extension Runtime {
    internal func applyClipboardWrites(_ tx: Tx) {
        if tx.runtimeActions["clearSecretClipboard"] as? Bool == true {
            clipboardRouting.copies.pendingConcealed?.slot.markReleased(.cleared)
            clipboardRouting.copies.pendingConcealed = nil
            _ = boundClipboard?.clearCurrentSecret()
            pollSecretCopy()
        }
        // Superseded callbacks still run even though their payloads are gone.
        for request in tx.copyImageRequests where request.superseded {
            deliverClipboardWrite(request.reply, result: .failure(.superseded))
        }
        let last = tx.copyImageRequests.last.flatMap { $0.superseded ? nil : $0 }
        if let reply = last?.reply, clipboardRouting.copies.hostWrites?.pending?.original === reply {
            // Swift transactions have value semantics but a shared one-shot callback.
            return
        }
        if let source = last?.source {
            // The browser requires navigator.clipboard.write in the activating
            // event. Keep the source alive until the page requests its pixels.
            if clipboardRouting.copies.webHost, boundClipboard == nil, !OffscreenScope.dialogsSuppressed {
                supersedeHostCopy()
                supersedeWebCopy()
                clipboardRouting.copies.webImage = source
                clipboardRouting.copies.webReply = last?.reply
                clipboardRouting.copies.pendingConcealed?.slot.markReleased(.replaced)
                clipboardRouting.copies.pendingConcealed = nil
                copyRequest = nil
                return
            }
            if let reply = last?.reply, boundClipboard == nil, !OffscreenScope.dialogsSuppressed {
                supersedeHostCopy()
                clipboardRouting.copies.pendingConcealed?.slot.markReleased(.replaced)
                clipboardRouting.copies.pendingConcealed = nil
                copyRequest = nil
                latchHostCopy(ClipboardWrite(image: source), reply: reply)
                return
            }
            #if !os(WASI)
            if let board = boundClipboard?.forwardTarget, board.kind == .system, !OffscreenScope.dialogsSuppressed {
                let stamp = board.beginAsyncWrite()
                let replies = clipboardRouting.copies.images ?? ClipboardImageReplies()
                clipboardRouting.copies.images = replies
                if let reply = last?.reply { clipboardRouting.copies.callbacks[stamp.generation] = reply }
                ClipboardWorker.shared.submit { [weak replies, waker] in
                    guard let replies else { return }
                    let result = source.encode()
                    replies.send(.init(stamp: stamp, board: board, result: result))
                    waker.wake()
                }
                return
            }
            #endif
            switch source.encode() {
            case .failure(let error):
                deliverClipboardWrite(last?.reply, result: .failure(error))
            case .success(let image):
                writeClipboardPayload(RichClipboardPayload(image: image), reply: last?.reply)
            }
        } else if let payload = tx.runtimeActions["richClipboardWrite"] as? RichClipboardPayload {
            writeClipboardPayload(payload, reply: last?.reply)
        } else if let content = tx.clipboardWrite {
            writeClipboardPayload(RichClipboardPayload(content: content), reply: last?.reply)
        }
    }

    private func writeClipboardPayload(_ payload: RichClipboardPayload, reply: ClipboardWriteReply?) {
        let status = recordCopyResult(payload)
        if clipboardRouting.copies.webHost, boundClipboard == nil, !OffscreenScope.dialogsSuppressed {
            clipboardRouting.copies.webReply = reply
            return
        }
        if let reply, boundClipboard == nil, !OffscreenScope.dialogsSuppressed, case .success = status {
            latchHostCopy(ClipboardWrite(payload: payload), reply: reply)
            return
        }
        deliverClipboardWrite(reply, result: status.mapError { issue in
            switch issue {
            case .superseded: .superseded
            case .failed(let message): .failed(message)
            }
        })
    }

    internal func completeClipboardImages() {
        guard let replies = clipboardRouting.copies.images, replies.hasReplies else { return }
        for value in replies.take() {
            let callback = clipboardRouting.copies.callbacks.removeValue(forKey: value.stamp.generation)
            guard boundClipboard?.forwardTarget === value.board else {
                deliverClipboardWrite(callback, result: .failure(.superseded))
                continue
            }
            let result = value.result.flatMap { image in
                let status = value.board.commitImageWrite(image, stamp: value.stamp)
                if case .success = status { recordCompletedCopy(RichClipboardPayload(image: image)) }
                return status
            }
            deliverClipboardWrite(callback, result: result)
        }
    }

    /// Supersede only writes which haven't crossed the browser host boundary.
    /// Once submitted, ordinary writes receive the actual browser response.
    internal func supersedeWebCopy() {
        guard clipboardRouting.copies.webHost else { return }
        if copyRequest != nil { richClipboard.offer?.fireLost() }
        let reply = clipboardRouting.copies.webReply
        clipboardRouting.copies.webReply = nil
        clipboardRouting.copies.webImage = nil
        deliverClipboardWrite(reply, result: .failure(.superseded))
    }

    internal func deliverClipboardWrite(_ reply: ClipboardWriteReply?, result: Result<Void, CopyImageError>) {
        guard let completion = reply?.take() else { return }
        clipboardEffectDeliver { state, tx in completion(&state, result, &tx) }
    }
}
