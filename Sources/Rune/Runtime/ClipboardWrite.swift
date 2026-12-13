// crates/rune-transfer/src/clipboard/write.rs
// crates/rune/src/runtime/frame/latch.rs
import Foundation

/// A host reply travels with the copy until the clipboard accepts or rejects it.
/// Multiple copies of a write still deliver just one answer to the caller.
public final class CopyReply: @unchecked Sendable {
    public typealias Sender = @Sendable (UInt64, Result<Void, CopyImageError>) -> Bool

    public let id: UInt64
    private let lock = NSLock()
    private let wake: @Sendable () -> Void
    private var sender: Sender?

    public init(id: UInt64, sender: @escaping Sender, wake: @escaping @Sendable () -> Void) {
        self.id = id
        self.sender = sender
        self.wake = wake
    }

    public func send(_ result: Result<Void, CopyImageError>) {
        let callback = lock.withLock {
            defer { sender = nil }
            return sender
        }
        if callback?(id, result) == true { wake() }
    }
}

/// A single clipboard write. An image stays in its original storage until
/// encoding on the destination thread. Concealed items carry no rich forms.
public struct ClipboardWrite: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    internal private(set) var payload: RichClipboardPayload
    internal private(set) var pendingImage: PendingClipboardImage?
    fileprivate var secretCopy: TxSecretCopy?
    fileprivate var reply: CopyReply?
    public private(set) var copyImageId: UInt64?

    public init(_ content: ClipboardContent) {
        self.init(payload: RichClipboardPayload(content: content))
    }

    public init(content: ClipboardContent) {
        self.init(content)
    }

    internal init(payload: RichClipboardPayload) {
        self.payload = payload
    }

    fileprivate init(secret: TxSecretCopy) {
        self.init(payload: RichClipboardPayload(text: secret.text, isConcealed: true))
        secretCopy = secret
    }

    internal init(image: PendingClipboardImage) {
        self.init(ClipboardContent(""))
        pendingImage = image
    }

    public static func offer(_ offer: ClipboardOffer) -> Self {
        Self(payload: RichClipboardPayload(offer: offer))
    }

    public static func image(_ image: CachedImage) -> Self {
        Self(image: .image(image))
    }

    public static func pixels(_ pixels: Pixels) -> Self {
        Self(image: .pixels(pixels))
    }

    /// The hold shares its cancellation and ownership route with every copy
    /// of the pending write, without retaining the text itself.
    public static func secret(_ text: String, clearAfter: Duration) -> (Self, SecretClipboardHold) {
        let copy = TxSecretCopy(text: text, clearAfter: clearAfter)
        return (Self(secret: copy), SecretClipboardHold(slot: copy.slot))
    }

    public var content: ClipboardContent { payload.content }
    public var clipboardOffer: ClipboardOffer? { payload.offer }
    public var hasPendingImage: Bool { pendingImage != nil }
    public var hasOwnPills: Bool { content.html?.contains("<span data-pill=") == true }
    public var isSecret: Bool { secretCopy != nil }
    public var slot: SecretSlot? { secretCopy?.slot }
    public var description: String {
        if let secretCopy { return secretCopy.description }
        return "ClipboardWrite(pendingImage: \(hasPendingImage))"
    }
    public var debugDescription: String { description }

    public func bind(_ route: any SecretClipboardRoute) { slot?.bindOnce(route) }
    public func fireLost() { clipboardOffer?.fireLost() }

    /// Monotonic identifier for a write with a completion callback.
    /// Fire-and-forget copies leave this unset.
    public func id() -> UInt64? { copyImageId }

    public mutating func setCopyImageId(_ id: UInt64) { copyImageId = id }

    public mutating func takeCopyImageId() -> UInt64? {
        defer { copyImageId = nil }
        return copyImageId
    }

    public mutating func attachCopyReply(_ value: CopyReply) { reply = value }

    /// Consumes the pending source even on failure. A clipboard host must
    /// leave the previous clipboard item alone if encoding failed.
    public mutating func encodeImage() -> Result<Void, CopyImageError> {
        guard let source = pendingImage else { return .success(()) }
        pendingImage = nil
        switch source.encode() {
        case .failure(let error): return .failure(error)
        case .success(let image):
            payload = RichClipboardPayload(image: image)
            return .success(())
        }
    }
}

extension Clipboard {
    /// Writes the full payload, preserving ownership notices, concealed-copy
    /// cancellation, and the result of a deferred image conversion.
    @discardableResult
    public func write(_ request: ClipboardWrite) -> Result<Void, CopyImageError> {
        let result = commitClipboardWrite(request)
        request.reply?.send(result)
        return result
    }

    private func commitClipboardWrite(_ request: ClipboardWrite) -> Result<Void, CopyImageError> {
        if let secret = request.secretCopy {
            guard !secret.slot.isCancelled else {
                secret.slot.settleDroppedUnwritten()
                return .failure(.superseded)
            }
            let handle = writeSecret(secret.text, ttlSeconds: secret.clearAfter)
            handle.bind(secret.slot)
            if case .failed(let reason) = handle.state { return .failure(.failed(reason)) }
            return .success(())
        }
        var write = request
        if case .failure(let error) = write.encodeImage() { return .failure(error) }
        return writeRichResult(write.payload).mapError {
            switch $0 {
            case .superseded: .superseded
            case .failed(let message): .failed(message)
            }
        }
    }
}

/// Only the owning Runtime touches this queue. Issued IDs are independent of
/// native pasteboard generation numbers and browser submission receipts.
internal final class ClipboardHostWrites {
    struct Pending {
        let original: ClipboardWriteReply
        let reply: ClipboardWriteReply
        let write: ClipboardWrite
    }

    var pending: Pending?
    var issued: [UInt64: ClipboardWriteReply] = [:]
    var hasExternalHost = false
    private var lastID: UInt64 = 0

    func latch(_ write: ClipboardWrite, reply: ClipboardWriteReply) {
        guard let callback = reply.take() else { return }
        repeat { lastID &+= 1 } while lastID == 0 || issued[lastID] != nil
        var value = write
        value.setCopyImageId(lastID)
        pending = Pending(original: reply, reply: ClipboardWriteReply(callback), write: value)
    }
}

extension Runtime {
    internal func latchHostCopy(_ write: ClipboardWrite, reply: ClipboardWriteReply) {
        let host = clipboardRouting.copies.hostWrites ?? ClipboardHostWrites()
        clipboardRouting.copies.hostWrites = host
        host.latch(write, reply: reply)
    }

    internal func supersedeHostCopy() {
        guard let host = clipboardRouting.copies.hostWrites, let pending = host.pending else { return }
        host.pending = nil
        pending.write.fireLost()
        deliverClipboardWrite(pending.reply, result: .failure(.superseded))
    }

    /// Preserve the Swift in-memory clipboard when no host has taken ownership.
    /// A claimed write can only be completed by its originating host.
    internal func settleLocalClipboardWrite(force: Bool = false) {
        guard let host = clipboardRouting.copies.hostWrites, force || !host.hasExternalHost,
              let pending = host.pending else { return }
        host.pending = nil
        var write = pending.write
        if write.hasPendingImage {
            let result = write.encodeImage()
            if case .success = result { recordCompletedCopy(write.payload) }
            deliverClipboardWrite(pending.reply, result: result)
        } else {
            deliverClipboardWrite(pending.reply, result: .success(()))
        }
    }

    /// Resolve a write returned by takeClipboardWrite(). The callback runs
    /// on the next input turn. Unknown, untaken and completed IDs are ignored.
    @discardableResult
    public func completeCopy(_ id: UInt64, result: Result<Void, CopyError>) -> Bool {
        guard let reply = clipboardRouting.copies.hostWrites?.issued.removeValue(forKey: id) else { return false }
        deliverClipboardWrite(reply, result: result.mapError { error in
            switch error {
            case .superseded: .superseded
            case .failed(let reason): .failed(reason)
            }
        })
        return true
    }

    @discardableResult
    public func completeCopy(_ id: UInt64, _ result: Result<Void, CopyError>) -> Bool {
        completeCopy(id, result: result)
    }

    /// Takes the queued write once, retaining rich formats and any secret
    /// expiry or ownership routing. A bound clipboard consumes its own
    /// writes. The browser likewise owns writes awaiting a browser reply.
    /// Taking a callback-bearing write selects external delivery for later
    /// unbound writes. Return the result to completeCopy(_:result:).
    public func takeClipboardWrite() -> ClipboardWrite? {
        guard clipboardRouting.copies.webReply == nil else { return nil }
        if let host = clipboardRouting.copies.hostWrites, let pending = host.pending,
           let id = pending.write.id() {
            host.pending = nil
            host.hasExternalHost = true
            host.issued[id] = pending.reply
            copyRequest = nil
            return pending.write
        }
        if let secret = clipboardRouting.copies.pendingConcealed {
            clipboardRouting.copies.pendingConcealed = nil
            return ClipboardWrite(secret: secret)
        }
        if let source = clipboardRouting.copies.webImage {
            clipboardRouting.copies.webImage = nil
            return ClipboardWrite(image: source)
        }
        guard let text = takeCopyRequest() else { return nil }
        if text.utf8.elementsEqual(richClipboard.content.text.utf8) {
            return ClipboardWrite(payload: richClipboard)
        }
        return ClipboardWrite(ClipboardContent(text))
    }
}
