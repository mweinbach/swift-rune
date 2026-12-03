import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if os(macOS)
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#elseif canImport(UIKit)
import UIKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#elseif canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

// MARK: - 1. Rich Clipboard & Secret Pasteboard

/// PNG-encoded image payload for clipboard and drag-out operations (`rune::clipboard::ClipboardImage`).
public struct ClipboardImage: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public let pngData: Data

    public static let maxImageBytes: Int = 32 * 1024 * 1024
    public static let maxImagePixels: UInt64 = 64 * 1024 * 1024

    public init(width: UInt32, height: UInt32, pngData: Data) {
        self.width = width
        self.height = height
        self.pngData = pngData
    }

    /// Encodes straight-alpha RGBA8 pixels into PNG data. Returns `nil` if dimensions or byte count are invalid.
    public static func fromRGBA(width: UInt32, height: UInt32, rgba: Data) -> ClipboardImage? {
        guard width > 0, height > 0 else { return nil }
        let (pixelCount, overflow) = UInt64(width).multipliedReportingOverflow(by: UInt64(height))
        guard !overflow, pixelCount <= maxImagePixels else { return nil }
        let (expectedBytes, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOverflow, UInt64(rgba.count) == expectedBytes else { return nil }
        guard let png = encodeRGBAAsPNG(width: Int(width), height: Int(height), rgba: rgba),
              png.count <= maxImageBytes else {
            return nil
        }
        return ClipboardImage(width: width, height: height, pngData: png)
    }

    /// Encodes straight-alpha RGBA8 pixels into PNG data, reporting structured `CopyImageError`
    /// (`clipboard.rs`, `#2328`/`#2344`).
    public static func encodeRGBA(width: UInt32, height: UInt32, rgba: Data) -> Result<ClipboardImage, CopyImageError> {
        guard width > 0, height > 0 else {
            return .failure(.failed("empty image dimensions"))
        }
        let (pixelCount, overflow) = UInt64(width).multipliedReportingOverflow(by: UInt64(height))
        if overflow || pixelCount > maxImagePixels {
            return .failure(.tooLarge)
        }
        let (expectedBytes, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOverflow, UInt64(rgba.count) == expectedBytes else {
            return .failure(.failed("RGBA buffer length does not match dimensions"))
        }
        guard let png = encodeRGBAAsPNG(width: Int(width), height: Int(height), rgba: rgba) else {
            return .failure(.failed("PNG encoding failed"))
        }
        if png.count > maxImageBytes {
            return .failure(.tooLarge)
        }
        return .success(ClipboardImage(width: width, height: height, pngData: png))
    }

    /// Decodes PNG data into straight-alpha RGBA8 bytes, if valid.
    public func decodeRGBA() -> Data? {
        Self.decodeImageDataToRGBA(pngData)?.rgba
    }

    static func encodeRGBAAsPNG(width: Int, height: Int, rgba: Data) -> Data? {
        #if canImport(ImageIO)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        guard let provider = CGDataProvider(data: rgba as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable as CFMutableData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
        #else
        return try? PortablePNG.encode(width: width, height: height, rgba: Array(rgba))
        #endif
    }

    static func decodeImageDataToRGBA(_ data: Data) -> (width: Int, height: Int, rgba: Data)? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, UInt64(w) * UInt64(h) <= maxImagePixels else { return nil }
        var out = Data(count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let ok = out.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (w, h, out) : nil
        #else
        if let decoded = try? PortablePNG.decode(data) {
            return (decoded.width, decoded.height, Data(decoded.rgba))
        }
        return nil
        #endif
    }
}

/// Full rich clipboard payload supporting plain text, HTML, RTF, PNG image, file URLs,
/// custom MIME/UTI payloads, and concealed/secret pasteboard tagging.
public struct RichClipboardPayload: Sendable, Equatable {
    public var content: ClipboardContent
    public var image: ClipboardImage?
    public var files: [URL]
    public var customPayloads: [String: Data]
    public var isConcealed: Bool
    /// The multi-MIME offer this payload was made from (`ClipboardWrite::offer`, `Tx.copyFormats`):
    /// when set, writers put every offered MIME form on the clipboard in offer order and track its
    /// `onLost` notice; `content` is its standard-form projection.
    public var offer: ClipboardOffer? = nil

    /// A payload carrying every form of `offer` (`ClipboardWrite::offer`).
    public init(offer: ClipboardOffer) {
        let content = offer.toContent()
        self.init(content: content)
        var customs: [String: Data] = [:]
        for (mime, bytes) in content.customTypes { customs[mime] = bytes }
        self.customPayloads = customs
        self.offer = offer
    }

    public init(
        text: String = "",
        html: String? = nil,
        rtf: String? = nil,
        image: ClipboardImage? = nil,
        files: [URL] = [],
        customPayloads: [String: Data] = [:],
        isConcealed: Bool = false
    ) {
        self.content = ClipboardContent(text, html: html, rtf: rtf, image: image, files: files)
        self.image = image
        self.files = files
        self.customPayloads = customPayloads
        self.isConcealed = isConcealed
    }

    public init(
        content: ClipboardContent,
        image: ClipboardImage? = nil,
        files: [URL] = [],
        customPayloads: [String: Data] = [:],
        isConcealed: Bool = false
    ) {
        self.image = image ?? content.image
        self.files = files.isEmpty ? content.files : files
        self.content = content
        self.content.image = self.image
        self.content.files = self.files
        self.customPayloads = customPayloads
        self.isConcealed = isConcealed
    }

    public var isRich: Bool {
        content.html != nil || content.rtf != nil || image != nil || !files.isEmpty || !customPayloads.isEmpty
    }

    public var isEmpty: Bool {
        content.text.isEmpty && !isRich
    }

    /// Strips `<script>`, `<iframe>`, `<object>`, `<embed>`, and `on*` event attributes from untrusted HTML.
    public static func sanitizeHTML(_ html: String) -> String {
        var result = html
        let dangerousTags = ["script", "iframe", "object", "embed", "style"]
        for tag in dangerousTags {
            let pattern = "(?is)<\(tag)\\b[^>]*>.*?</\(tag)>"
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            let selfClosing = "(?is)<\(tag)\\b[^>]*/>"
            result = result.replacingOccurrences(of: selfClosing, with: "", options: .regularExpression)
        }
        result = result.replacingOccurrences(
            of: "(?is)\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)",
            with: "",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?is)javascript\\s*:",
            with: "",
            options: .regularExpression
        )
        return result
    }
}

/// Lifecycle state of a secret/concealed clipboard write (`rune::clipboard::SecretState`).
public enum SecretState: Sendable, Equatable {
    case pending
    case holding
    case cleared
    case replaced
    case failed(String)
}

/// Handle to a concealed/secret clipboard item that can auto-expire or be cleared explicitly.
public final class SecretClipboardHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var _state: SecretState
    private weak var clipboard: Clipboard?
    private let writtenChangeCount: Int

    init(state: SecretState, clipboard: Clipboard?, changeCount: Int) {
        self._state = state
        self.clipboard = clipboard
        self.writtenChangeCount = changeCount
    }

    public var state: SecretState {
        lock.lock()
        let current = _state
        lock.unlock()
        guard current == .holding, let cb = clipboard else { return current }
        if cb.changeCount != writtenChangeCount { markReplaced() }
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    func markCleared() {
        lock.lock()
        _state = .cleared
        lock.unlock()
    }

    func markReplaced() {
        lock.lock()
        if _state == .holding || _state == .pending {
            _state = .replaced
        }
        lock.unlock()
    }

    /// Clears the clipboard immediately if it still holds this secret item.
    @discardableResult
    public func clearNow() -> Bool {
        lock.lock()
        let current = _state
        lock.unlock()
        guard current == .holding else { return false }
        guard let cb = clipboard else { return false }
        if cb.clear(expected: writtenChangeCount) { return true }
        if cb.changeCount != writtenChangeCount { markReplaced() }
        return false
    }
}

/// Monotonic generation + OS revision guard preventing slow background encodes from overwriting
/// a newer in-app or external-app clipboard write (`clipboard.rs::WriteStamp`, `#2323`).
public struct ClipboardWriteStamp: Sendable, Equatable {
    public let generation: UInt64
    public let revisionBefore: UInt64?

    public init(generation: UInt64, revisionBefore: UInt64?) {
        self.generation = generation
        self.revisionBefore = revisionBefore
    }

    public func isSuperseded(latestGeneration: UInt64, currentRevision: UInt64?, lastOwnRevision: UInt64?) -> Bool {
        if latestGeneration != generation { return true }
        guard let before = revisionBefore, let now = currentRevision else { return false }
        return now != before && lastOwnRevision != now
    }
}

/// Rich clipboard backed by the host platform, with an in-memory backend for headless use.
public final class Clipboard: @unchecked Sendable {
    public enum BackendKind: Sendable, Equatable {
        case system
        case memory
    }

    /// Standard pasteboard marker type recognized by macOS clipboard managers to exclude secrets from history.
    public static let concealedPasteboardType = "org.nspasteboard.ConcealedType"

    public static let shared = Clipboard(kind: .system)

    /// Creates an isolated in-memory clipboard for headless runs and tests (`rune::clipboard::memory()`).
    public static func memory() -> Clipboard {
        Clipboard(kind: .memory)
    }

    /// The OS clipboard's current change counter when exposed without reading contents (`rune::clipboard::revision()`).
    /// Returns `Some(n)` on macOS (`NSPasteboard.changeCount`) and Windows/Linux when exposed; `nil` on iOS/WASI.
    public static func revision() -> UInt64? {
        #if os(macOS)
        return UInt64(bitPattern: Int64(NSPasteboard.general.changeCount))
        #elseif os(Windows) || os(Linux)
        let rev = DesktopServices.clipboardRevision
        return rev >= 0 ? UInt64(rev) : nil
        #else
        return nil
        #endif
    }

    public let kind: BackendKind
    private let lock = NSLock()
    private let writes = NSLock()
    private var memoryPayload = RichClipboardPayload()
    private var memoryChangeCount: Int = 0
    private var writeGeneration: UInt64 = 0
    private var lastOwnRevision: UInt64? = nil
    private var injectedWriteFailure: String? = nil
    private var activeSecret: SecretClipboardHandle?
    /// The offer whose `onLost` notice the clipboard holds now, with the revision its write owns
    /// (`Core`'s owned offer, `LostNotice`).
    private var ownedOffer: (token: ClipboardOfferToken, notice: ClipboardLostNotice?, revision: Int)?
    /// What became of the last offer write, for `Tx.copyFormatsThen`.
    private var lastOfferWrite: (token: ClipboardOfferToken, result: Result<Void, CopyError>)?
    /// The Linux PRIMARY selection of a memory clipboard (`Board::primary_offer`).
    private var memoryPrimary: ClipboardOffer?
    #if canImport(Dispatch) && !os(WASI)
    /// Change-count watch firing an armed `onLost` notice when another app takes the clipboard.
    private var lostWatch: DispatchSourceTimer?
    #endif
    #if os(macOS)
    private let namedPasteboardName: NSPasteboard.Name?
    #endif

    public init(kind: BackendKind = .memory) {
        self.kind = kind
        #if os(macOS)
        self.namedPasteboardName = nil
        #endif
    }

    #if os(macOS)
    /// Test-isolated macOS pasteboard (`NSPasteboard(name:)`) so parallel tests never collide on
    /// `NSPasteboard.general` (`#1613`).
    public init(namedPasteboard name: String) {
        self.kind = .system
        self.namedPasteboardName = NSPasteboard.Name(name)
    }

    private func macPasteboard() -> NSPasteboard? {
        if let name = namedPasteboardName {
            return NSPasteboard(name: name)
        }
        return NSPasteboard.general
    }
    #endif

    /// Current monotonic revision counter (`MemoryClipboard::revision`, `#1897`).
    /// Starts at `0` on a fresh memory clipboard, advances by `1` on each successful write/clear,
    /// and stays unchanged on failed writes.
    public func revision() -> UInt64 {
        let count = changeCount
        return count >= 0 ? UInt64(count) : 0
    }

    /// Test seam simulating write failures on a memory clipboard without advancing `revision()`
    /// or clobbering existing contents (`MemoryClipboard::fail_writes`).
    public func setFailWrites(_ message: String?) {
        lock.withLock { injectedWriteFailure = message }
    }

    /// Captures a write stamp for an async clipboard write (`#2323`).
    public func beginAsyncWrite() -> ClipboardWriteStamp {
        let revBefore: UInt64? = {
            let c = changeCount
            return c >= 0 ? UInt64(c) : nil
        }()
        let gen = lock.withLock { () -> UInt64 in
            writeGeneration &+= 1
            return writeGeneration
        }
        return ClipboardWriteStamp(generation: gen, revisionBefore: revBefore)
    }

    /// Commits an async image write guarded by `stamp`, returning `.failure(.superseded)` if a newer
    /// in-app or external write occurred while encoding, and never clobbering existing contents on failure.
    @discardableResult
    public func commitImageWrite(_ image: ClipboardImage, stamp: ClipboardWriteStamp) -> Result<Void, CopyImageError> {
        #if os(macOS)
        if kind == .system && namedPasteboardName == nil && self !== Self.shared {
            return Self.shared.commitImageWrite(image, stamp: stamp)
        }
        #else
        if kind == .system && self !== Self.shared {
            return Self.shared.commitImageWrite(image, stamp: stamp)
        }
        #endif
        var lost: ClipboardLostNotice?
        defer { lost?.fire() }
        return mutate {
            let (latestGen, lastOwn, failMsg) = lock.withLock { (writeGeneration, lastOwnRevision, injectedWriteFailure) }
            let curRev: UInt64? = {
                let c = changeCount
                return c >= 0 ? UInt64(c) : nil
            }()
            if stamp.isSuperseded(latestGeneration: latestGen, currentRevision: curRev, lastOwnRevision: lastOwn) {
                return .failure(.superseded)
            }
            if let failMsg {
                return .failure(.failed(failMsg))
            }
            guard let rev = replace(with: RichClipboardPayload(image: image)) else {
                return .failure(.failed("clipboard write failed"))
            }
            lock.withLock {
                if rev >= 0 { lastOwnRevision = UInt64(rev) }
            }
            activeSecret?.markReplaced()
            activeSecret = nil
            lost = takeOwnership(nil, revision: rev)
            return .success(())
        }
    }

    /// Writes a decoded `Pixels` image (or straight RGBA) synchronously with `CopyImageError` reporting
    /// (`Tx::copy_image` / `copy_image_then`, `#2315`/`#2328`/`#2338`). Never writes empty text on failure.
    @discardableResult
    public func copyImage(width: UInt32, height: UInt32, rgba: Data) -> Result<Void, CopyImageError> {
        let stamp = beginAsyncWrite()
        switch ClipboardImage.encodeRGBA(width: width, height: height, rgba: rgba) {
        case .failure(let err):
            return .failure(err)
        case .success(let image):
            return commitImageWrite(image, stamp: stamp)
        }
    }

    public var changeCount: Int {
        switch kind {
        case .memory:
            lock.lock()
            defer { lock.unlock() }
            return memoryChangeCount
        case .system:
            #if os(macOS)
            return macPasteboard()?.changeCount ?? -1
            #elseif canImport(UIKit) && !os(watchOS) && !os(tvOS)
            return UIPasteboard.general.changeCount
            #elseif os(Windows) || os(Linux)
            return DesktopServices.clipboardRevision
            #elseif os(WASI)
            return -1 // Browser clipboard ownership cannot be observed.
            #else
            lock.lock()
            defer { lock.unlock() }
            return memoryChangeCount
            #endif
        }
    }

    public func writeText(_ text: String) {
        writeRich(RichClipboardPayload(text: text))
    }

    private func mutate<T>(_ body: () -> T) -> T {
        func locked() -> T {
            writes.lock()
            defer { writes.unlock() }
            return body()
        }
        #if os(Linux)
        if kind == .system { return DesktopServices.onLinuxHost(locked) }
        #endif
        return locked()
    }

    public func writeRich(_ payload: RichClipboardPayload) {
        #if os(macOS)
        if kind == .system && namedPasteboardName == nil && self !== Self.shared {
            return Self.shared.writeRich(payload)
        }
        #else
        if kind == .system && self !== Self.shared { return Self.shared.writeRich(payload) }
        #endif
        var lost: ClipboardLostNotice?
        mutate {
            lock.withLock { writeGeneration &+= 1 }
            if let rev = replace(with: payload) {
                lock.withLock {
                    if rev >= 0 { lastOwnRevision = UInt64(rev) }
                }
                activeSecret?.markReplaced()
                activeSecret = nil
                lost = takeOwnership(payload.offer, revision: rev)
                if let offer = payload.offer { lock.withLock { lastOfferWrite = (offer.token, .success(())) } }
            } else if let offer = payload.offer {
                // A write that fails to take ownership fires the failing offer's notice (`on_lost`).
                let message = lock.withLock { injectedWriteFailure } ?? "the clipboard refused the offer"
                lock.withLock { lastOfferWrite = (offer.token, .failure(.failed(message))) }
                lost = offer.lostNotice
            }
        }
        lost?.fire()
    }

    private func replace(with payload: RichClipboardPayload) -> Int? {
        switch kind {
        case .memory:
            lock.lock()
            defer { lock.unlock() }
            if injectedWriteFailure != nil { return nil }
            memoryPayload = payload
            memoryChangeCount += 1
        case .system:
            #if os(macOS)
            guard let pb = macPasteboard() else { return nil }
            if let offer = payload.offer, !payload.isConcealed {
                guard Self.writeOffer(offer, to: pb) else { return nil }
                return changeCount
            }
            pb.clearContents()
            var types: [NSPasteboard.PasteboardType] = []
            if !payload.content.text.isEmpty || !payload.isRich {
                types.append(.string)
            }
            if payload.content.html != nil { types.append(.html) }
            if payload.content.rtf != nil { types.append(.rtf) }
            if payload.image != nil { types.append(.png) }
            if !payload.files.isEmpty { types.append(.fileURL) }
            for customType in payload.customPayloads.keys {
                types.append(NSPasteboard.PasteboardType(customType))
            }
            if payload.isConcealed {
                types.append(NSPasteboard.PasteboardType(Self.concealedPasteboardType))
            }
            pb.declareTypes(types, owner: nil)
            if !payload.content.text.isEmpty || !payload.isRich {
                pb.setString(payload.content.text, forType: .string)
            }
            if let html = payload.content.html {
                pb.setString(html, forType: .html)
            }
            if let rtf = payload.content.rtf {
                pb.setString(rtf, forType: .rtf)
            }
            if let img = payload.image {
                pb.setData(img.pngData, forType: .png)
            }
            if !payload.files.isEmpty {
                pb.writeObjects(payload.files as [NSURL])
            }
            for (customType, data) in payload.customPayloads {
                pb.setData(data, forType: NSPasteboard.PasteboardType(customType))
            }
            if payload.isConcealed {
                pb.setData(Data(), forType: NSPasteboard.PasteboardType(Self.concealedPasteboardType))
            }
            #elseif canImport(UIKit) && !os(watchOS) && !os(tvOS)
            #if os(iOS)
            // Upstream 7cc1a5736 `clipboard/ios.rs`: one atomic item; secrets are plain text only with
            // localOnly (+ the concealed marker Swift reads back); files-only writes are refused.
            guard case .success(var plan) = IOSPasteboard.prepareWrite(payload) else { return nil }
            if payload.isConcealed { plan.entries.append((Self.concealedPasteboardType, .data(Data()))) }
            IOSPasteboardBackend.write(plan)
            #else
            let pb = UIPasteboard.general
            var item: [String: Any] = [:]
            if !payload.content.text.isEmpty || !payload.isRich {
                item[UTType.utf8PlainText.identifier] = payload.content.text
            }
            if let html = payload.content.html {
                item[UTType.html.identifier] = html
            }
            if let rtf = payload.content.rtf {
                item[UTType.rtf.identifier] = rtf
            }
            if let img = payload.image {
                item[UTType.png.identifier] = img.pngData
            }
            if let firstURL = payload.files.first {
                item[UTType.fileURL.identifier] = firstURL
            }
            for (customType, data) in payload.customPayloads {
                item[customType] = data
            }
            if payload.isConcealed {
                item[Self.concealedPasteboardType] = Data()
            }
            pb.items = item.isEmpty ? [] : [item]
            #endif
            #elseif os(Windows) || os(Linux)
            if let offer = payload.offer, !payload.isConcealed { return DesktopServices.writeOffer(offer) }
            return DesktopServices.write(payload)
            #elseif os(WASI)
            return WebSystemClipboard.shared.enqueue(payload)
            #else
            lock.lock()
            memoryPayload = payload
            memoryChangeCount += 1
            lock.unlock()
            #endif
        }
        return changeCount
    }

    /// Writes a concealed/secret text item (tagged with `org.nspasteboard.ConcealedType` on macOS)
    /// and optionally schedules automatic clearing after `ttlSeconds`.
    @discardableResult
    public func writeSecret(_ text: String, ttlSeconds: Double? = nil) -> SecretClipboardHandle {
        #if os(macOS)
        if kind == .system && namedPasteboardName == nil && self !== Self.shared {
            return Self.shared.writeSecret(text, ttlSeconds: ttlSeconds)
        }
        #else
        if kind == .system && self !== Self.shared { return Self.shared.writeSecret(text, ttlSeconds: ttlSeconds) }
        #endif
        let payload = RichClipboardPayload(text: text, isConcealed: true)
        var lost: ClipboardLostNotice?
        let handle = mutate {
            lock.withLock { writeGeneration &+= 1 }
            guard let revision = replace(with: payload) else {
                return SecretClipboardHandle(state: .failed("the clipboard could not own a concealed item"), clipboard: self, changeCount: -1)
            }
            lock.withLock {
                if revision >= 0 { lastOwnRevision = UInt64(revision) }
            }
            activeSecret?.markReplaced()
            lost = takeOwnership(nil, revision: revision)
            let handle = SecretClipboardHandle(state: .holding, clipboard: self, changeCount: revision)
            activeSecret = handle
            return handle
        }
        lost?.fire()
        if let ttl = ttlSeconds, ttl > 0 {
            #if os(WASI)
            WASIEventLoop.schedule(after: ttl) { _ = handle.clearNow() }
            #elseif canImport(Dispatch)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + ttl) {
                _ = handle.clearNow()
            }
            #endif
        }
        return handle
    }

    public func readRich(sanitizeUntrustedHTML: Bool = true) -> RichClipboardPayload {
        checkOwnership()
        var payload = readRichRaw(sanitizeUntrustedHTML: sanitizeUntrustedHTML)
        if payload.content.offeredTypes.isEmpty && kind == .memory && !payload.pasteIsEmpty {
            payload.content.offeredTypes = payload.offer?.formats ?? ClipboardOffer.fromContent(payload.content).formats
        }
        return payload
    }

    private func readRichRaw(sanitizeUntrustedHTML: Bool) -> RichClipboardPayload {
        switch kind {
        case .memory:
            lock.lock()
            var p = memoryPayload
            lock.unlock()
            if sanitizeUntrustedHTML, let html = p.content.html {
                p.content.html = RichClipboardPayload.sanitizeHTML(html)
            }
            return p
        case .system:
            #if os(macOS)
            guard let pb = macPasteboard() else { return RichClipboardPayload() }
            let text = pb.string(forType: .string) ?? ""
            var html = pb.string(forType: .html)
            if sanitizeUntrustedHTML, let h = html {
                html = RichClipboardPayload.sanitizeHTML(h)
            }
            let rtf = pb.string(forType: .rtf)
            var image: ClipboardImage? = nil
            if let png = pb.data(forType: .png) ?? pb.data(forType: .tiff),
               let decoded = ClipboardImage.decodeImageDataToRGBA(png),
               let normalizedPNG = ClipboardImage.encodeRGBAAsPNG(width: decoded.width, height: decoded.height, rgba: decoded.rgba) {
                image = ClipboardImage(width: UInt32(decoded.width), height: UInt32(decoded.height), pngData: normalizedPNG)
            }
            let urls = (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
            let concealed = pb.types?.contains(NSPasteboard.PasteboardType(Self.concealedPasteboardType)) ?? false
            var customs: [String: Data] = [:]
            if let types = pb.types {
                let standard: Set<String> = [
                    NSPasteboard.PasteboardType.string.rawValue,
                    NSPasteboard.PasteboardType.html.rawValue,
                    NSPasteboard.PasteboardType.rtf.rawValue,
                    NSPasteboard.PasteboardType.png.rawValue,
                    NSPasteboard.PasteboardType.tiff.rawValue,
                    NSPasteboard.PasteboardType.fileURL.rawValue,
                    Self.concealedPasteboardType,
                ]
                for t in types where !standard.contains(t.rawValue) {
                    if let d = pb.data(forType: t) {
                        customs[t.rawValue] = d
                    }
                }
            }
            var payload = RichClipboardPayload(
                text: text,
                html: html,
                rtf: rtf,
                image: image,
                files: urls,
                customPayloads: customs,
                isConcealed: concealed
            )
            // As upstream's `macos::read`, the pasteboard's forms are listed, not copied into
            // `customTypes`; `readFormat(_:)` reads one.
            payload.content.offeredTypes = Self.macAvailableFormats(pb)
            return payload
            #elseif canImport(UIKit) && !os(watchOS) && !os(tvOS)
            let pb = UIPasteboard.general
            let text = pb.string ?? ""
            var html: String? = nil
            if let hData = pb.data(forPasteboardType: UTType.html.identifier),
               let h = String(data: hData, encoding: .utf8) {
                html = sanitizeUntrustedHTML ? RichClipboardPayload.sanitizeHTML(h) : h
            }
            var rtf: String? = nil
            if let rData = pb.data(forPasteboardType: UTType.rtf.identifier),
               let r = String(data: rData, encoding: .utf8) {
                rtf = r
            }
            var image: ClipboardImage? = nil
            if let png = pb.data(forPasteboardType: UTType.png.identifier),
               let decoded = ClipboardImage.decodeImageDataToRGBA(png),
               let normalizedPNG = ClipboardImage.encodeRGBAAsPNG(width: decoded.width, height: decoded.height, rgba: decoded.rgba) {
                image = ClipboardImage(width: UInt32(decoded.width), height: UInt32(decoded.height), pngData: normalizedPNG)
            }
            let urls = pb.urls ?? []
            let concealed = pb.contains(pasteboardTypes: [Self.concealedPasteboardType])
            return RichClipboardPayload(
                text: text,
                html: html,
                rtf: rtf,
                image: image,
                files: urls,
                customPayloads: [:],
                isConcealed: concealed
            )
            #elseif os(Windows) || os(Linux)
            return DesktopServices.read(sanitizeHTML: sanitizeUntrustedHTML)
            #elseif os(WASI)
            return WebSystemClipboard.shared.currentPaste
            #else
            lock.lock()
            defer { lock.unlock() }
            return memoryPayload
            #endif
        }
    }

    public func readCustomPayload(type: String) -> Data? {
        switch kind {
        case .memory:
            lock.lock()
            defer { lock.unlock() }
            return memoryPayload.customPayloads[type]
        case .system:
            #if os(macOS)
            return macPasteboard()?.data(forType: NSPasteboard.PasteboardType(type))
            #elseif canImport(UIKit) && !os(watchOS) && !os(tvOS)
            return UIPasteboard.general.data(forPasteboardType: type)
            #elseif os(Windows) || os(Linux)
            return DesktopServices.read(sanitizeHTML: false).customPayloads[type]
            #elseif os(WASI)
            return nil
            #else
            lock.lock()
            defer { lock.unlock() }
            return memoryPayload.customPayloads[type]
            #endif
        }
    }

    public func clear() {
        _ = clear(expected: nil)
    }

    @discardableResult
    func clearCurrentSecret() -> Bool {
        #if os(macOS)
        if kind == .system && namedPasteboardName == nil && self !== Self.shared {
            return Self.shared.clearCurrentSecret()
        }
        #else
        if kind == .system && self !== Self.shared { return Self.shared.clearCurrentSecret() }
        #endif
        // clearNow checks the revision under the host clipboard lock even if another writer races us.
        let secret = mutate { activeSecret }
        return secret?.clearNow() ?? false
    }

    fileprivate func clear(expected: Int?) -> Bool {
        #if os(macOS)
        if kind == .system && namedPasteboardName == nil && self !== Self.shared {
            return Self.shared.clear(expected: expected)
        }
        #else
        if kind == .system && self !== Self.shared { return Self.shared.clear(expected: expected) }
        #endif
        var lost: ClipboardLostNotice?
        let cleared = mutate { () -> Bool in
            let ok = clearOwned(expected: expected)
            if ok { lost = takeOwnership(nil, revision: changeCount) }
            return ok
        }
        lost?.fire()
        return cleared
    }

    private func clearOwned(expected: Int?) -> Bool {
        if let expected, changeCount != expected { return false }
        lock.withLock { writeGeneration &+= 1 }
        switch kind {
        case .memory:
            lock.lock()
            memoryPayload = RichClipboardPayload()
            memoryChangeCount += 1
            lock.unlock()
        case .system:
            #if os(macOS)
            macPasteboard()?.clearContents()
            #elseif canImport(UIKit) && !os(watchOS) && !os(tvOS)
            UIPasteboard.general.items = []
            #elseif os(Windows) || os(Linux)
            guard DesktopServices.clear(expected: expected) else { return false }
            #elseif os(WASI)
            guard expected == nil, WebSystemClipboard.shared.enqueue(RichClipboardPayload()) != nil else { return false }
            #else
            lock.lock()
            memoryPayload = RichClipboardPayload()
            memoryChangeCount += 1
            lock.unlock()
            #endif
        }
        let rev = changeCount
        lock.withLock {
            if rev >= 0 { lastOwnRevision = UInt64(rev) }
        }
        activeSecret?.markCleared()
        activeSecret = nil
        return true
    }
}

// MARK: - 1b. Multi-MIME offers, typed reads, PRIMARY reads & ownership-loss notices
// (`clipboard.rs`, `clipboard/memory.rs`, `clipboard/macos.rs`, `clipboard/native.rs`; upstream
// cf4c3dd10 multi-MIME offers, c8d492dda PRIMARY reads.)

extension Clipboard {
    /// The instance a system clipboard forwards to (`Clipboard.shared`, unless a test-named pasteboard).
    private var forwardTarget: Clipboard {
        #if os(macOS)
        if kind == .system && namedPasteboardName == nil && self !== Self.shared { return Self.shared }
        #else
        if kind == .system && self !== Self.shared { return Self.shared }
        #endif
        return self
    }

    /// Records `offer` (or nothing) as what the clipboard now holds at `revision`, returning the
    /// notice of the offer this replaced, for the caller to fire outside the locks. Rewriting the
    /// same offer (same token) keeps its notice armed.
    fileprivate func takeOwnership(_ offer: ClipboardOffer?, revision: Int) -> ClipboardLostNotice? {
        let (fire, armed) = lock.withLock { () -> (ClipboardLostNotice?, Bool) in
            let previous = ownedOffer
            if let offer {
                ownedOffer = (offer.token, offer.lostNotice, revision)
            } else {
                ownedOffer = nil
            }
            var fire: ClipboardLostNotice?
            if let previous, previous.token !== offer?.token { fire = previous.notice }
            return (fire, ownedOffer?.notice != nil)
        }
        updateLostWatch(armed: armed)
        return fire
    }

    /// Fires the held offer's notice once the clipboard's change counter moves past the revision
    /// its write owns: another app took the clipboard (`Core::tick`'s ownership watch).
    internal func checkOwnership() {
        guard let owned = lock.withLock({ ownedOffer }), owned.revision >= 0 else { return }
        let now = changeCount
        guard now >= 0, now != owned.revision else { return }
        let fire = lock.withLock { () -> ClipboardLostNotice?? in
            guard let current = ownedOffer, current.token === owned.token, current.revision == owned.revision else { return nil }
            ownedOffer = nil
            return .some(current.notice)
        }
        guard let fire else { return }
        updateLostWatch(armed: false)
        fire?.fire()
    }

    private func updateLostWatch(armed: Bool) {
        #if canImport(Dispatch) && !os(WASI)
        guard kind == .system else { return }
        lock.withLock {
            if armed, lostWatch == nil {
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
                timer.setEventHandler { [weak self] in self?.checkOwnership() }
                lostWatch = timer
                timer.resume()
            } else if !armed, let timer = lostWatch {
                timer.cancel()
                lostWatch = nil
            }
        }
        #endif
    }

    /// What became of the last write of `offer`, if it was the last offer written (`Tx.copyFormatsThen`).
    internal func offerWriteResult(_ offer: ClipboardOffer) -> Result<Void, CopyError>? {
        let target = forwardTarget
        return target.lock.withLock {
            guard let last = target.lastOfferWrite, last.token === offer.token else { return nil }
            return last.result
        }
    }

    /// Whether the clipboard still holds `offer`'s write.
    internal func holdsOffer(_ offer: ClipboardOffer) -> Bool {
        let target = forwardTarget
        target.checkOwnership()
        return target.lock.withLock { target.ownedOffer?.token === offer.token }
    }

    /// Writes every MIME form in `offer` in one atomic copy (`rune::clipboard_write_formats`).
    /// Prefer `Tx.copyFormats` inside handlers. A failed write fires the offer's `onLost`.
    @discardableResult
    public func writeFormats(_ offer: ClipboardOffer) -> Result<Void, CopyError> {
        writeRich(RichClipboardPayload(offer: offer))
        return offerWriteResult(offer) ?? .failure(.failed("clipboard write failed"))
    }

    /// Changes the clipboard as another app would (`MemoryClipboard::set_text`).
    public func setText(_ text: String) { setContent(ClipboardContent(text)) }

    /// Puts several forms on the clipboard as another app would (`MemoryClipboard::set_content`).
    public func setContent(_ content: ClipboardContent) { writeRich(RichClipboardPayload(content: content)) }

    /// Puts a multi-format offer on the clipboard as another app would (`MemoryClipboard::set_offer`):
    /// its `onLost` notice is not tracked.
    public func setOffer(_ offer: ClipboardOffer) { writeRich(RichClipboardPayload(offer: offer.withoutLostNotice())) }

    /// MIME formats the clipboard currently offers, standard AppKit/Windows names mapped to MIME
    /// (`rune::clipboard_available_formats`, `MemoryClipboard::available_formats`).
    public func availableFormats() -> [String] {
        let target = forwardTarget
        if target !== self { return target.availableFormats() }
        checkOwnership()
        switch kind {
        case .memory:
            let payload = lock.withLock { memoryPayload }
            return Self.memoryOffer(payload)?.formats ?? []
        case .system:
            #if os(macOS)
            return macPasteboard().map(Self.macAvailableFormats) ?? []
            #elseif os(Windows) || os(Linux)
            return DesktopServices.availableFormats()
            #else
            let payload = readRich(sanitizeUntrustedHTML: false)
            return payload.pasteIsEmpty ? [] : ClipboardOffer.fromContent(payload.content).formats
            #endif
        }
    }

    /// Raw bytes for `mime` on the clipboard, `nil` when it isn't offered
    /// (`rune::clipboard_read_format`, `MemoryClipboard::read_format`).
    public func readFormat(_ mime: String) -> Data? {
        let target = forwardTarget
        if target !== self { return target.readFormat(mime) }
        checkOwnership()
        switch kind {
        case .memory:
            let payload = lock.withLock { memoryPayload }
            return Self.memoryOffer(payload)?.resolve(mime)
        case .system:
            #if os(macOS)
            return macPasteboard().flatMap { Self.macReadFormat($0, mime) }
            #elseif os(Windows) || os(Linux)
            return DesktopServices.readFormat(mime)
            #else
            let payload = readRich(sanitizeUntrustedHTML: false)
            return payload.pasteIsEmpty ? nil : ClipboardOffer.fromContent(payload.content).resolve(mime)
            #endif
        }
    }

    /// What a memory clipboard holds, as an offer: the offer written, else every form of its content.
    private static func memoryOffer(_ payload: RichClipboardPayload) -> ClipboardOffer? {
        if let offer = payload.offer { return offer }
        guard !payload.pasteIsEmpty else { return nil }
        var content = payload.content
        if content.customTypes.isEmpty {
            for (mime, bytes) in payload.customPayloads.sorted(by: { $0.key < $1.key }) {
                content = content.withType(mime, bytes)
            }
        }
        return ClipboardOffer.fromContent(content)
    }

    // MARK: Linux PRIMARY selection (c8d492dda)

    /// Sets the Linux PRIMARY selection text as another app would (`MemoryClipboard::set_primary_text`).
    /// On a system clipboard, Linux takes PRIMARY with it; other platforms have no PRIMARY.
    public func setPrimaryText(_ text: String) {
        switch kind {
        case .memory:
            lock.withLock { memoryPrimary = text.isEmpty ? nil : ClipboardOffer().text(text) }
        case .system:
            #if os(Linux)
            if !text.isEmpty { DesktopServices.writePrimarySelection(text) }
            #endif
        }
    }

    /// Sets a multi-format Linux PRIMARY offer as another app would (`MemoryClipboard::set_primary_offer`).
    public func setPrimaryOffer(_ offer: ClipboardOffer) {
        switch kind {
        case .memory:
            lock.withLock { memoryPrimary = offer.isEmpty ? nil : offer }
        case .system:
            #if os(Linux)
            if let text = offer.resolveText(), !text.isEmpty { DesktopServices.writePrimarySelection(text) }
            #endif
        }
    }

    /// Plain text on the Linux PRIMARY selection, `nil` when empty or on platforms without one
    /// (`rune::clipboard_read_primary`, `MemoryClipboard::primary_text`). On Linux this waits up to
    /// five seconds for the owning client; call it off the UI thread, or use `Tx.readPrimarySelection`.
    public func primaryText() -> String? {
        switch kind {
        case .memory:
            return lock.withLock { memoryPrimary }?.resolveText().flatMap { $0.isEmpty ? nil : $0 }
        case .system:
            #if os(Linux)
            return Self.waitForPrimary { done in DesktopServices.readPrimarySelection { done($0) } }
            #else
            return nil
            #endif
        }
    }

    /// Raw bytes for `mime` on the Linux PRIMARY selection (`rune::clipboard_read_primary_format`,
    /// `MemoryClipboard::read_primary_format`). Invalid MIME names give `nil`.
    public func readPrimaryFormat(_ mime: String) -> Data? {
        guard ClipboardOffer.isValidMIME(mime) else { return nil }
        switch kind {
        case .memory:
            return lock.withLock { memoryPrimary }?.resolve(mime)
        case .system:
            #if os(Linux)
            return Self.waitForPrimary { done in DesktopServices.readPrimarySelectionFormat(mime) { done($0) } }
            #else
            return nil
            #endif
        }
    }

    /// Reads PRIMARY's text and calls `completion` once, possibly on another thread (Linux) or
    /// before returning (memory clipboards, platforms without PRIMARY).
    internal func readPrimary(_ completion: @escaping @Sendable (String?) -> Void) {
        #if os(Linux)
        if kind == .system {
            DesktopServices.readPrimarySelection { text in completion(text.flatMap { $0.isEmpty ? nil : $0 }) }
            return
        }
        #endif
        completion(primaryText())
    }

    /// Reads PRIMARY's bytes for `mime` and calls `completion` once, as `readPrimary(_:)` does.
    internal func readPrimaryFormat(_ mime: String, _ completion: @escaping @Sendable (Data?) -> Void) {
        #if os(Linux)
        if kind == .system {
            guard ClipboardOffer.isValidMIME(mime) else { completion(nil); return }
            DesktopServices.readPrimarySelectionFormat(mime, completion)
            return
        }
        #endif
        completion(readPrimaryFormat(mime))
    }

    #if os(Linux)
    private final class PrimaryWait<T>: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var value: T?
    }

    private static func waitForPrimary<T>(_ start: (@escaping @Sendable (T?) -> Void) -> Void) -> T? {
        let wait = PrimaryWait<T>()
        start { value in
            wait.value = value
            wait.done.signal()
        }
        return wait.done.wait(timeout: .now() + 5) == .success ? wait.value : nil
    }
    #endif

    // MARK: macOS NSPasteboard offers (`clipboard/macos.rs` write_offer / available_formats / read_format)

    #if os(macOS)
    /// Replaces the pasteboard's contents with every MIME form in `offer` in one `clearContents`
    /// transaction: standard MIME types map onto AppKit's UTI types, files become one item each,
    /// custom MIME names are stored verbatim as custom pasteboard types (`macos::write_offer`).
    static func writeOffer(_ offer: ClipboardOffer, to pb: NSPasteboard) -> Bool {
        let files = offer.resolve(ClipboardMIME.uriList).map(ClipboardMIME.parseURIList) ?? []
        let items = (0..<max(files.count, 1)).map { _ in NSPasteboardItem() }
        let first = items[0]
        var wroteText = false
        var wroteAny = false
        // AppKit's items take only UTIs; MIME-named forms go on the pasteboard itself once the
        // items are written (`addTypes` + `setData`), which keeps the raw name.
        var pasteboardForms: [(type: NSPasteboard.PasteboardType, bytes: Data, required: Bool)] = []
        for mime in offer.formats {
            guard let bytes = offer.resolve(mime) else { continue }
            let lower = mime.lowercased()
            if lower == ClipboardMIME.textUTF8 || lower == ClipboardMIME.textPlain {
                if !wroteText, let text = String(data: bytes, encoding: .utf8) {
                    guard first.setString(text, forType: .string) else { return false }
                    wroteText = true
                    wroteAny = true
                }
            } else if lower == ClipboardMIME.html {
                if let html = String(data: bytes, encoding: .utf8) {
                    guard first.setString(html, forType: .html) else { return false }
                    wroteAny = true
                }
            } else if lower == ClipboardMIME.rtf || lower == "application/rtf" {
                guard first.setData(bytes, forType: .rtf) else { return false }
                wroteAny = true
            } else if lower == ClipboardMIME.png {
                guard first.setData(bytes, forType: .png) else { return false }
                if let tiff = NSBitmapImageRep(data: bytes)?.tiffRepresentation {
                    _ = first.setData(tiff, forType: .tiff)
                }
                wroteAny = true
            } else if lower == ClipboardMIME.uriList {
                for (item, url) in zip(items, files) where item.setString(url.absoluteString, forType: .fileURL) {
                    wroteAny = true
                }
                let uriType = NSPasteboard.PasteboardType(ClipboardMIME.uriList)
                pasteboardForms.append((uriType, bytes, false))
            } else {
                let type = NSPasteboard.PasteboardType(mime)
                // A MIME name (with a `/`) is never a UTI: skip the item's refusal and its log line.
                if mime.contains("/") || !first.setData(bytes, forType: type) { pasteboardForms.append((type, bytes, true)) }
                wroteAny = true
            }
        }
        guard wroteAny else { return false }
        pb.clearContents()
        guard pb.writeObjects(items) else { return false }
        if !pasteboardForms.isEmpty {
            pb.addTypes(pasteboardForms.map(\.type), owner: nil)
            for form in pasteboardForms where !pb.setData(form.bytes, forType: form.type) && form.required {
                return false
            }
        }
        return true
    }

    /// Every pasteboard type offered, standard UTIs mapped to MIME names (`macos::available_formats`).
    static func macAvailableFormats(_ pb: NSPasteboard) -> [String] {
        let mapped = (pb.types ?? []).map { type -> String in
            switch type.rawValue {
            case "public.utf8-plain-text": return ClipboardMIME.textUTF8
            case "public.html": return ClipboardMIME.html
            case "public.rtf": return ClipboardMIME.rtf
            case "public.png", "public.tiff": return ClipboardMIME.png
            case "public.file-url": return ClipboardMIME.uriList
            default: return type.rawValue
            }
        }
        return ClipboardMIME.normalize(mapped)
    }

    /// Raw bytes for `mime`, from a custom type of that name or the mapped standard type (`macos::read_format`).
    static func macReadFormat(_ pb: NSPasteboard, _ mime: String) -> Data? {
        if let data = pb.data(forType: NSPasteboard.PasteboardType(mime)), data.count <= ClipboardOffer.maxFormatBytes {
            return data
        }
        let lower = mime.lowercased()
        if lower == ClipboardMIME.textUTF8 || lower == ClipboardMIME.textPlain {
            return pb.string(forType: .string).map { Data($0.utf8) }
        }
        if lower == ClipboardMIME.html {
            return pb.string(forType: .html).map { Data($0.utf8) }
        }
        if lower == ClipboardMIME.rtf || lower == "application/rtf" {
            return pb.data(forType: .rtf).flatMap { $0.count <= ClipboardOffer.maxFormatBytes ? $0 : nil }
        }
        if lower == ClipboardMIME.png {
            if let png = pb.data(forType: .png), ClipboardImage.fromPNG(png) != nil { return png }
            guard let raw = pb.data(forType: .png) ?? pb.data(forType: .tiff),
                  let decoded = ClipboardImage.decodeImageDataToRGBA(raw) else { return nil }
            return ClipboardImage.encodeRGBAAsPNG(width: decoded.width, height: decoded.height, rgba: decoded.rgba)
        }
        if lower == ClipboardMIME.uriList {
            let urls = (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
            let bytes = ClipboardMIME.uriList(from: urls)
            return bytes.isEmpty ? nil : bytes
        }
        return nil
    }
    #endif
}

extension ClipboardOffer {
    /// This offer without its `onLost` notice, as another app's copy carries none.
    internal func withoutLostNotice() -> ClipboardOffer {
        var copy = ClipboardOffer()
        for entry in entries {
            switch entry.payload {
            case .eager(let bytes): copy = copy.mime(entry.mime, bytes)
            case .lazy(let provider): copy = copy.mimeLazy(entry.mime, provider.provide)
            }
        }
        return copy
    }
}

// MARK: - 2. Drag Out & File Drop

/// Allowed OS drag operations (`rune::drag_out::DragOperation`).
public struct DragOperation: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let copy = DragOperation(rawValue: 1 << 0)
    public static let move = DragOperation(rawValue: 1 << 1)
    public static let link = DragOperation(rawValue: 1 << 2)
    public static let generic = DragOperation(rawValue: 1 << 3)
}

/// Outcome of an outbound OS drag session (`rune::drag_out::DragOutcome`).
public enum DragOutcome: Sendable, Equatable {
    case copied
    case moved
    case linked
    case cancelled
}

/// Custom image preview shown under the cursor during an OS drag session (`rune::drag_out::DragImage`).
public struct DragImage: Sendable, Equatable {
    public enum Placement: Sendable, Equatable {
        case pointer
        case element
        case hotspot(Vec2)
        case at(Vec2)
    }

    public var width: UInt32
    public var height: UInt32
    public var rgba: Data
    public var hotspot: Vec2
    public var pngData: Data?
    public var pointsSize: Vec2?
    public var placement: Placement

    public init(width: UInt32, height: UInt32, rgba: Data, hotspot: Vec2 = .zero) {
        self.width = width
        self.height = height
        self.rgba = rgba
        self.hotspot = hotspot
        self.pngData = nil
        self.pointsSize = nil
        self.placement = .pointer
    }

    private init(
        width: UInt32,
        height: UInt32,
        rgba: Data,
        hotspot: Vec2,
        pngData: Data?,
        pointsSize: Vec2?,
        placement: Placement
    ) {
        self.width = width
        self.height = height
        self.rgba = rgba
        self.hotspot = hotspot
        self.pngData = pngData
        self.pointsSize = pointsSize
        self.placement = placement
    }

    public static func png(_ data: Data) -> DragImage {
        let decoded = ClipboardImage.decodeImageDataToRGBA(data)
        return DragImage(
            width: UInt32(decoded?.width ?? 0),
            height: UInt32(decoded?.height ?? 0),
            rgba: decoded?.rgba ?? Data(),
            hotspot: .zero,
            pngData: data,
            pointsSize: nil,
            placement: .pointer
        )
    }

    public static func rgba(width: UInt32, height: UInt32, pixels: Data) -> DragImage? {
        guard Self.containsRGBA(width: width, height: height, bytes: pixels.count),
              let png = ClipboardImage.encodeRGBAAsPNG(width: Int(width), height: Int(height), rgba: pixels) else {
            return nil
        }
        return DragImage(
            width: width,
            height: height,
            rgba: pixels,
            hotspot: .zero,
            pngData: png,
            pointsSize: nil,
            placement: .pointer
        )
    }

    public func size(_ width: Float, _ height: Float) -> DragImage {
        var copy = self
        copy.pointsSize = Vec2(width, height)
        return copy
    }

    public func overElement() -> DragImage {
        var copy = self
        copy.placement = .element
        return copy
    }

    public func at(_ point: Vec2) -> DragImage {
        var copy = self
        copy.placement = .at(point)
        return copy
    }

    /// Anchors image-local `(x, y)` points under the pointer instead of centering (`DragImage::hotspot`, `#2393`).
    public func hotspot(_ x: Float, _ y: Float) -> DragImage {
        let sx = x.isFinite ? x : 0.0
        let sy = y.isFinite ? y : 0.0
        var copy = self
        copy.hotspot = Vec2(sx, sy)
        copy.placement = .hotspot(Vec2(sx, sy))
        return copy
    }

    public func hotspot(_ point: Vec2) -> DragImage {
        hotspot(point.x, point.y)
    }

    /// Image-local hotspot set via `DragImage.hotspot`, or `nil` (`DragImage::hotspot_point`).
    public var hotspotPoint: Vec2? {
        if case .hotspot(let pt) = placement { return pt }
        return nil
    }
}

/// Payload carried by an outbound OS drag session (`rune::drag_out::DragItem`).
public struct DragItem: Sendable, Equatable {
    public static let defaultThreshold: Float = 4.0
    public static let maxCustomDataEntries: Int = 32
    public static let maxCustomDataBytes: Int = 4 * 1024 * 1024

    public var files: [URL] = []
    public var pngData: Data? = nil
    public var text: String? = nil
    public var customData: [(mime: String, data: Data)] = []
    public var image: DragImage? = nil
    public var operations: DragOperation = .copy
    public var backingColor: Color? = nil
    public var withinApp: Bool = false
    internal var onImageHandler: (@Sendable (DragImage) -> Void)? = nil

    public init() {}

    public static func == (lhs: DragItem, rhs: DragItem) -> Bool {
        lhs.files == rhs.files
            && lhs.pngData == rhs.pngData
            && lhs.text == rhs.text
            && lhs.customData.count == rhs.customData.count
            && zip(lhs.customData, rhs.customData).allSatisfy { $0.mime == $1.mime && $0.data == $1.data }
            && lhs.image == rhs.image
            && lhs.operations == rhs.operations
            && lhs.backingColor == rhs.backingColor
            && lhs.withinApp == rhs.withinApp
    }

    /// Validates an RFC 6838 MIME type (`type/subtype` without control chars/whitespace, `drag_out/mod.rs::valid_mime`).
    public static func isValidMime(_ mime: String) -> Bool {
        let parts = mime.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        func validToken(_ s: Substring) -> Bool {
            guard !s.isEmpty, s.count <= 127 else { return false }
            return s.utf8.allSatisfy { b in
                (b >= 0x41 && b <= 0x5A) // A-Z
                    || (b >= 0x61 && b <= 0x7A) // a-z
                    || (b >= 0x30 && b <= 0x39) // 0-9
                    || b == UInt8(ascii: "-")
                    || b == UInt8(ascii: ".")
                    || b == UInt8(ascii: "+")
                    || b == UInt8(ascii: "_")
            }
        }
        return validToken(parts[0]) && validToken(parts[1])
    }

    public func file(_ url: URL) -> DragItem {
        var copy = self
        copy.files.append(url)
        return copy
    }

    public func file(path: String) -> DragItem {
        file(URL(fileURLWithPath: path))
    }

    public func png(_ data: Data) -> DragItem {
        var copy = self
        copy.pngData = data
        return copy
    }

    public func rgba(width: UInt32, height: UInt32, pixels: Data) -> DragItem {
        guard let img = ClipboardImage.fromRGBA(width: width, height: height, rgba: pixels) else {
            return self
        }
        return png(img.pngData)
    }

    public func text(_ value: String) -> DragItem {
        var copy = self
        copy.text = value
        return copy
    }

    /// Attaches custom MIME data (e.g. `"text/uri-list"`, `"application/x-example"`) bounded to
    /// 32 entries and 4 MiB total (`DragItem::data`, `#2393`).
    public func data(_ mime: String, _ bytes: Data) -> DragItem {
        guard Self.isValidMime(mime) else { return self }
        var copy = self
        let currentTotal = copy.customData.reduce(0) { $0 + $1.data.count }
        if let idx = copy.customData.firstIndex(where: { $0.mime == mime }) {
            let base = currentTotal - copy.customData[idx].data.count
            if base + bytes.count <= Self.maxCustomDataBytes {
                copy.customData[idx].data = bytes
            }
            return copy
        }
        guard copy.customData.count < Self.maxCustomDataEntries else { return copy }
        if currentTotal + bytes.count <= Self.maxCustomDataBytes {
            copy.customData.append((mime: mime, data: bytes))
        }
        return copy
    }

    public func data(_ mime: String, _ string: String) -> DragItem {
        data(mime, Data(string.utf8))
    }

    /// Returns custom bytes attached for `mime`, if any (`DragItem::data_for`).
    public func data(for mime: String) -> Data? {
        customData.first(where: { $0.mime == mime })?.data
    }

    public func image(_ dragImage: DragImage) -> DragItem {
        var copy = self
        copy.image = dragImage
        return copy
    }

    /// Runs `callback` once as the OS drag session starts with the picture the drag shows
    /// (the item's own `DragImage`, else the element snapshot, `#2676`).
    public func onImage(_ callback: @escaping @Sendable (DragImage) -> Void) -> DragItem {
        var copy = self
        copy.onImageHandler = callback
        return copy
    }

    /// Notifies the registered `onImage` handler with the item's own image or `snapshot` (`DragItem::image_shown`).
    public func notifyImageShown(_ snapshot: DragImage?) {
        guard let handler = onImageHandler, let shown = image ?? snapshot else { return }
        handler(shown)
    }

    public func opaque(_ color: Color) -> DragItem {
        var copy = self
        copy.backingColor = color.alpha(1.0)
        return copy
    }

    public func operation(_ op: DragOperation) -> DragItem {
        var copy = self
        copy.operations = op
        return copy
    }

    public func allow(_ op: DragOperation) -> DragItem {
        var copy = self
        copy.operations = copy.operations.union(op)
        return copy
    }

    public func allowMove() -> DragItem {
        allow(.move)
    }

    public func withinApp(_ allow: Bool = true) -> DragItem {
        allowWithinApp(allow)
    }

    public func allowWithinApp(_ allow: Bool = true) -> DragItem {
        var copy = self
        copy.withinApp = allow
        return copy
    }

    public var paths: [URL] { files }
    public var plainText: String? { text }
    public var dragImage: DragImage? { image }
    public var allowsMove: Bool { operations.contains(.move) }
    public var dropsWithinApp: Bool { withinApp }
    public var backing: Color? { backingColor }
    public var isEmpty: Bool { files.isEmpty && pngData == nil && text == nil && customData.isEmpty }

    public func offers(_ op: DragOperation) -> Bool {
        operations.contains(op)
    }

    public static func pastThreshold(from: Vec2, to: Vec2, threshold: Float = defaultThreshold) -> Bool {
        let dx = to.x - from.x
        let dy = to.y - from.y
        return dx * dx + dy * dy > threshold * threshold
    }
}

/// A file dropped onto a Rune window (`rune::DroppedFile`).
public struct DroppedFile: Sendable, Equatable, Codable {
    public let path: String
    public let name: String
    public let sizeBytes: UInt64?

    public var url: URL { URL(fileURLWithPath: path) }

    public init(url: URL, sizeBytes: UInt64? = nil) {
        self.path = url.path
        self.name = url.lastPathComponent
        if let sizeBytes {
            self.sizeBytes = sizeBytes
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            self.sizeBytes = attrs?[.size] as? UInt64
        }
    }

    public init(path: String, name: String? = nil, sizeBytes: UInt64? = nil) {
        self.path = path
        self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
        self.sizeBytes = sizeBytes
    }
}

/// Inbound OS file-drop event delivered to `Runtime`.
public enum FileDropPhase: Sendable, Equatable {
    case entered([DroppedFile], at: Vec2)
    case hovered(at: Vec2)
    case dropped([DroppedFile], at: Vec2)
    case exited
}

/// Tracks active file-drop hover state and pending outbound drag sessions.
public final class FileDropState: @unchecked Sendable {
    private let lock = NSLock()
    public private(set) var isHovering: Bool = false
    public private(set) var hoverPosition: Vec2? = nil
    public private(set) var hoveredFiles: [DroppedFile] = []
    public private(set) var lastDroppedFiles: [DroppedFile] = []
    public private(set) var lastDropPosition: Vec2? = nil
    public private(set) var lastDragOutItem: DragItem? = nil

    public init() {}

    public func handle(_ phase: FileDropPhase) {
        lock.lock()
        defer { lock.unlock() }
        switch phase {
        case .entered(let files, let at):
            isHovering = true
            hoveredFiles = files
            hoverPosition = at
        case .hovered(let at):
            isHovering = true
            hoverPosition = at
        case .dropped(let files, let at):
            isHovering = false
            hoveredFiles = []
            hoverPosition = at
            lastDroppedFiles = files
            lastDropPosition = at
        case .exited:
            isHovering = false
            hoveredFiles = []
            hoverPosition = nil
        }
    }

    public func recordOutboundDrag(_ item: DragItem) {
        lock.lock()
        lastDragOutItem = item
        lock.unlock()
    }
}

// MARK: - 3. File Dialogs

public struct FileDialogFilter: Sendable, Equatable {
    public var name: String
    public var extensions: [String]

    public init(name: String, extensions: [String]) {
        self.name = name
        self.extensions = extensions
    }
}

public enum FileDialogKind: String, Sendable, Equatable {
    case open
    case save
    case folder
}

public struct FileDialogOptions: Sendable, Equatable {
    public var title: String
    public var directory: URL?
    public var fileName: String?
    public var filters: [FileDialogFilter]
    public var allowsMultipleSelection: Bool
    /// Whether the OS may record chosen files in Recent files / Quick Access
    /// (`FileDialogOptions::add_to_recent`, bf6dd2573). Defaults to `true`; `false` sets
    /// `FOS_DONTADDTORECENT` on Windows. A no-op on macOS and on Linux's XDG desktop portal,
    /// which expose no per-dialog opt-out.
    public var addToRecent: Bool

    public init(
        title: String = "",
        directory: URL? = nil,
        fileName: String? = nil,
        filters: [FileDialogFilter] = [],
        allowsMultipleSelection: Bool = false,
        addToRecent: Bool = true
    ) {
        self.title = title
        self.directory = directory
        self.fileName = fileName
        self.filters = filters
        self.allowsMultipleSelection = allowsMultipleSelection
        self.addToRecent = addToRecent
    }

    public func filter(_ name: String, extensions: [String]) -> FileDialogOptions {
        var copy = self
        copy.filters.append(FileDialogFilter(name: name, extensions: extensions))
        return copy
    }

    /// Controls whether chosen files may be added to the OS Recent files / Quick Access list
    /// (`FileDialogOptions::add_to_recent`, bf6dd2573). Honored on Windows; a no-op on macOS and Linux.
    public func addToRecent(_ add: Bool) -> FileDialogOptions {
        var copy = self
        copy.addToRecent = add
        return copy
    }
}

public struct FileDialogError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public struct ScriptedFileDialog: Sendable, Equatable {
    public let kind: FileDialogKind
    public let urls: [URL]?

    public init(kind: FileDialogKind, url: URL?) {
        self.kind = kind
        self.urls = url.map { [$0] }
    }

    public init(kind: FileDialogKind, urls: [URL]?) {
        self.kind = kind
        self.urls = urls
    }
}

/// Shared in-memory buffer backing `RuneFileHandle.fromBytes(name:bytes:)` (`file_dialog/handle.rs`).
/// Clones of the handle share this provider so writes through one clone are visible to reads from another.
public final class MemoryFileHandleProvider: FileHandleProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Data

    public init(_ data: Data = Data()) {
        self.storage = data
    }

    public func readData() throws -> Data {
        lock.withLock { storage }
    }

    public func writeData(_ data: Data) throws {
        lock.withLock { storage = data }
    }
}

/// Security-scoped URL provider for sandboxed Apple file picker results (`file_dialog/handle.rs`).
public final class SecurityScopedFileHandleProvider: FileHandleProvider, @unchecked Sendable {
    public let url: URL
    public let readOnly: Bool

    public init(url: URL, readOnly: Bool = false) {
        self.url = url
        self.readOnly = readOnly
    }

    public func readData() throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    public func writeData(_ data: Data) throws {
        if readOnly {
            throw NSError(domain: "RuneFileHandle", code: 1, userInfo: [NSLocalizedDescriptionKey: "this file handle is read-only"])
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try data.write(to: url, options: .atomic)
    }
}

extension RuneFileHandle {
    /// Creates a path-backed file handle whose `name` is the path's last component (`FileHandle::from_path`).
    public static func fromPath(_ url: URL) -> RuneFileHandle {
        let component = url.lastPathComponent
        let displayName = (component.isEmpty || component == "/") ? url.path : component
        return RuneFileHandle(name: displayName, path: url.path, provider: nil)
    }

    /// Creates a path-backed file handle from a string path (`FileHandle::from_path`).
    public static func fromPath(_ path: String) -> RuneFileHandle {
        fromPath(URL(fileURLWithPath: path))
    }

    /// Creates a shared in-memory handle with no filesystem path (`FileHandle::from_bytes`).
    public static func fromBytes(name: String, bytes: Data) -> RuneFileHandle {
        RuneFileHandle(name: name, path: nil, provider: MemoryFileHandleProvider(bytes))
    }

    /// Creates a handle backed by a custom `FileHandleProvider` (`FileHandle::from_provider`).
    public static func fromProvider(name: String, provider: any FileHandleProvider) -> RuneFileHandle {
        RuneFileHandle(name: name, path: nil, provider: provider)
    }

    /// Creates a handle backed by an Apple security-scoped URL (optional bookmark access around I/O).
    public static func fromSecurityScopedURL(_ url: URL, readOnly: Bool = false) -> RuneFileHandle {
        let component = url.lastPathComponent
        let displayName = (component.isEmpty || component == "/") ? url.path : component
        return RuneFileHandle(
            name: displayName,
            path: url.isFileURL ? url.path : nil,
            provider: SecurityScopedFileHandleProvider(url: url, readOnly: readOnly)
        )
    }

    /// Asynchronously reads the entire file off the UI thread (`FileHandle::read`).
    public func read() async throws -> Data {
        let copy = self
        return try await Task.detached(priority: .userInitiated) {
            try copy.readData()
        }.value
    }

    /// Asynchronously replaces the file's entire contents off the UI thread (`FileHandle::write`).
    public func write(_ data: Data) async throws {
        let copy = self
        try await Task.detached(priority: .userInitiated) {
            try copy.writeData(data)
        }.value
    }
}

/// File dialog runner backed by `NSOpenPanel`/`NSSavePanel` on macOS and a programmable
/// scripted queue for deterministic headless tests.
public final class FileDialog: @unchecked Sendable {
    public enum Mode: @unchecked Sendable {
        case native
        case scripted([ScriptedFileDialog])
    }

    private let lock = NSLock()
    private let isNative: Bool
    private var queue: [ScriptedFileDialog]
    private var handleQueue: [FileHandlesResult] = []

    public static func native() -> FileDialog {
        FileDialog(isNative: true, queue: [])
    }

    public static func scripted(_ responses: [ScriptedFileDialog]) -> FileDialog {
        FileDialog(isNative: false, queue: responses)
    }

    private init(isNative: Bool, queue: [ScriptedFileDialog]) {
        self.isNative = isNative
        self.queue = queue
    }

    public func enqueue(_ response: ScriptedFileDialog) {
        lock.lock()
        queue.append(response)
        lock.unlock()
    }

    /// Queues a scripted `RuneFileHandle` batch response for `pickFile` / `pickFiles` / `pickSaveFile` tests.
    public func enqueueHandles(_ response: FileHandlesResult) {
        lock.lock()
        handleQueue.append(response)
        lock.unlock()
    }

    @MainActor
    public func open(_ options: FileDialogOptions = FileDialogOptions()) async throws -> [URL]? {
        try await show(kind: .open, options: options)
    }

    /// Multi-file open convenience forcing `allowsMultipleSelection = true` (`#1960`).
    @MainActor
    public func openFiles(_ options: FileDialogOptions = FileDialogOptions()) async throws -> [URL]? {
        var opts = options
        opts.allowsMultipleSelection = true
        return try await show(kind: .open, options: opts)
    }

    @MainActor
    public func save(_ options: FileDialogOptions = FileDialogOptions()) async throws -> URL? {
        let urls = try await show(kind: .save, options: options)
        return urls?.first
    }

    @MainActor
    public func openFolder(_ options: FileDialogOptions = FileDialogOptions()) async throws -> URL? {
        let urls = try await show(kind: .folder, options: options)
        return urls?.first
    }

    /// Opens a single file picker returning a platform-neutral `RuneFileHandle` (`FileDialogs::pick_file`, `#2635`).
    @MainActor
    public func pickFile(_ options: FileDialogOptions = FileDialogOptions()) async throws -> RuneFileHandle? {
        if let queued = takeScriptedHandles() {
            return try queued.get()?.first
        }
        var opts = options
        opts.allowsMultipleSelection = false
        guard let url = try await open(opts)?.first else { return nil }
        return .fromPath(url)
    }

    /// Opens a multi-file picker returning `[RuneFileHandle]` (`FileDialogs::pick_files`, `#2635`).
    @MainActor
    public func pickFiles(_ options: FileDialogOptions = FileDialogOptions()) async throws -> [RuneFileHandle]? {
        if let queued = takeScriptedHandles() {
            return try queued.get()
        }
        guard let urls = try await openFiles(options) else { return nil }
        return urls.map { .fromPath($0) }
    }

    /// Opens a save-file picker returning a writable `RuneFileHandle` (`FileDialogs::pick_save_file`, `#2635`).
    @MainActor
    public func pickSaveFile(_ options: FileDialogOptions = FileDialogOptions()) async throws -> RuneFileHandle? {
        if let queued = takeScriptedHandles() {
            return try queued.get()?.first
        }
        guard let url = try await save(options) else { return nil }
        return .fromPath(url)
    }

    private func takeScriptedHandles() -> FileHandlesResult? {
        guard !isNative else { return nil }
        return lock.withLock {
            handleQueue.isEmpty ? nil : handleQueue.removeFirst()
        }
    }

    /// Synchronous scripted-only helper for deterministic unit tests without async suspension.
    public func runScripted(kind: FileDialogKind, options: FileDialogOptions = FileDialogOptions()) throws -> [URL]? {
        lock.lock()
        defer { lock.unlock() }
        guard !queue.isEmpty else {
            throw FileDialogError("file dialog fixture exhausted")
        }
        let next = queue[0]
        guard next.kind == kind else {
            let exp = next.kind.rawValue.prefix(1).uppercased() + next.kind.rawValue.dropFirst()
            let got = kind.rawValue.prefix(1).uppercased() + kind.rawValue.dropFirst()
            throw FileDialogError("expected \(exp) dialog, received \(got)")
        }
        queue.removeFirst()
        return next.urls
    }

    @MainActor
    private func show(kind: FileDialogKind, options: FileDialogOptions) async throws -> [URL]? {
        if !isNative {
            return try runScripted(kind: kind, options: options)
        }
        #if os(macOS)
        switch kind {
        case .open, .folder:
            let panel = NSOpenPanel()
            panel.title = options.title
            panel.directoryURL = options.directory
            panel.canChooseFiles = (kind == .open)
            panel.canChooseDirectories = (kind == .folder)
            panel.allowsMultipleSelection = (kind == .open) && options.allowsMultipleSelection
            if kind == .open && !options.filters.isEmpty {
                let exts = options.filters.flatMap(\.extensions)
                panel.allowedContentTypes = exts.compactMap { UTType(filenameExtension: $0) }
            }
            let response = panel.runModal()
            return response == .OK ? panel.urls : nil
        case .save:
            let panel = NSSavePanel()
            panel.title = options.title
            panel.directoryURL = options.directory
            if let name = options.fileName {
                panel.nameFieldStringValue = name
            }
            if !options.filters.isEmpty {
                let exts = options.filters.flatMap(\.extensions)
                panel.allowedContentTypes = exts.compactMap { UTType(filenameExtension: $0) }
            }
            let response = panel.runModal()
            if response == .OK, let url = panel.url {
                return [url]
            }
            return nil
        }
        #elseif os(Windows) || os(Linux)
        return try DesktopServices.choose(kind: kind, options: options)
        #else
        throw FileDialogError("native file dialogs are unsupported on this platform")
        #endif
    }
}

// MARK: - 4. Open URL

public enum OpenUrlError: Error, Sendable, Equatable, CustomStringConvertible {
    case empty
    case invalid
    case unsupportedScheme(String)
    case failed(String)

    public var description: String {
        switch self {
        case .empty: return "empty link"
        case .invalid: return "not a valid link"
        case .unsupportedScheme(let s): return "links with the \(s): scheme can't be opened"
        case .failed(let why): return "couldn't open the link: \(why)"
        }
    }
}

public struct OpenUrlRequest: Sendable, Equatable {
    public let url: String
    public let sameTab: Bool

    public init(url: String, sameTab: Bool = false) {
        self.url = url
        self.sameTab = sameTab
    }
}

public final class UrlOpener: @unchecked Sendable {
    public static let maxLength = 8192

    private let lock = NSLock()
    private var recordedRequests: [OpenUrlRequest] = []
    public var headless: Bool

    public init(headless: Bool = false) {
        self.headless = headless
    }

    public static func validate(_ raw: String) throws -> String {
        try checkLink(raw, relative: false)
    }

    public static func checkSameTab(_ raw: String) throws -> String {
        #if os(WASI)
        return try checkLink(raw, relative: true)
        #else
        return try checkLink(raw, relative: false)
        #endif
    }

    /// Validates an outbound or web same-tab link (`open_url::check_same_tab`).
    public static func validateSameTab(_ raw: String, allowRelative: Bool = false) throws -> String {
        try checkLink(raw, relative: allowRelative)
    }

    internal static func checkLink(_ raw: String, relative: Bool) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OpenUrlError.empty }
        let utf8 = Array(trimmed.utf8)
        let forbiddenChars = CharacterSet(charactersIn: "\\\"<>`^{|}")
        let hasBadScalar = trimmed.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
                || forbiddenChars.contains(scalar)
        }
        if utf8.count > maxLength || hasBadScalar || badPercent(utf8) {
            throw OpenUrlError.invalid
        }
        if relative {
            // Refuse scheme-relative URLs starting with "//" (#1488).
            if trimmed.hasPrefix("//") {
                throw OpenUrlError.invalid
            }
            if let idx = trimmed.firstIndex(where: { $0 == ":" || $0 == "/" || $0 == "?" || $0 == "#" }) {
                if trimmed[idx] != ":" {
                    return trimmed
                }
            } else {
                return trimmed
            }
        }
        guard let colonIdx = trimmed.firstIndex(of: ":") else {
            throw OpenUrlError.invalid
        }
        let rawScheme = String(trimmed[..<colonIdx])
        let scheme = rawScheme.lowercased()
        let rest = String(trimmed[trimmed.index(after: colonIdx)...])
        guard
            let first = scheme.first,
            first.isASCII,
            first.isLetter,
            scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") })
        else {
            throw OpenUrlError.invalid
        }
        switch scheme {
        case "http", "https":
            guard rest.hasPrefix("//") else { throw OpenUrlError.invalid }
            let after = rest.dropFirst(2)
            let tailStart = after.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? after.endIndex
            let authority = String(after[..<tailStart])
            let tail = after[tailStart...]
            if tail.contains("[") || tail.contains("]") || !validAuthority(authority) {
                throw OpenUrlError.invalid
            }
        case "mailto":
            if rest.isEmpty || rest.hasPrefix("//") || rest.contains("[") || rest.contains("]") {
                throw OpenUrlError.invalid
            }
        default:
            throw OpenUrlError.unsupportedScheme(scheme)
        }
        return "\(scheme):\(rest)"
    }

    private static func badPercent(_ bytes: [UInt8]) -> Bool {
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25 {
                guard i + 2 < bytes.count else { return true }
                let a = bytes[i + 1]
                let b = bytes[i + 2]
                if !isAsciiHexDigit(a) || !isAsciiHexDigit(b) || (a == 0x30 && b == 0x30) {
                    return true
                }
                i += 3
            } else {
                i += 1
            }
        }
        return false
    }

    private static func isAsciiHexDigit(_ b: UInt8) -> Bool {
        (0x30...0x39).contains(b) || (0x41...0x46).contains(b) || (0x61...0x66).contains(b)
    }

    private static func validAuthority(_ authority: String) -> Bool {
        let hostPort: String
        if let atIdx = authority.lastIndex(of: "@") {
            let userinfo = authority[..<atIdx]
            if userinfo.isEmpty || userinfo.contains("[") || userinfo.contains("]") || userinfo.contains("@") {
                return false
            }
            hostPort = String(authority[authority.index(after: atIdx)...])
        } else {
            hostPort = authority
        }

        let port: String?
        if hostPort.hasPrefix("[") {
            let rest = hostPort.dropFirst()
            guard let closeIdx = rest.firstIndex(of: "]") else { return false }
            let ipv6 = rest[..<closeIdx]
            let portPart = rest[rest.index(after: closeIdx)...]
            guard
                ipv6.count >= 2,
                ipv6.contains(":"),
                !ipv6.hasPrefix("."),
                !ipv6.contains(".."),
                ipv6.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") })
            else {
                return false
            }
            if !portPart.isEmpty && !portPart.hasPrefix(":") {
                return false
            }
            port = portPart.hasPrefix(":") ? String(portPart.dropFirst()) : nil
        } else if hostPort.contains("[") || hostPort.contains("]") {
            return false
        } else {
            let host: String
            if let colonIdx = hostPort.firstIndex(of: ":") {
                host = String(hostPort[..<colonIdx])
                port = String(hostPort[hostPort.index(after: colonIdx)...])
            } else {
                host = hostPort
                port = nil
            }
            if host.isEmpty || host.hasPrefix(".") || host.contains("..") || host.contains("%") || host.contains(":") {
                return false
            }
        }

        if let p = port {
            return !p.isEmpty && p.allSatisfy { $0.isASCII && $0.isNumber } && UInt16(p) != nil
        }
        return true
    }

    internal static func percentEncodeNonAscii(_ url: String) -> String {
        let utf8 = url.utf8
        if utf8.allSatisfy({ $0 < 0x80 }) { return url }
        var out = ""
        out.reserveCapacity(utf8.count + 16)
        for byte in utf8 {
            if byte < 0x80 {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    /// Percent-encodes non-ASCII bytes outside the `http:`/`https:` host segment so Foundation
    /// IDNA-encodes international hostnames without double-encoding existing `%XX` escapes (`#1723`).
    public static func encodeOutsideHost(_ url: String) -> String {
        guard url.hasPrefix("http://") || url.hasPrefix("https://"),
              let schemeEnd = url.range(of: "://")?.upperBound else {
            return percentEncodeNonAscii(url)
        }
        let after = url[schemeEnd...]
        let tailStart = after.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? after.endIndex
        let authority = after[..<tailStart]
        let tail = after[tailStart...]

        let prefix = String(url[..<schemeEnd])
        let encodedAuthority: String
        if let atIdx = authority.lastIndex(of: "@") {
            let userinfo = String(authority[..<atIdx])
            let hostPort = String(authority[authority.index(after: atIdx)...])
            encodedAuthority = "\(percentEncodeNonAscii(userinfo))@\(hostPort)"
        } else {
            encodedAuthority = String(authority)
        }
        return "\(prefix)\(encodedAuthority)\(percentEncodeNonAscii(String(tail)))"
    }

    /// Builds a `Foundation.URL` preserving IDNA encoding of international hosts on macOS (`#1723`).
    public static func buildMacOSURL(_ normalized: String) -> URL? {
        let prepared = encodeOutsideHost(normalized)
        if let comps = URLComponents(string: prepared), let url = comps.url {
            if let host = comps.host, host.hasPrefix("-") || host.hasSuffix("-") {
                return nil
            }
            return url
        }
        return URL(string: prepared)
    }

    /// Opens `raw` and returns a structured `Result<Void, OpenUrlError>` (`Tx::open_url_then`, `#2154`).
    @discardableResult
    public func openWithOutcome(_ raw: String, sameTab: Bool = false) -> Result<Void, OpenUrlError> {
        do {
            _ = try open(raw, sameTab: sameTab)
            return .success(())
        } catch let err as OpenUrlError {
            return .failure(err)
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
    }

    @discardableResult
    public func open(_ raw: String, sameTab: Bool = false) throws -> String {
        let normalized = sameTab ? try Self.checkSameTab(raw) : try Self.validate(raw)
        let req = OpenUrlRequest(url: normalized, sameTab: sameTab)
        if headless {
            lock.lock()
            recordedRequests.append(req)
            lock.unlock()
            return normalized
        }
        #if os(macOS)
        guard let nsUrl = Self.buildMacOSURL(normalized) else {
            throw OpenUrlError.invalid
        }
        guard NSWorkspace.shared.open(nsUrl) else {
            throw OpenUrlError.failed("no app opened it")
        }
        return normalized
        #elseif canImport(UIKit) && !os(watchOS)
        #if os(iOS)
        // iOS links (upstream 5d631b188 `links::native::open_url`): encode + UIApplication.open on main.
        if Thread.isMainThread {
            if case .failure(let err) = IOSLinks.openURL(normalized) { throw err }
            return normalized
        }
        #endif
        guard let nsUrl = Self.buildMacOSURL(normalized) ?? URL(string: normalized) else {
            throw OpenUrlError.failed("Invalid URL \(normalized)")
        }
        Task { @MainActor in
            UIApplication.shared.open(nsUrl, options: [:], completionHandler: nil)
        }
        return normalized
        #elseif os(Windows) || os(Linux)
        try DesktopServices.openURL(normalized)
        return normalized
        #else
        lock.lock()
        recordedRequests.append(req)
        lock.unlock()
        return normalized
        #endif
    }

    public func takeRequests() -> [OpenUrlRequest] {
        lock.lock()
        defer { lock.unlock() }
        let out = recordedRequests
        recordedRequests.removeAll()
        return out
    }
}

// MARK: - Dynamic URL Scheme Registration (`open_url/scheme.rs`, `#2185`)

/// Validates and registers custom URL schemes at runtime (`AppHandle::register_url_scheme`).
public enum UrlSchemeRegistry {
    public static let maxLength: Int = 256

    private static let lock = NSLock()
    nonisolated(unsafe) private static var recordedHeadlessSchemes: [String] = []

    /// Validates `scheme` per RFC 3986 (`ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`) and returns
    /// it lowercased (`open_url/scheme.rs::check`).
    public static func validateScheme(_ scheme: String) -> Result<String, UrlSchemeError> {
        guard !scheme.isEmpty,
              scheme.count <= maxLength,
              let first = scheme.first,
              first.isASCII,
              first.isLetter,
              scheme.allSatisfy({
                  $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".")
              }) else {
            return .failure(.invalid)
        }
        return .success(scheme.lowercased())
    }

    /// Takes schemes recorded during headless runs/tests (`Runtime::take_url_scheme_requests`).
    public static func takeHeadlessRequests() -> [String] {
        lock.withLock {
            let out = recordedHeadlessSchemes
            recordedHeadlessSchemes.removeAll()
            return out
        }
    }

    /// Claims `scheme` either headless (recording it and answering `.success(())`) or via the host OS.
    public static func register(scheme raw: String, headless: Bool = false) -> RegisterUrlScheme {
        let handle = RegisterUrlScheme(scheme: raw)
        switch validateScheme(raw) {
        case .failure(let err):
            handle.resolve(.failure(err))
            return handle
        case .success(let normalized):
            if headless {
                lock.withLock { recordedHeadlessSchemes.append(normalized) }
                handle.resolve(.success(()))
                return handle
            }
            registerNative(scheme: normalized, handle: handle)
            return handle
        }
    }

    private static func registerNative(scheme: String, handle: RegisterUrlScheme) {
        #if os(macOS)
        let bundle = Bundle.main
        let bundlePath = bundle.bundlePath
        guard bundlePath.hasSuffix(".app"),
              let bundleId = bundle.bundleIdentifier,
              !bundleId.isEmpty else {
            handle.resolve(.failure(.unsupported("the app isn't running from an .app bundle with a bundle identifier")))
            return
        }
        let bundleURL = bundle.bundleURL
        let work: @Sendable () -> Void = {
            NSWorkspace.shared.setDefaultApplication(at: bundleURL, toOpenURLsWithScheme: scheme) { error in
                if let error {
                    handle.resolve(.failure(.failed(error.localizedDescription)))
                } else {
                    handle.resolve(.success(()))
                }
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
        #else
        handle.resolve(.failure(.unsupported("this platform has no per-app default URL scheme handler Rune can set")))
        #endif
    }
}

extension RegisterUrlScheme {
    /// Current outcome once settled, or `nil` while still pending.
    public var outcome: Result<Void, UrlSchemeError>? {
        lock.withLock { outcomeStorage }
    }

    /// Resolves this registration handle once (subsequent calls are ignored).
    public func resolve(_ result: Result<Void, UrlSchemeError>) {
        lock.withLock {
            if outcomeStorage == nil {
                outcomeStorage = result
            }
        }
    }

    /// Awaits settlement of this registration handle (`Future` parity for `RegisterUrlScheme`).
    public func wait(pollIntervalNanoseconds: UInt64 = 5_000_000) async -> Result<Void, UrlSchemeError> {
        while true {
            if let settled = outcome {
                return settled
            }
            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
    }
}

// MARK: - 5. Popup Menu & Native Menu

public struct PopupMenuItem: Sendable, Equatable {
    public var id: String
    public var title: String
    public var enabled: Bool
    public var checked: Bool
    public var keyEquivalent: String?
    public var symbolName: String?

    public init(
        id: String,
        title: String,
        enabled: Bool = true,
        checked: Bool = false,
        keyEquivalent: String? = nil,
        symbolName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.enabled = enabled
        self.checked = checked
        self.keyEquivalent = keyEquivalent
        self.symbolName = symbolName
    }
}

public indirect enum PopupMenuEntry: Sendable, Equatable {
    case item(PopupMenuItem)
    case separator
    case submenu(title: String, menu: PopupMenu, enabled: Bool)
}

extension PopupMenuStyle {
    /// Builder modifiers matching upstream `popup_menu/style.rs` (`#2152`).
    public static func new() -> PopupMenuStyle { PopupMenuStyle() }
    public func background(_ color: Color) -> Self { var c = self; c.background = color; return c }
    public func text(_ color: Color) -> Self { var c = self; c.text = color; return c }
    public func muted(_ color: Color) -> Self { var c = self; c.muted = color; return c }
    public func separator(_ color: Color) -> Self { var c = self; c.separator = color; return c }
    public func highlight(_ color: Color) -> Self { var c = self; c.highlight = color; return c }
    public func fontFamily(_ family: String) -> Self { var c = self; c.fontFamily = family; return c }
    public func fontSize(_ size: Float) -> Self { var c = self; c.fontSize = size; return c }
    public func lineHeight(_ height: Float) -> Self { var c = self; c.lineHeight = height; return c }
    public func padding(_ padding: Float) -> Self { var c = self; c.padding = padding; return c }
    public func cornerRadius(_ radius: Float) -> Self { var c = self; c.cornerRadius = radius; return c }
    public func itemCornerRadius(_ radius: Float) -> Self { var c = self; c.itemCornerRadius = radius; return c }

    /// Serializes set style fields as web-ready JSON (`PopupMenuStyle::to_json`, `#2152`).
    public func toJSONObject() -> [String: Any] {
        var out: [String: Any] = [:]
        func hexString(_ c: Color) -> String {
            func ch(_ v: Float) -> UInt8 {
                let srgb = DragImage.srgbEncode(v)
                return UInt8(max(0, min(255, Int((srgb * 255.0).rounded()))))
            }
            let a = UInt8(max(0, min(255, Int((max(0, min(1, c.a)) * 255.0).rounded()))))
            return String(format: "#%02x%02x%02x%02x", ch(c.r), ch(c.g), ch(c.b), a)
        }
        if let c = background { out["bg"] = hexString(c) }
        if let c = text { out["fg"] = hexString(c) }
        if let c = muted { out["muted"] = hexString(c) }
        if let c = separator { out["line"] = hexString(c) }
        if let c = highlight { out["hover"] = hexString(c) }
        if let family = fontFamily?.trimmingCharacters(in: .whitespacesAndNewlines), !family.isEmpty {
            out["fontFamily"] = family
        }
        if let x = fontSize, x.isFinite, x > 0 { out["fontSize"] = x }
        if let x = lineHeight, x.isFinite, x > 0 { out["lineHeight"] = x }
        if let x = padding, x.isFinite { out["padding"] = max(0, x) }
        if let x = cornerRadius, x.isFinite { out["radius"] = max(0, x) }
        if let x = itemCornerRadius, x.isFinite { out["itemRadius"] = max(0, x) }
        return out
    }
}

public struct PopupMenu: Sendable, Equatable {
    public var entries: [PopupMenuEntry]
    public var selectedId: String?
    public var menuStyle: PopupMenuStyle?

    public init(entries: [PopupMenuEntry] = [], selectedId: String? = nil, menuStyle: PopupMenuStyle? = nil) {
        self.entries = entries
        self.selectedId = selectedId
        self.menuStyle = menuStyle
    }

    /// Sets the visual palette/style for web-drawn pop-up menus (`PopupMenu::style`, `#2152`).
    public func style(_ style: PopupMenuStyle) -> PopupMenu {
        var copy = self
        copy.menuStyle = style
        return copy
    }

    public static func picker(_ choices: [(String, String)], selected: String? = nil) -> PopupMenu {
        var menu = PopupMenu(
            entries: choices.map { pair in
                .item(PopupMenuItem(id: pair.0, title: pair.1, checked: selected == pair.0))
            },
            selectedId: selected
        )
        if let selected {
            menu = menu.selected(selected)
        }
        return menu
    }

    public static func picker(_ choices: [PopupMenuItem], selected: String? = nil) -> PopupMenu {
        let entries: [PopupMenuEntry] = choices.map { item in
            var copy = item
            if let selected, copy.id == selected {
                copy.checked = true
            }
            return .item(copy)
        }
        return PopupMenu(entries: entries, selectedId: selected)
    }

    public func item(_ item: PopupMenuItem) -> PopupMenu {
        var copy = self
        copy.entries.append(.item(item))
        return copy
    }

    public func item(
        _ id: String,
        _ title: String,
        enabled: Bool = true,
        checked: Bool = false,
        keyEquivalent: String? = nil,
        symbolName: String? = nil
    ) -> PopupMenu {
        item(PopupMenuItem(
            id: id,
            title: title,
            enabled: enabled,
            checked: checked,
            keyEquivalent: keyEquivalent,
            symbolName: symbolName
        ))
    }

    public func separator() -> PopupMenu {
        var copy = self
        copy.entries.append(.separator)
        return copy
    }

    public func submenu(_ title: String, _ menu: PopupMenu, enabled: Bool = true) -> PopupMenu {
        var copy = self
        copy.entries.append(.submenu(title: title, menu: menu, enabled: enabled))
        return copy
    }

    /// Sets which item the menu opens over (`PopupMenu::selected`), without altering checkmarks.
    public func selected(_ id: String?) -> PopupMenu {
        var copy = self
        copy.selectedId = id
        return copy
    }

    public mutating func addItem(_ item: PopupMenuItem) {
        entries.append(.item(item))
    }

    public mutating func addSeparator() {
        entries.append(.separator)
    }

    public mutating func addSubmenu(title: String, menu: PopupMenu, enabled: Bool = true) {
        entries.append(.submenu(title: title, menu: menu, enabled: enabled))
    }

    public func findItem(id: String) -> PopupMenuItem? {
        lookupItem(id: id, ancestorsEnabled: true)?.item
    }

    private func lookupItem(id: String, ancestorsEnabled: Bool) -> (item: PopupMenuItem, enabled: Bool)? {
        for entry in entries {
            switch entry {
            case .item(let item) where item.id == id:
                return (item, ancestorsEnabled && item.enabled)
            case .submenu(_, let sub, let enabled):
                if let found = sub.lookupItem(id: id, ancestorsEnabled: ancestorsEnabled && enabled) { return found }
            default:
                break
            }
        }
        return nil
    }

    public func validate() throws {
        var seen = Set<String>()
        try validate(seen: &seen)
    }

    private func validate(seen: inout Set<String>) throws {
        for entry in entries {
            switch entry {
            case .item(let item):
                if item.id.isEmpty {
                    throw PopupMenuError.emptyId
                }
                if !seen.insert(item.id).inserted {
                    throw PopupMenuError.duplicateId(item.id)
                }
            case .submenu(_, let sub, _):
                try sub.validate(seen: &seen)
            case .separator:
                break
            }
        }
    }

    public func checkSelectable(id: String) throws {
        guard let found = lookupItem(id: id, ancestorsEnabled: true) else {
            throw PopupMenuError.unknownItem(id)
        }
        guard found.enabled else {
            throw PopupMenuError.disabled(id)
        }
    }

    public func toJSONObject() -> [String: Any] {
        let itemsJSON: [[String: Any]] = entries.map { entry in
            switch entry {
            case .item(let item):
                var d: [String: Any] = [
                    "id": item.id,
                    "title": item.title,
                    "enabled": item.enabled,
                    "checked": item.checked,
                ]
                if let eq = item.keyEquivalent { d["keyEquivalent"] = eq }
                if let sym = item.symbolName { d["symbol"] = sym }
                return d
            case .separator:
                return ["separator": true]
            case .submenu(let title, let sub, let enabled):
                var d: [String: Any] = [
                    "submenu": title,
                    "menu": sub.toJSONObject(),
                ]
                if !enabled {
                    d["enabled"] = false
                }
                return d
            }
        }
        var out: [String: Any] = ["items": itemsJSON]
        if let selectedId {
            out["selected"] = selectedId
        }
        if let styleJSON = menuStyle?.toJSONObject(), !styleJSON.isEmpty {
            out["style"] = styleJSON
        }
        return out
    }

    #if os(macOS)
    @MainActor
    public func buildNSMenu(target: AnyObject? = nil, action: Selector? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .item(let item):
                let nsItem = NSMenuItem(title: item.title, action: action, keyEquivalent: item.keyEquivalent ?? "")
                nsItem.target = target
                nsItem.representedObject = item.id
                nsItem.isEnabled = item.enabled
                nsItem.state = item.checked ? .on : .off
                if let sym = item.symbolName {
                    nsItem.image = NSImage(systemSymbolName: sym, accessibilityDescription: item.title)
                }
                menu.addItem(nsItem)
            case .submenu(let title, let sub, let enabled):
                let nsItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                nsItem.isEnabled = enabled
                nsItem.submenu = sub.buildNSMenu(target: target, action: action)
                menu.addItem(nsItem)
            }
        }
        return menu
    }
    #endif
}

public enum NativeMenuLocation: Sendable, Equatable {
    /// The application's menu, grouped under its title on Windows and Linux.
    case app
    /// A top-level menu with the supplied title.
    case named(String)
    /// The macOS Dock menu. Windows and Linux report this destination through `AppHandle.takeMenuErrors()`.
    case dock
}

public enum MenuError: Error, Sendable, Equatable {
    case unsupported
    case notRunning
    case invalid(String)
    case unknownItem(String)
    case ambiguousTitle(String)
    case disabled(String)
    case inUse
    case backend(String)
}

public struct NativeMenuItem<State> {
    public var id: String
    public var title: String
    public var location: NativeMenuLocation
    public var afterId: String?
    public var keyEquivalent: String?
    public var keysFirst: Bool
    public var enabled: Bool
    public var checked: Bool
    public var isSeparator: Bool
    /// Shown on macOS in place of the item before it while its extra modifier is held (`MenuItem::alternate`, `#1424`).
    public var isAlternate: Bool
    /// Replaces the standard macOS About item in the app menu (`MenuItem::about`, `#1904`).
    public var replacesAbout: Bool
    /// Nested child items when this item is a submenu (`MenuItem::submenu`, `#1944`).
    public var submenuItems: [NativeMenuItem<State>]?
    public var action: (inout State, inout Tx) -> Void

    public init(
        id: String? = nil,
        title: String,
        location: NativeMenuLocation = .app,
        afterId: String? = nil,
        keyEquivalent: String? = nil,
        keysFirst: Bool = false,
        enabled: Bool = true,
        checked: Bool = false,
        isAlternate: Bool = false,
        replacesAbout: Bool = false,
        submenuItems: [NativeMenuItem<State>]? = nil,
        action: @escaping (inout State, inout Tx) -> Void
    ) {
        self.id = id ?? title
        self.title = title
        self.location = location
        self.afterId = afterId
        self.keyEquivalent = keyEquivalent
        self.keysFirst = keysFirst
        self.enabled = enabled
        self.checked = checked
        self.isSeparator = false
        self.isAlternate = isAlternate
        self.replacesAbout = replacesAbout
        self.submenuItems = submenuItems
        self.action = action
    }

    /// Closure-backed menu item constructor matching upstream `MenuItem::with_action` (`#1944`).
    public static func withAction(
        id: String? = nil,
        title: String,
        location: NativeMenuLocation = .app,
        afterId: String? = nil,
        keyEquivalent: String? = nil,
        keysFirst: Bool = false,
        enabled: Bool = true,
        checked: Bool = false,
        action: @escaping (inout State, inout Tx) -> Void
    ) -> NativeMenuItem<State> {
        NativeMenuItem(
            id: id,
            title: title,
            location: location,
            afterId: afterId,
            keyEquivalent: keyEquivalent,
            keysFirst: keysFirst,
            enabled: enabled,
            checked: checked,
            action: action
        )
    }

    /// Custom About item replacing macOS's standard About panel entry (`MenuItem::about`, `#1904`).
    public static func about(
        title: String,
        id: String? = nil,
        action: @escaping (inout State, inout Tx) -> Void
    ) -> NativeMenuItem<State> {
        NativeMenuItem(
            id: id ?? title,
            title: title,
            location: .app,
            replacesAbout: true,
            action: action
        )
    }

    /// Nested submenu item (`MenuItem::submenu`, `#1944`).
    public static func submenu(
        id: String? = nil,
        title: String,
        location: NativeMenuLocation = .app,
        afterId: String? = nil,
        enabled: Bool = true,
        items: [NativeMenuItem<State>]
    ) -> NativeMenuItem<State> {
        NativeMenuItem(
            id: id ?? title,
            title: title,
            location: location,
            afterId: afterId,
            enabled: enabled,
            submenuItems: items,
            action: { _, _ in }
        )
    }

    /// Marks this item as an alternate to the item immediately before it (`MenuItem::alternate`, `#1424`).
    public func alternate(_ on: Bool = true) -> NativeMenuItem<State> {
        var copy = self
        copy.isAlternate = on
        return copy
    }

    public static func separator(location: NativeMenuLocation = .app) -> NativeMenuItem<State> {
        var item = NativeMenuItem(id: "__sep__", title: "", location: location, action: { _, _ in })
        item.isSeparator = true
        return item
    }

    /// Whether this item represents a submenu container.
    public var isSubmenu: Bool { submenuItems != nil }
}

/// Manages top-level native application menus and dispatches menu item actions deterministically.
public final class NativeMenuBar<State> {
    public private(set) var items: [NativeMenuItem<State>] = []

    public init(items: [NativeMenuItem<State>] = []) {
        self.items = items
    }

    public func setItems(_ newItems: [NativeMenuItem<State>]) {
        self.items = newItems
    }

    public func setValidatedItems(_ newItems: [NativeMenuItem<State>]) throws {
        try NativeMenuValidator.validate(newItems)
        self.items = newItems
    }

    public func dispatch(id selector: String, state: inout State, tx: inout Tx) throws {
        let item = try NativeMenuValidator.lookupItem(selector: selector, in: items)
        item.action(&state, &tx)
    }

    #if os(macOS)
    @MainActor
    public func buildMainMenu(target: AnyObject? = nil, action: Selector? = nil) -> NSMenu {
        let mainMenu = NSMenu()
        var grouped: [(String, [NativeMenuItem<State>])] = []
        var appItems: [NativeMenuItem<State>] = []

        for item in items {
            switch item.location {
            case .app:
                appItems.append(item)
            case .named(let name):
                if let idx = grouped.firstIndex(where: { $0.0 == name }) {
                    grouped[idx].1.append(item)
                } else {
                    grouped.append((name, [item]))
                }
            case .dock:
                break
            }
        }

        func populate(_ menu: NSMenu, from list: [NativeMenuItem<State>]) {
            for entry in list {
                if entry.isSeparator {
                    menu.addItem(.separator())
                } else if let children = entry.submenuItems {
                    let nsItem = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                    nsItem.isEnabled = entry.enabled
                    let sub = NSMenu(title: entry.title)
                    sub.autoenablesItems = false
                    populate(sub, from: children)
                    nsItem.submenu = sub
                    menu.addItem(nsItem)
                } else {
                    let nsItem = NSMenuItem(title: entry.title, action: action, keyEquivalent: entry.keyEquivalent ?? "")
                    nsItem.target = target
                    nsItem.representedObject = entry.id
                    nsItem.isEnabled = entry.enabled
                    nsItem.state = entry.checked ? .on : .off
                    nsItem.isAlternate = entry.isAlternate
                    menu.addItem(nsItem)
                }
            }
        }

        if !appItems.isEmpty {
            let root = NSMenuItem(title: "App", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "App")
            sub.autoenablesItems = false
            populate(sub, from: appItems)
            root.submenu = sub
            mainMenu.addItem(root)
        }
        for (name, list) in grouped {
            let root = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: name)
            sub.autoenablesItems = false
            populate(sub, from: list)
            root.submenu = sub
            mainMenu.addItem(root)
        }
        return mainMenu
    }
    #endif
}

// MARK: - 6. System Tray

public struct TrayIcon: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public let rgba: Data
    /// macOS template image mode adapting monochrome icons to menu-bar light/dark appearance (`TrayIcon::template`, `#1938`).
    public var isTemplate: Bool

    public init(width: UInt32, height: UInt32, rgba: Data, isTemplate: Bool = false) {
        self.width = width
        self.height = height
        self.rgba = rgba
        self.isTemplate = isTemplate
    }

    /// Marks this icon as a macOS template image (`TrayIcon::template`, `#1938`).
    public func template(_ on: Bool = true) -> TrayIcon {
        var copy = self
        copy.isTemplate = on
        return copy
    }

    /// Validates dimensions and RGBA byte length using overflow-checked multiplication (`#1481`).
    public var isValid: Bool {
        guard width > 0, height > 0, width <= 4096, height <= 4096 else { return false }
        let (pixels, pOverflow) = UInt64(width).multipliedReportingOverflow(by: UInt64(height))
        guard !pOverflow else { return false }
        let (expectedBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
        guard !bOverflow else { return false }
        return UInt64(rgba.count) == expectedBytes
    }

    public func validated() throws -> TrayIcon {
        guard isValid else {
            throw TrayError.backend("invalid tray icon dimensions or RGBA length (\(width)x\(height), \(rgba.count) bytes)")
        }
        return self
    }
}

/// Tray label escaping and UTF-16 tooltip truncation (`tray.rs`, `#1222`).
public enum TrayLabelFormatting {
    /// Escapes a tray menu label so Win32 `AppendMenuW` displays it literally (`&` -> `&&`, `\t` -> ` `, strips NUL).
    public static func win32MenuLabel(_ label: String) -> String {
        var out = ""
        out.reserveCapacity(label.count)
        for scalar in label.unicodeScalars {
            switch scalar {
            case "&": out.append("&&")
            case "\t": out.append(" ")
            case "\0": break
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Escapes a tray menu label so `com.canonical.dbusmenu` displays `_` literally (`_` -> `__`, strips NUL).
    public static func dbusMenuLabel(_ label: String) -> String {
        var out = ""
        out.reserveCapacity(label.count)
        for scalar in label.unicodeScalars {
            switch scalar {
            case "_": out.append("__")
            case "\0": break
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Encodes `text` as UTF-16 code units fitting in `maxUnits` without splitting a surrogate pair
    /// or embedding interior NULs (`tray.rs::truncate_utf16`, `#1222`).
    public static func truncateUTF16(_ text: String, maxUnits: Int) -> [UInt16] {
        guard maxUnits > 0 else { return [] }
        var out: [UInt16] = []
        out.reserveCapacity(min(text.utf16.count, maxUnits))
        for scalar in text.unicodeScalars {
            if scalar == "\0" { continue }
            let encoded = scalar.utf16
            if out.count + encoded.count > maxUnits { break }
            out.append(contentsOf: encoded)
        }
        return out
    }
}

public enum TrayItem: Sendable, Equatable {
    case action(id: String, label: String, enabled: Bool)
    case check(id: String, label: String, checked: Bool, enabled: Bool)
    case separator

    public static func action(id: String, label: String) -> TrayItem {
        .action(id: id, label: label, enabled: true)
    }

    /// Checkable tray menu entry (`TrayItem::check`, `#1959`).
    public static func check(id: String, label: String, checked: Bool) -> TrayItem {
        .check(id: id, label: label, checked: checked, enabled: true)
    }

    public func enabled(_ value: Bool) -> TrayItem {
        switch self {
        case .separator:
            return .separator
        case let .action(id, label, _):
            return .action(id: id, label: label, enabled: value)
        case let .check(id, label, checked, _):
            return .check(id: id, label: label, checked: checked, enabled: value)
        }
    }
}

/// Cross-platform macOS tray geometry, click classification, and RGBA premultiplication (`tray.rs` / `tray/macos.rs`).
public enum MacOSTrayLogic {
    public enum ClickAction: Sendable, Equatable {
        case activate
        case showMenu
    }

    public static func classifyClick(isRight: Bool, control: Bool) -> ClickAction {
        (isRight || control) ? .showMenu : .activate
    }

    /// Point size preserving the icon's aspect ratio at the status bar thickness (`macos_icon_point_size`).
    public static func iconPointSize(width: UInt32, height: UInt32, thickness: Double) -> (Double, Double)? {
        guard width > 0, height > 0, thickness.isFinite, thickness > 0 else { return nil }
        let targetH = max(1.0, thickness - 4.0)
        let aspect = Double(width) / Double(height)
        return (max(1.0, targetH * aspect), targetH)
    }

    /// Converts macOS AppKit bottom-left screen rect into physical top-left `[x, y, w, h]` (`macos_screen_rect_to_physical`).
    public static func screenRectToPhysical(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        primaryHeight: Double,
        scale: Double
    ) -> [Int32]? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              primaryHeight.isFinite, scale.isFinite, scale > 0, width > 0, height > 0 else {
            return nil
        }
        let topY = primaryHeight - (y + height)
        return [
            Int32((x * scale).rounded()),
            Int32((topY * scale).rounded()),
            Int32((width * scale).rounded()),
            Int32((height * scale).rounded()),
        ]
    }

    /// Premultiplies straight RGBA8 row bytes for AppKit `NSBitmapImageRep` (`premultiply_rgba`).
    public static func premultiplyRGBA(_ src: [UInt8]) -> [UInt8] {
        var dst = [UInt8](repeating: 0, count: src.count)
        let count = src.count - (src.count % 4)
        for i in stride(from: 0, to: count, by: 4) {
            let a = UInt16(src[i + 3])
            if a == 255 {
                dst[i] = src[i]
                dst[i + 1] = src[i + 1]
                dst[i + 2] = src[i + 2]
                dst[i + 3] = 255
            } else if a == 0 {
                dst[i] = 0; dst[i + 1] = 0; dst[i + 2] = 0; dst[i + 3] = 0
            } else {
                dst[i] = UInt8((UInt16(src[i]) * a + 127) / 255)
                dst[i + 1] = UInt8((UInt16(src[i + 1]) * a + 127) / 255)
                dst[i + 2] = UInt8((UInt16(src[i + 2]) * a + 127) / 255)
                dst[i + 3] = UInt8(a)
            }
        }
        return dst
    }
}

/// Stable-ID Linux `com.canonical.dbusmenu` model matching upstream `tray.rs::DbusMenu` (`#1460`, `#1959`).
public struct DbusMenuModel: Sendable {
    public enum PropertyValue: Sendable, Equatable {
        case string(String)
        case bool(Bool)
        case int(Int32)
    }

    private enum Key: Hashable {
        case action(String, Int)
        case check(String, Int)
        case separator(Int)
    }

    private struct Entry {
        let id: Int32
        let key: Key
        let item: TrayItem
    }

    private var nextId: Int32 = 1
    private var entries: [Entry] = []

    public init(items: [TrayItem] = []) {
        update(items)
    }

    public var ids: [Int32] { entries.map(\.id) }

    public mutating func update(_ items: [TrayItem]) {
        var existingByKey: [Key: Int32] = [:]
        for entry in entries {
            existingByKey[entry.key] = entry.id
        }
        var actionCounts: [String: Int] = [:]
        var checkCounts: [String: Int] = [:]
        var sepCount = 0
        var nextEntries: [Entry] = []
        nextEntries.reserveCapacity(items.count)

        for item in items {
            let key: Key
            switch item {
            case .action(let id, _, _):
                let occ = actionCounts[id, default: 0]
                actionCounts[id] = occ + 1
                key = .action(id, occ)
            case .check(let id, _, _, _):
                let occ = checkCounts[id, default: 0]
                checkCounts[id] = occ + 1
                key = .check(id, occ)
            case .separator:
                key = .separator(sepCount)
                sepCount += 1
            }
            let assignedId: Int32
            if let existing = existingByKey.removeValue(forKey: key) {
                assignedId = existing
            } else {
                assignedId = nextId
                nextId += 1
            }
            nextEntries.append(Entry(id: assignedId, key: key, item: item))
        }
        entries = nextEntries
    }

    public func properties(for id: Int32) -> [(String, PropertyValue)] {
        guard let entry = entries.first(where: { $0.id == id }) else { return [] }
        switch entry.item {
        case .separator:
            return [("type", .string("separator"))]
        case .action(_, let label, let enabled):
            return [
                ("type", .string("standard")),
                ("label", .string(TrayLabelFormatting.dbusMenuLabel(label))),
                ("enabled", .bool(enabled)),
            ]
        case .check(_, let label, let checked, let enabled):
            return [
                ("type", .string("standard")),
                ("label", .string(TrayLabelFormatting.dbusMenuLabel(label))),
                ("enabled", .bool(enabled)),
                ("toggle-type", .string("checkmark")),
                ("toggle-state", .int(checked ? 1 : 0)),
            ]
        }
    }

    public func actionId(for id: Int32) -> String? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        switch entry.item {
        case .separator: return nil
        case .action(let actionId, _, let enabled): return enabled ? actionId : nil
        case .check(let actionId, _, _, let enabled): return enabled ? actionId : nil
        }
    }
}

public enum TrayEvent: Sendable, Equatable {
    case activate(token: String?)
    case menu(String)
}

public struct TraySpec: Sendable, Equatable {
    public var id: String
    public var title: String
    public var tooltip: String
    public var iconName: String
    public var icon: TrayIcon?
    public var menu: [TrayItem]

    public init(
        id: String,
        title: String,
        tooltip: String = "",
        iconName: String = "",
        icon: TrayIcon? = nil,
        menu: [TrayItem] = []
    ) {
        self.id = id
        self.title = title
        self.tooltip = tooltip
        self.iconName = iconName
        self.icon = icon
        self.menu = menu
    }
}

public enum TrayError: Error, Sendable, Equatable {
    case unsupported
    case backend(String)
}

/// Native system tray controller with deterministic headless state and full macOS `NSStatusBar`
/// backend (`tray.rs`, `tray/macos.rs`, `#1938`, `#1959`, `#2086`, `#2433`, `#2592`).
public final class SystemTray: @unchecked Sendable {
    private let lock = NSLock()
    private var currentSpec: TraySpec
    private var visible = false
    private var highlightedFlag = false
    private var cachedRect: [Int32]? = nil
    public var spec: TraySpec {
        lock.lock()
        defer { lock.unlock() }
        return currentSpec
    }
    public var isVisible: Bool {
        lock.lock()
        defer { lock.unlock() }
        return visible
    }
    public var isHighlighted: Bool {
        lock.withLock { highlightedFlag }
    }
    private let handler: (@Sendable (TrayEvent) -> Void)?
    #if os(Windows)
    private typealias DesktopTray = WindowsSystemTray
    private var desktopTray: DesktopTray?
    #elseif os(Linux)
    private typealias DesktopTray = LinuxSystemTray
    private var desktopTray: DesktopTray?
    #endif
    #if os(macOS)
    @MainActor private static var liveMacOSTrays: [ObjectIdentifier: WeakTrayRef] = [:]
    private final class WeakTrayRef {
        weak var tray: SystemTray?
        init(_ tray: SystemTray) { self.tray = tray }
    }

    /// Removes all active macOS status items before exit warm-up drain (`tray::remove_all`, `#2086`).
    @MainActor
    public static func removeAllMacOSTrays() {
        let all = Array(liveMacOSTrays.values)
        liveMacOSTrays.removeAll()
        for ref in all {
            ref.tray?.removeNative()
        }
    }

    @MainActor
    private final class TrayTarget: NSObject {
        weak var owner: SystemTray?
        var showingMenu = false
        var lastMenu: NSMenu?

        init(owner: SystemTray) { self.owner = owner }

        @objc func onMenuItem(_ sender: NSMenuItem) {
            // AppKit's item target does not retain `self`; keep both `self` and `owner` alive
            // until the callback returns even if the callback drops the tray (`tray/macos.rs`, `0d6f2445a`).
            withExtendedLifetime(self) {
                guard sender.isEnabled, let id = sender.representedObject as? String, let owner else { return }
                withExtendedLifetime(owner) {
                    owner.simulateEvent(.menu(id))
                }
            }
        }

        @objc func onButtonClick(_ sender: Any?) {
            withExtendedLifetime(self) {
                guard !showingMenu, let owner else { return }
                withExtendedLifetime(owner) {
                    let event = NSApp.currentEvent
                    let isRight = event?.type == .rightMouseUp || event?.type == .rightMouseDown
                    let ctrl = event?.modifierFlags.contains(.control) ?? false
                    let action = MacOSTrayLogic.classifyClick(isRight: isRight, control: ctrl)
                    switch action {
                    case .activate:
                        owner.refreshMacOSRect()
                        owner.simulateEvent(.activate(token: nil))
                    case .showMenu:
                        let items = owner.spec.menu
                        if !items.isEmpty, let statusItem = owner.statusItem, let button = statusItem.button {
                            let menu = owner.buildMacOSMenu(items: items, target: self)
                            if let old = lastMenu { Self.clearTargets(in: old) }
                            lastMenu = menu
                            showingMenu = true
                            defer {
                                statusItem.menu = nil
                                showingMenu = false
                            }
                            statusItem.menu = menu
                            button.performClick(nil)
                        }
                    }
                    if owner.isHighlighted {
                        DispatchQueue.main.async { [weak owner] in
                            owner?.reapplyMacOSHighlight()
                        }
                    }
                }
            }
        }

        static func clearTargets(in menu: NSMenu) {
            for item in menu.items {
                item.target = nil
                item.action = nil
                if let sub = item.submenu {
                    clearTargets(in: sub)
                }
            }
        }
    }

    @MainActor private var statusItem: NSStatusItem?
    @MainActor private var trayTarget: TrayTarget?
    #endif

    public init(spec: TraySpec, onEvent: (@Sendable (TrayEvent) -> Void)? = nil) {
        self.currentSpec = spec
        self.handler = onEvent
    }

    public func update(_ newSpec: TraySpec) {
        updateSpec { $0 = newSpec }
    }

    public func setMenu(_ menu: [TrayItem]) {
        updateSpec { $0.menu = menu }
    }

    public func setTooltip(_ tooltip: String) {
        updateSpec { $0.tooltip = tooltip }
    }

    /// Updates the tray button title live (`Tray::set_title`, `#1959`).
    public func setTitle(_ title: String) {
        updateSpec { $0.title = title }
    }

    /// Updates the tray icon RGBA bitmap live after validation (`Tray::set_icon`, `#1959`).
    public func setIcon(_ icon: TrayIcon) throws {
        _ = try icon.validated()
        updateSpec { $0.icon = icon }
    }

    /// Updates the platform icon name live (`Tray::set_icon_name`, `#1959`).
    public func setIconName(_ name: String) {
        updateSpec { $0.iconName = name }
    }

    /// Holds or releases the macOS status item button highlight (`Tray::set_highlighted`, `#2433`, `#2592`).
    public func setHighlighted(_ highlighted: Bool) {
        lock.withLock { highlightedFlag = highlighted }
        #if os(macOS)
        let apply: @MainActor () -> Void = { [weak self] in
            guard let self, let btn = self.statusItem?.button else { return }
            btn.highlight(self.isHighlighted)
            DispatchQueue.main.async { [weak self] in
                self?.reapplyMacOSHighlight()
            }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { apply() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { apply() }
            }
        }
        #endif
    }

    /// Returns the tray item's physical top-left screen rect `[x, y, width, height]` when known (`Tray::rect`, `#1959`).
    public func rect() -> [Int32]? {
        #if os(macOS)
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                refreshMacOSRect()
                return lock.withLock { cachedRect }
            }
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.refreshMacOSRect() }
        }
        #endif
        return lock.withLock { cachedRect }
    }

    /// Test seam to set a deterministic rect in headless tests.
    internal func setCachedRectForTesting(_ rect: [Int32]?) {
        lock.withLock { cachedRect = rect }
    }

    private func updateSpec(_ change: (inout TraySpec) -> Void) {
        lock.lock()
        var newSpec = currentSpec
        change(&newSpec)
        #if os(Windows) || os(Linux)
        do { try desktopTray?.update(newSpec) }
        catch {
            lock.unlock()
            return
        }
        #endif
        currentSpec = newSpec
        #if os(macOS)
        let wasVisible = visible
        #endif
        lock.unlock()
        #if os(macOS)
        if wasVisible {
            Task { @MainActor in
                self.syncStatusItem()
            }
        }
        #endif
    }

    public func showHeadless() {
        lock.lock()
        visible = true
        lock.unlock()
    }

    public func simulateEvent(_ event: TrayEvent) {
        handler?(event)
    }

    #if os(Windows) || os(Linux)
    @discardableResult
    public func showNative() -> Result<Void, TrayError> {
        lock.lock()
        defer { lock.unlock() }
        if desktopTray == nil {
            do {
                desktopTray = try DesktopTray(currentSpec) { [weak self] event in
                    self?.simulateEvent(event)
                }
            } catch let error as TrayError {
                return .failure(error)
            } catch {
                return .failure(.backend(String(describing: error)))
            }
        }
        visible = true
        return .success(())
    }

    public func removeNative() {
        lock.lock()
        let old = desktopTray
        desktopTray = nil
        visible = false
        lock.unlock()
        // Closing joins the event thread, which can call back into this controller.
        withExtendedLifetime(old) {}
    }
    #endif

    #if os(macOS)
    @discardableResult
    @MainActor
    public func showNative() -> Result<Void, TrayError> {
        if let icon = spec.icon {
            do { _ = try icon.validated() }
            catch let err as TrayError { return .failure(err) }
            catch { return .failure(.backend(error.localizedDescription)) }
        }
        lock.lock()
        visible = true
        lock.unlock()
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.imageScaling = .scaleProportionallyDown
                let barFontSize = NSFont.menuBarFont(ofSize: 0).pointSize
                button.font = NSFont.monospacedDigitSystemFont(ofSize: barFontSize, weight: .regular)
                _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            statusItem = item
            Self.liveMacOSTrays[ObjectIdentifier(self)] = WeakTrayRef(self)
        }
        syncStatusItem()
        return .success(())
    }

    @MainActor
    public func removeNative() {
        lock.lock()
        visible = false
        lock.unlock()
        Self.liveMacOSTrays.removeValue(forKey: ObjectIdentifier(self))
        if let target = trayTarget, let oldMenu = target.lastMenu {
            TrayTarget.clearTargets(in: oldMenu)
            target.lastMenu = nil
        }
        if let item = statusItem {
            item.button?.target = nil
            item.button?.action = nil
            item.menu = nil
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @MainActor
    private func reapplyMacOSHighlight() {
        guard isVisible, isHighlighted, let btn = statusItem?.button else { return }
        btn.highlight(true)
    }

    @MainActor
    private func refreshMacOSRect() {
        guard let button = statusItem?.button,
              let window = button.window,
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            return
        }
        let inWindow = button.convert(button.bounds, to: nil)
        let screenRect = window.convertToScreen(inWindow)
        let computed = MacOSTrayLogic.screenRectToPhysical(
            x: Double(screenRect.origin.x),
            y: Double(screenRect.origin.y),
            width: Double(screenRect.size.width),
            height: Double(screenRect.size.height),
            primaryHeight: Double(primaryHeight),
            scale: Double(window.backingScaleFactor)
        )
        lock.withLock { cachedRect = computed }
    }

    @MainActor
    private func buildMacOSMenu(items: [TrayItem], target: TrayTarget) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        RuneDefaultMacMenus.setLayoutDirection(menu)
        for entry in items {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .action(let id, let label, let enabled):
                let mi = NSMenuItem(title: label, action: #selector(TrayTarget.onMenuItem(_:)), keyEquivalent: "")
                mi.target = target
                mi.representedObject = id
                mi.isEnabled = enabled
                menu.addItem(mi)
            case .check(let id, let label, let checked, let enabled):
                let mi = NSMenuItem(title: label, action: #selector(TrayTarget.onMenuItem(_:)), keyEquivalent: "")
                mi.target = target
                mi.representedObject = id
                mi.isEnabled = enabled
                mi.state = checked ? .on : .off
                menu.addItem(mi)
            }
        }
        return menu
    }

    @MainActor
    private static func makeMacOSImage(from icon: TrayIcon, thickness: Double, description: String) -> NSImage? {
        guard icon.isValid,
              let (ptW, ptH) = MacOSTrayLogic.iconPointSize(width: icon.width, height: icon.height, thickness: thickness) else {
            return nil
        }
        let w = Int(icon.width)
        let h = Int(icon.height)
        let premul = MacOSTrayLogic.premultiplyRGBA(Array(icon.rgba))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: [],
            bytesPerRow: w * 4,
            bitsPerPixel: 32
        ), let dst = rep.bitmapData else {
            return nil
        }
        let stride = rep.bytesPerRow
        let srcRow = w * 4
        premul.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for y in 0..<h {
                memcpy(dst.advanced(by: y * stride), base.advanced(by: y * srcRow), srcRow)
            }
        }
        let tagged = rep.retagging(with: .sRGB) ?? rep
        let ptSize = NSSize(width: ptW, height: ptH)
        tagged.size = ptSize
        let image = NSImage(size: ptSize)
        image.addRepresentation(tagged)
        image.isTemplate = icon.isTemplate
        if !description.isEmpty {
            image.accessibilityDescription = description
        }
        return image
    }

    @MainActor
    private func syncStatusItem() {
        guard let item = statusItem, let button = item.button else { return }
        if trayTarget == nil {
            trayTarget = TrayTarget(owner: self)
        }
        let current = spec
        let thickness = Double(NSStatusBar.system.thickness)
        let validThickness = (thickness.isFinite && thickness > 0) ? thickness : 22.0
        let a11yDesc = current.title.isEmpty ? current.tooltip : current.title

        if let icon = current.icon,
           let img = Self.makeMacOSImage(from: icon, thickness: validThickness, description: a11yDesc) {
            button.image = img
        } else if !current.iconName.isEmpty {
            let img = NSImage(systemSymbolName: current.iconName, accessibilityDescription: a11yDesc)
            img?.isTemplate = current.icon?.isTemplate ?? true
            button.image = img
        }

        if current.title.isEmpty {
            button.title = ""
            button.imagePosition = .imageOnly
        } else {
            button.imagePosition = .imageLeading
            button.title = current.title
        }
        button.toolTip = current.tooltip.isEmpty ? nil : current.tooltip
        button.target = trayTarget
        button.action = #selector(TrayTarget.onButtonClick(_:))
        item.menu = nil
        reapplyMacOSHighlight()
        refreshMacOSRect()
    }
    #elseif !os(Windows) && !os(Linux)
    @discardableResult
    public func showNative() -> Result<Void, TrayError> { .failure(.unsupported) }

    public func removeNative() {
        lock.lock()
        visible = false
        lock.unlock()
    }
    #endif
}

// MARK: - 7. System Material & Native Surface

public enum SystemMaterial: String, Sendable, Equatable, Hashable {
    case glass
    case popover
    case hudWindow
    case sidebar
    case underWindowBackground
    case menu
}

public enum MaterialBlendingMode: String, Sendable, Equatable, Hashable {
    case behindWindow
    case withinWindow
}

public struct MaterialDraw: Sendable, Equatable {
    public var id: UInt64
    public var material: SystemMaterial
    public var blending: MaterialBlendingMode
    public var rect: MotionRect
    public var radius: Float
    public var continuous: Bool
    public var opacity: Float
    public var params: MaterialParams

    public init(
        id: UInt64,
        material: SystemMaterial,
        blending: MaterialBlendingMode = .behindWindow,
        rect: MotionRect,
        radius: Float = 0,
        continuous: Bool = true,
        opacity: Float = 1.0,
        params: MaterialParams = .default
    ) {
        self.id = id
        self.material = material
        self.blending = blending
        self.rect = rect
        self.radius = radius
        self.continuous = continuous
        self.opacity = opacity
        self.params = params
    }

    /// Converts physical-pixel `rect` and `radius` to logical points for AppKit hosting.
    public func points(scale: Float) -> MaterialDraw {
        let s = max(scale, 1e-3)
        return MaterialDraw(
            id: id,
            material: material,
            blending: blending,
            rect: MotionRect(
                left: rect.left / s,
                top: rect.top / s,
                right: rect.right / s,
                bottom: rect.bottom / s
            ),
            radius: radius / s,
            continuous: continuous,
            opacity: opacity,
            params: params
        )
    }

    #if os(macOS)
    public var nsMaterial: NSVisualEffectView.Material {
        switch material {
        case .glass, .popover: return .popover
        case .hudWindow: return .hudWindow
        case .sidebar: return .sidebar
        case .underWindowBackground: return .underWindowBackground
        case .menu: return .menu
        }
    }

    public var nsBlendingMode: NSVisualEffectView.BlendingMode {
        switch blending {
        case .behindWindow: return .behindWindow
        case .withinWindow: return .withinWindow
        }
    }
    #endif
}

// MARK: - 8. Multi-Window Manager

public struct WindowSpec: Sendable, Equatable {
    public var id: String
    public var title: String
    public var size: Vec2
    public var minSize: Vec2?
    public var resizable: Bool
    public var material: SystemMaterial?

    public init(
        id: String,
        title: String,
        size: Vec2 = Vec2(800, 600),
        minSize: Vec2? = nil,
        resizable: Bool = true,
        material: SystemMaterial? = nil
    ) {
        self.id = id
        self.title = title
        self.size = size
        self.minSize = minSize
        self.resizable = resizable
        self.material = material
    }
}

public struct ManagedWindowState: Sendable, Equatable {
    public var spec: WindowSpec
    public var isOpen: Bool
    public var isFocused: Bool
    public var isMinimized: Bool
    public var taskbar: TaskbarState

    public init(spec: WindowSpec, isOpen: Bool = true, isFocused: Bool = false, isMinimized: Bool = false, taskbar: TaskbarState = TaskbarState()) {
        self.spec = spec
        self.isOpen = isOpen
        self.isFocused = isFocused
        self.isMinimized = isMinimized
        self.taskbar = taskbar
    }
}

public final class WindowManager: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [String: ManagedWindowState] = [:]
    private var order: [String] = []

    public init() {}

    @discardableResult
    public func open(_ spec: WindowSpec, focused: Bool = true) -> ManagedWindowState {
        lock.lock()
        defer { lock.unlock() }
        if focused {
            for key in windows.keys {
                windows[key]?.isFocused = false
            }
        }
        let st = ManagedWindowState(spec: spec, isOpen: true, isFocused: focused)
        windows[spec.id] = st
        if !order.contains(spec.id) {
            order.append(spec.id)
        }
        return st
    }

    public func close(id: String) {
        lock.lock()
        defer { lock.unlock() }
        windows[id]?.isOpen = false
        windows[id]?.isFocused = false
        if let nextId = order.last(where: { $0 != id && (windows[$0]?.isOpen ?? false) }) {
            windows[nextId]?.isFocused = true
        }
    }

    public func focus(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard windows[id]?.isOpen == true else { return }
        for key in windows.keys {
            windows[key]?.isFocused = (key == id)
        }
    }

    public func setTitle(_ title: String, for id: String) {
        lock.lock()
        windows[id]?.spec.title = title
        lock.unlock()
    }

    public func setTaskbar(_ taskbar: TaskbarState, for id: String) {
        lock.lock()
        windows[id]?.taskbar = taskbar
        lock.unlock()
    }

    public func state(for id: String) -> ManagedWindowState? {
        lock.lock()
        defer { lock.unlock() }
        return windows[id]
    }

    public func openWindows() -> [ManagedWindowState] {
        lock.lock()
        defer { lock.unlock() }
        return order.compactMap { id in
            guard let st = windows[id], st.isOpen else { return nil }
            return st
        }
    }

    public var focusedWindowId: String? {
        lock.lock()
        defer { lock.unlock() }
        return windows.values.first(where: { $0.isOpen && $0.isFocused })?.spec.id
    }
}

// MARK: - 9. AppDirs, Prefs, Quit Machine, Task, Taskbar, JumpList

public struct AppDirs: Sendable, Equatable {
    public static let rootEnv = "RUNE_DIRS_ROOT"
    public static let prefsDirEnv = "RUNE_PREFS_DIR"

    public let id: String
    public let home: URL?
    public let config: URL
    public let data: URL
    public let cache: URL
    public let state: URL
    public let logs: URL
    public let downloads: URL
    public let isRooted: Bool

    public init(
        id: String,
        home: URL?,
        config: URL,
        data: URL,
        cache: URL,
        state: URL,
        logs: URL,
        downloads: URL,
        isRooted: Bool = false
    ) {
        self.id = id
        self.home = home
        self.config = config
        self.data = data
        self.cache = cache
        self.state = state
        self.logs = logs
        self.downloads = downloads
        self.isRooted = isRooted
    }

    /// Sanitizes an app id into a safe single directory component (`rune::prefs::sanitize`).
    public static func sanitize(_ appId: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let mapped = appId
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .unicodeScalars
            .map { invalid.contains($0) ? "_" : String($0) }
            .joined()
        var end = mapped.endIndex
        while end > mapped.startIndex {
            let prev = mapped.index(before: end)
            let ch = mapped[prev]
            if ch.isWhitespace || ch == "." {
                end = prev
            } else {
                break
            }
        }
        let cleaned = String(mapped[..<end])
        return cleaned.isEmpty ? "app" : cleaned
    }

    public static var defaultHomeURL: URL {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
        #else
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        #endif
    }

    /// Resolves the user's home folder from the process environment (`rune::dirs::home`).
    public static func home() -> URL? {
        homeFrom { ProcessInfo.processInfo.environment[$0] }
    }

    /// Resolves the user's home folder via `lookup` (`rune::dirs::home_from`).
    public static func homeFrom(_ lookup: (String) -> String?) -> URL? {
        func nonEmpty(_ k: String) -> String? {
            guard let v = lookup(k), !v.isEmpty else { return nil }
            return v
        }
        #if os(Windows)
        if let profile = nonEmpty("USERPROFILE") {
            return URL(fileURLWithPath: profile, isDirectory: true)
        }
        if let drive = nonEmpty("HOMEDRIVE"), let path = nonEmpty("HOMEPATH") {
            return URL(fileURLWithPath: drive + path, isDirectory: true)
        }
        return nil
        #else
        return nonEmpty("HOME").map { URL(fileURLWithPath: $0, isDirectory: true) }
        #endif
    }

    /// Resolves standard directories via `lookup`, returning `nil` if no home folder is available (`AppDirs::from_env`).
    public static func fromEnv(appId: String, lookup: (String) -> String?) -> AppDirs? {
        func nonEmpty(_ k: String) -> String? {
            guard let v = lookup(k), !v.isEmpty else { return nil }
            return v
        }
        let homeURL = nonEmpty("HOME").map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let root = nonEmpty(rootEnv) {
            return rooted(at: URL(fileURLWithPath: root, isDirectory: true), appId: appId, home: homeURL)
        }
        guard let homeURL else { return nil }
        return resolveWithHome(appId: appId, homeURL: homeURL, lookup: nonEmpty, isRooted: false)
    }

    /// An absolute `XDG_CONFIG_HOME` from `lookup`, ignoring empty or relative values as the XDG spec requires (`rune_core::dirs::xdg_config_home`).
    public static func xdgConfigHome(lookup: (String) -> String?) -> URL? {
        guard let raw = lookup("XDG_CONFIG_HOME"), !raw.isEmpty, raw.hasPrefix("/") else {
            return nil
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    /// Resolves the `config` base directory (`crate::dirs::config_base`), honoring `RUNE_DIRS_ROOT` even without `HOME`,
    /// and falling back to an absolute `XDG_CONFIG_HOME` on Linux/BSD when `HOME` is unset.
    internal static func configBase(lookup: (String) -> String?) -> URL? {
        if let dir = fromEnv(appId: "app", lookup: lookup)?.config.deletingLastPathComponent() {
            return dir
        }
        #if !os(macOS) && !os(iOS) && !os(Windows) && !os(WASI)
        return xdgConfigHome(lookup: lookup)
        #else
        return nil
        #endif
    }

    public static func resolve(appId: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> AppDirs {
        if let resolved = fromEnv(appId: appId, lookup: { environment[$0] }) {
            return resolved
        }
        return resolveWithHome(appId: appId, homeURL: defaultHomeURL, lookup: {
            guard let v = environment[$0], !v.isEmpty else { return nil }
            return v
        }, isRooted: false)
    }

    private static func resolveWithHome(
        appId: String,
        homeURL: URL,
        lookup: (String) -> String?,
        isRooted: Bool
    ) -> AppDirs {
        let cleanId = sanitize(appId)
        #if os(macOS) || os(iOS)
        let appSupport = homeURL.appendingPathComponent("Library/Application Support/\(cleanId)", isDirectory: true)
        let caches = homeURL.appendingPathComponent("Library/Caches/\(cleanId)", isDirectory: true)
        let logsDir = homeURL.appendingPathComponent("Library/Logs/\(cleanId)", isDirectory: true)
        let downloadsDir = homeURL.appendingPathComponent("Downloads", isDirectory: true)
        return AppDirs(
            id: cleanId,
            home: homeURL,
            config: appSupport,
            data: appSupport,
            cache: caches,
            state: appSupport,
            logs: logsDir,
            downloads: downloadsDir,
            isRooted: isRooted
        )
        #else
        func absXdg(_ key: String, _ fallbackRel: String) -> URL {
            if let v = lookup(key), v.hasPrefix("/") {
                return URL(fileURLWithPath: v, isDirectory: true)
            }
            return homeURL.appendingPathComponent(fallbackRel, isDirectory: true)
        }
        let xdgConfig = absXdg("XDG_CONFIG_HOME", ".config")
        let xdgData = absXdg("XDG_DATA_HOME", ".local/share")
        let xdgCache = absXdg("XDG_CACHE_HOME", ".cache")
        let xdgState = absXdg("XDG_STATE_HOME", ".local/state")
        let xdgDownload = absXdg("XDG_DOWNLOAD_DIR", "Downloads")
        return AppDirs(
            id: cleanId,
            home: homeURL,
            config: xdgConfig.appendingPathComponent(cleanId, isDirectory: true),
            data: xdgData.appendingPathComponent(cleanId, isDirectory: true),
            cache: xdgCache.appendingPathComponent(cleanId, isDirectory: true),
            state: xdgState.appendingPathComponent(cleanId, isDirectory: true),
            logs: xdgState.appendingPathComponent("\(cleanId)/logs", isDirectory: true),
            downloads: xdgDownload,
            isRooted: isRooted
        )
        #endif
    }

    public static func rooted(at root: URL, appId: String, home: URL? = nil) -> AppDirs {
        let cleanId = sanitize(appId)
        return AppDirs(
            id: cleanId,
            home: home,
            config: root.appendingPathComponent("config/\(cleanId)", isDirectory: true),
            data: root.appendingPathComponent("data/\(cleanId)", isDirectory: true),
            cache: root.appendingPathComponent("cache/\(cleanId)", isDirectory: true),
            state: root.appendingPathComponent("state/\(cleanId)", isDirectory: true),
            logs: root.appendingPathComponent("logs/\(cleanId)", isDirectory: true),
            downloads: root.appendingPathComponent("downloads", isDirectory: true),
            isRooted: true
        )
    }

    public func sibling(_ appId: String) -> AppDirs {
        let cleanId = Self.sanitize(appId)
        #if os(macOS) || os(iOS) || os(Windows)
        let siblingLogs = logs.deletingLastPathComponent().appendingPathComponent(cleanId, isDirectory: true)
        #else
        let siblingLogs: URL = isRooted
            ? logs.deletingLastPathComponent().appendingPathComponent(cleanId, isDirectory: true)
            : logs.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("\(cleanId)/logs", isDirectory: true)
        #endif
        return AppDirs(
            id: cleanId,
            home: home,
            config: config.deletingLastPathComponent().appendingPathComponent(cleanId, isDirectory: true),
            data: data.deletingLastPathComponent().appendingPathComponent(cleanId, isDirectory: true),
            cache: cache.deletingLastPathComponent().appendingPathComponent(cleanId, isDirectory: true),
            state: state.deletingLastPathComponent().appendingPathComponent(cleanId, isDirectory: true),
            logs: siblingLogs,
            downloads: downloads,
            isRooted: isRooted
        )
    }
}

public enum PrefsError: Error, Sendable {
    case serialize(String)
    case io(String)
}

/// Atomic JSON-backed key-value preferences store (`rune::prefs::Prefs`).
public final class Prefs: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    public let path: URL?
    private let keyedStore: KeyedStringStore?

    public var isPersistent: Bool { path != nil || keyedStore != nil }

    /// Key used by `StringStore`-backed `Prefs` (`rune.prefs.<sanitized app id>`).
    public static func storeKey(forAppId appId: String) -> String {
        "rune.prefs.\(AppDirs.sanitize(appId))"
    }

    /// Resolves the root preferences directory via `lookup` (`prefs::config_dir`), returning `nil` if unconfigured.
    public static func configDir(lookup: (String) -> String?) -> URL? {
        if let custom = lookup(AppDirs.prefsDirEnv), !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return AppDirs.configBase(lookup: lookup)
    }

    public static func open(appId: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Prefs {
        #if os(WASI)
        if let storage = LocalStorage.available() {
            return inStore(storage, appId: appId)
        }
        #endif
        guard let dir = configDir(lookup: { environment[$0] }) else {
            return memory()
        }
        return at(dir.appendingPathComponent("\(AppDirs.sanitize(appId))/prefs.json"))
    }

    /// Creates a `Prefs` backed by a `StringStore` under `rune.prefs.<appId>` (`rune_core::prefs::Prefs::in_store`).
    public static func inStore(_ store: any StringStore, appId: String) -> Prefs {
        let keyed = KeyedStringStore(store: store, appId: appId)
        let prefs = Prefs(path: nil, keyedStore: keyed)
        prefs.values = keyed.load()
        return prefs
    }

    public static func at(_ url: URL) -> Prefs {
        let prefs = Prefs(path: url, keyedStore: nil)
        prefs.loadFromDisk()
        return prefs
    }

    public static func memory() -> Prefs {
        Prefs(path: nil, keyedStore: nil)
    }

    private init(path: URL?, keyedStore: KeyedStringStore?) {
        self.path = path
        self.keyedStore = keyedStore
    }

    private func loadFromDisk() {
        guard let path, FileManager.default.fileExists(atPath: path.path) else { return }
        guard let raw = try? Data(contentsOf: path),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            let bad = path.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: path, to: bad)
            return
        }
        for (k, v) in obj {
            if let encoded = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed]) {
                values[k] = encoded
            }
        }
    }

    public func get<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        lock.lock()
        let data = values[key]
        lock.unlock()
        guard let data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public func set<T: Encodable>(_ key: String, value: T) throws {
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(value)
        } catch {
            throw PrefsError.serialize(error.localizedDescription)
        }
        lock.lock()
        values[key] = encoded
        let snapshot = values
        lock.unlock()
        try persist(snapshot)
    }

    public func remove(_ key: String) throws {
        lock.lock()
        guard values.removeValue(forKey: key) != nil else {
            lock.unlock()
            return
        }
        let snapshot = values
        lock.unlock()
        try persist(snapshot)
    }

    public func contains(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return values[key] != nil
    }

    public var keys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return values.keys.sorted()
    }

    /// Windows retry schedule for transient atomic-replace conflicts (`crates/rune-core/src/prefs.rs`, `#1284`):
    /// yield + 1, 2, 4, 8, 16 ms (6 retries / 7 attempts, at most 31 ms sleep).
    internal static let windowsReplaceDelaysMs: [UInt32] = [0, 1, 2, 4, 8, 16]

    /// Win32 error codes treated as transient sharing conflicts during `prefs.json` replacement.
    /// `5` = `ERROR_ACCESS_DENIED`, `32` = `ERROR_SHARING_VIOLATION`, `13` = `EACCES` (permission denied).
    internal static func isTransientWindowsReplaceError(_ code: UInt32) -> Bool {
        code == 5 || code == 32 || code == 13
    }

    /// Runs an atomic-replace closure with the bounded Windows retry schedule, retrying only on
    /// transient `ERROR_ACCESS_DENIED` / `ERROR_SHARING_VIOLATION` / permission-denied errors.
    /// Returns `0` on success or the final failing error code.
    internal static func renameReplaceWithRetry(
        delaysMs: [UInt32] = windowsReplaceDelaysMs,
        sleep: (UInt32) -> Void,
        attempt: () -> UInt32
    ) -> UInt32 {
        for delay in delaysMs {
            let code = attempt()
            if code == 0 { return 0 }
            if !isTransientWindowsReplaceError(code) { return code }
            sleep(delay)
        }
        return attempt()
    }

    private static func renameReplace(from tmp: URL, to path: URL) throws {
        #if os(Windows)
        // On Windows, renaming over an existing file fails transiently with ERROR_ACCESS_DENIED
        // while a concurrent rename's replaced target is delete-pending or another reader holds
        // the file, and with ERROR_SHARING_VIOLATION when another handle lacks delete sharing.
        // Retry a bounded number of times (7 attempts, <= 31 ms sleep) on those two errors only (#1284).
        let code = renameReplaceWithRetry(sleep: { runeWindowsYieldOrSleep(ms: $0) }) {
            runeWindowsReplaceFile(from: tmp, to: path)
        }
        if code != 0 {
            throw NSError(domain: "RuneWin32Error", code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: "MoveFileExW failed with Windows error \(code)",
            ])
        }
        #else
        if rename(tmp.path, path.path) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        #endif
    }

    private func persist(_ snapshot: [String: Data]) throws {
        if let keyedStore {
            try keyedStore.save(snapshot)
            return
        }
        #if os(WASI)
        guard path == nil else { throw PrefsError.io("prefs files are unsupported on web") }
        #else
        guard let path else { return }
        let dir = path.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var dict: [String: Any] = [:]
            for (k, d) in snapshot {
                dict[k] = try JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
            }
            let out = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
            let tmp = dir.appendingPathComponent(".prefs.\(UUID().uuidString).tmp")
            do {
                try out.write(to: tmp, options: .runeOutput)
                try Self.renameReplace(from: tmp, to: path)
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
        } catch {
            throw PrefsError.io(error.localizedDescription)
        }
        #endif
    }
}

public enum QuitHooks: Sendable, Equatable {
    case owed
    case ran
}

public enum QuitAfter: Sendable, Equatable {
    case exit
    case relaunch
}

public enum QuitState: Sendable, Equatable {
    case running
    case quitting(hooks: QuitHooks, after: QuitAfter)
    case closed
    case done
}

public enum QuitEvent: Sendable, Equatable {
    case start(ending: Bool, after: QuitAfter)
    case hooksRan
    case windowsClosed
    case cancel
    case exited
}

public enum QuitEffect: Sendable, Equatable {
    case runHooks
    case closeAndExit
    case relaunch
}

public enum QuitMachine {
    public static func step(_ state: QuitState, event: QuitEvent) -> (QuitState, [QuitEffect]) {
        switch (state, event) {
        case (.done, _):
            return (.done, [])
        case (.quitting(_, .relaunch), .exited):
            return (.done, [.relaunch])
        case (_, .exited):
            return (.done, [])
        case (.closed, _):
            return (.closed, [])
        case (.running, .start(let ending, let after)):
            var effects: [QuitEffect] = [.runHooks]
            if ending { effects.append(.closeAndExit) }
            return (.quitting(hooks: .owed, after: after), effects)
        case (.quitting(let hooks, let currentAfter), .start(let ending, let nextAfter)):
            let mergedAfter: QuitAfter = (currentAfter == .relaunch || nextAfter == .relaunch) ? .relaunch : .exit
            var effects: [QuitEffect] = []
            if hooks == .owed { effects.append(.runHooks) }
            if ending { effects.append(.closeAndExit) }
            return (.quitting(hooks: hooks, after: mergedAfter), effects)
        case (.quitting(_, let after), .hooksRan):
            return (.quitting(hooks: .ran, after: after), [])
        case (.quitting, .windowsClosed):
            return (.closed, [])
        case (.quitting, .cancel):
            return (.running, [])
        case (.running, _):
            return (.running, [])
        }
    }
}

/// Per-thread idle-tidy schedule (`task::Tidy`, upstream `#1114`): explicit two-state machine so a
/// thread never arms a timer before work or without a hook, and never purges after every close burst.
public struct RuneTaskTidy: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Waiting with no tidy timer; `last` is when this thread last ran the hook.
        case parked(last: Double?)
        /// Work ran while a hook was set; run the hook once nothing arrives before `due`.
        case armed(last: Double?, due: Double)
    }

    public var state: State

    public init() {
        self.state = .parked(last: nil)
    }

    public mutating func onWork(
        now: Double,
        hasHook: Bool = RuneTask.hasIdleHook,
        idleDelay: Double = RuneTask.idleTimeout,
        minGap: Double = RuneTask.idleMinGap
    ) {
        let last: Double?
        switch state {
        case .parked(let l), .armed(let l, _):
            last = l
        }
        guard hasHook else {
            state = .parked(last: last)
            return
        }
        let due = last.map { max($0 + minGap, now + idleDelay) } ?? (now + idleDelay)
        state = .armed(last: last, due: due)
    }

    public func waitSeconds(now: Double) -> Double? {
        switch state {
        case .parked:
            return nil
        case .armed(_, let due):
            return max(0.0, due - now)
        }
    }

    @discardableResult
    public mutating func takeDue(now: Double) -> Bool {
        if case .armed(_, let due) = state, now >= due {
            state = .parked(last: now)
            return true
        }
        return false
    }
}

public enum RuneTask {
    /// How long a thread waits with nothing to do before tidying up (`task::IDLE`, `#1114`).
    public static let idleTimeout: Double = 10.0

    /// Minimum gap between two idle tidies on one thread (`task::IDLE_MIN_GAP`, `#1114`).
    public static let idleMinGap: Double = 180.0

    private static let idleLock = NSLock()
    nonisolated(unsafe) private static var idleHook: (@Sendable () -> Void)?

    /// Sets what an idle task/service thread runs once per idle spell (`task::on_idle`, `#1114`).
    /// The first call wins.
    public static func onIdle(_ tidy: @escaping @Sendable () -> Void) {
        idleLock.withLock {
            if idleHook == nil {
                idleHook = tidy
            }
        }
    }

    /// Runs the registered idle hook on the calling thread (`task::idle`, `#1114`).
    public static func idle() {
        let hook = idleLock.withLock { idleHook }
        hook?()
    }

    public static var hasIdleHook: Bool {
        idleLock.withLock { idleHook != nil }
    }

    /// Test-only reset for `RuneTask.onIdle`.
    internal static func resetIdleHookForTesting() {
        idleLock.withLock { idleHook = nil }
    }

    @discardableResult
    public static func spawn(name: String, work: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            work()
        }
    }

    @discardableResult
    public static func spawnAfter(name: String, delaySeconds: Double, work: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            if !Task.isCancelled {
                work()
            }
        }
    }

    private final class IdleWatcher: @unchecked Sendable {
        private let lock = NSLock()
        private var tidy = RuneTaskTidy()
        private var generation: UInt64 = 0
        private var timerTask: Task<Void, Never>?

        func didWork() {
            let now = Double(RuneExecutionContext.uptimeNanoseconds) / 1_000_000_000.0
            let scheduled: (UInt64, Double)? = lock.withLock {
                generation &+= 1
                timerTask?.cancel()
                timerTask = nil
                tidy.onWork(now: now)
                guard let wait = tidy.waitSeconds(now: now) else { return nil }
                return (generation, wait)
            }
            guard let (gen, wait) = scheduled else { return }
            let task = Task.detached(priority: .utility) { [weak self] in
                if wait > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
                guard !Task.isCancelled, let self else { return }
                let shouldFire = self.lock.withLock { () -> Bool in
                    guard self.generation == gen else { return false }
                    let firedAt = Double(RuneExecutionContext.uptimeNanoseconds) / 1_000_000_000.0
                    return self.tidy.takeDue(now: firedAt)
                }
                if shouldFire { RuneTask.idle() }
            }
            lock.withLock {
                if generation == gen { timerTask = task } else { task.cancel() }
            }
        }

        func stop() {
            let old = lock.withLock { () -> Task<Void, Never>? in
                generation &+= 1
                let t = timerTask
                timerTask = nil
                return t
            }
            old?.cancel()
        }
    }

    /// Consumes messages from `stream` in order until `each` returns `false` or the stream finishes (`task::serve`).
    @discardableResult
    public static func serve<T: Sendable>(
        name: String,
        stream: AsyncStream<T>,
        each: @escaping @Sendable (T) -> Bool
    ) -> Task<Void, Never> {
        return Task.detached(priority: .userInitiated) {
            let watcher = IdleWatcher()
            defer { watcher.stop() }
            for await msg in stream {
                if Task.isCancelled || !each(msg) {
                    break
                }
                watcher.didWork()
            }
        }
    }

    /// Suspends the current task for `seconds` (`task::sleep`).
    public static func sleep(seconds: Double) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

public enum TaskbarProgress: String, Sendable, Equatable {
    case none
    case busy
    case paused
    case error
}

public typealias Taskbar = TaskbarState

public struct TaskbarState: Sendable, Equatable {
    public var progress: TaskbarProgress
    public var badgeCount: UInt32
    public var badgeDescription: String

    public init(progress: TaskbarProgress = .none, badgeCount: UInt32 = 0, badgeDescription: String = "") {
        self.progress = progress
        self.badgeCount = badgeCount
        self.badgeDescription = badgeCount == 0 ? "" : badgeDescription
    }

    /// Returns a copy with `progress` set (`Taskbar::progress`).
    public func progress(_ progress: TaskbarProgress) -> TaskbarState {
        var copy = self
        copy.progress = progress
        return copy
    }

    /// Returns a copy with `count` and screen-reader `description` (`Taskbar::badge`); clears `badgeDescription` when `count == 0`.
    public func badge(_ count: UInt32, _ description: String = "") -> TaskbarState {
        var copy = self
        copy.badgeCount = count
        copy.badgeDescription = count == 0 ? "" : description
        return copy
    }

    /// Badge count (`Taskbar::count`).
    public var count: UInt32 { badgeCount }

    /// Shown progress bar state (`Taskbar::shown_progress`).
    public var shownProgress: TaskbarProgress { progress }

    #if os(macOS)
    @MainActor
    public static func applyDockBadge(totalCount: UInt32) {
        if totalCount == 0 {
            NSApp.dockTile.badgeLabel = nil
        } else if totalCount > 9 {
            NSApp.dockTile.badgeLabel = "9+"
        } else {
            NSApp.dockTile.badgeLabel = "\(totalCount)"
        }
    }
    #endif
}

public struct JumpItem: Sendable, Equatable, Hashable {
    public var title: String
    public var argument: String
    public var description: String

    public init(title: String, argument: String, description: String = "") {
        self.title = title
        self.argument = argument
        self.description = description
    }
}

public struct JumpList: Sendable, Equatable, Hashable {
    public var tasks: [JumpItem] = []
    public var categories: [(name: String, items: [JumpItem])] = []
    public var lead: String? = nil

    public init() {}

    public func task(_ item: JumpItem) -> JumpList {
        var copy = self
        copy.tasks.append(item)
        return copy
    }

    public func category(_ name: String, items: [JumpItem]) -> JumpList {
        guard !items.isEmpty else { return self }
        var copy = self
        copy.categories.append((name, items))
        return copy
    }

    public func lead(_ argument: String) -> JumpList {
        var copy = self
        copy.lead = argument
        return copy
    }

    public static func == (lhs: JumpList, rhs: JumpList) -> Bool {
        lhs.tasks == rhs.tasks &&
        lhs.lead == rhs.lead &&
        lhs.categories.count == rhs.categories.count &&
        zip(lhs.categories, rhs.categories).allSatisfy { $0.name == $1.name && $0.items == $1.items }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(tasks)
        hasher.combine(lead)
        for cat in categories {
            hasher.combine(cat.name)
            hasher.combine(cat.items)
        }
    }
}

/// Queued playground navigation/trigger actions recorded on `Tx` (`playground/open.rs`).
public enum PlaygroundTxRequest: Sendable, Equatable {
    case open
    case openAt(story: String, variant: String?)
    case close
    case replay
    case trigger(Character)
    case toggle
    case keep
}

// MARK: - 10. Tx & El Extensions

extension Tx {
    /// Opens the built-in Playground UI.
    public mutating func openPlayground() {
        enqueuePlaygroundRequest(.open)
    }

    /// Opens the built-in Playground UI on `story` (path, name, or slug) and optional `variant` (`Tx::open_playground_at`).
    public mutating func openPlaygroundAt(_ story: String, variant: String? = nil) {
        enqueuePlaygroundRequest(.openAt(story: story, variant: variant))
    }

    /// Closes the built-in Playground UI.
    public mutating func closePlayground() {
        enqueuePlaygroundRequest(.close)
    }

    /// Toggles the built-in Playground UI open or closed (`Tx::toggle_playground`).
    public mutating func togglePlayground() {
        enqueuePlaygroundRequest(.toggle)
    }

    /// Closes the playground while keeping the active scene's edits (`Tx::keep_playground`).
    public mutating func keepPlayground() {
        enqueuePlaygroundRequest(.keep)
    }

    /// Replays the open Playground story and runs its `'r'` trigger (`Tx::replay_playground`).
    public mutating func replayPlayground() {
        enqueuePlaygroundRequest(.replay)
    }

    /// Fires a Playground trigger by key on the open story (`Tx::playground_trigger`).
    public mutating func playgroundTrigger(_ key: Character) {
        let lower = Character(key.lowercased())
        enqueuePlaygroundRequest(lower == "r" ? .replay : .trigger(lower))
    }

    private mutating func enqueuePlaygroundRequest(_ req: PlaygroundTxRequest) {
        var list = (runtimeActions["playgroundRequests"] as? [PlaygroundTxRequest]) ?? []
        list.append(req)
        runtimeActions["playgroundRequests"] = list
    }
    /// Copies a rich clipboard payload (text, HTML, RTF, image, files, concealed).
    public mutating func copyRich(_ payload: RichClipboardPayload) {
        clipboardWrite = payload.content
        runtimeActions["richClipboardWrite"] = payload
        runtimeActions[txSecretCopyKey] = nil
    }

    /// Copies plain text along with HTML markup (`text/html`) to the clipboard (#832).
    public mutating func copyHTML(_ text: String, html: String) {
        copyRich(RichClipboardPayload(text: text, html: html))
    }

    /// Requests opening an `http:`, `https:`, or `mailto:` URL.
    public mutating func openUrl(_ url: String, sameTab: Bool = false) throws {
        let normalized = sameTab ? try UrlOpener.checkSameTab(url) : try UrlOpener.validate(url)
        var list = (runtimeActions["openUrlRequests"] as? [OpenUrlRequest]) ?? []
        list.append(OpenUrlRequest(url: normalized, sameTab: sameTab))
        runtimeActions["openUrlRequests"] = list
    }

    /// Requests opening a URL in the same tab on web (allows relative paths on web; rejects on native).
    public mutating func openUrlSameTab(_ url: String) throws {
        try openUrl(url, sameTab: true)
    }

    /// Initiates an outbound OS drag session with `item`.
    public mutating func dragOut(_ item: DragItem) {
        runtimeActions["dragOutItem"] = item
    }

    /// Shows a native popup menu at `anchor` after the current handler frame commits.
    public mutating func popupMenu<State>(
        _ menu: PopupMenu,
        at anchor: PopupAnchor,
        _ onPick: @escaping (inout State, String?, inout Tx) -> Void
    ) {
        let req = ErasedPopupRequest(
            menu: menu,
            anchor: anchor,
            onPick: { anyState, picked, tx in
                guard var typed = anyState as? State else { return }
                onPick(&typed, picked, &tx)
                anyState = typed
            }
        )
        var list = (runtimeActions["erasedActions"] as? [ErasedRuntimeAction]) ?? []
        list.append(.popup(req))
        runtimeActions["erasedActions"] = list
    }

    public mutating func popupMenu<State>(
        _ menu: PopupMenu,
        at key: String,
        _ onPick: @escaping (inout State, String?, inout Tx) -> Void
    ) {
        popupMenu(menu, at: .key(key), onPick)
    }

    public mutating func popupMenu<State>(
        _ menu: PopupMenu,
        at press: PointerPress,
        _ onPick: @escaping (inout State, String?, inout Tx) -> Void
    ) {
        popupMenu(menu, at: PopupAnchor(press), onPick)
    }

    public mutating func popupMenu<State>(
        _ menu: PopupMenu,
        at point: Vec2,
        _ onPick: @escaping (inout State, String?, inout Tx) -> Void
    ) {
        popupMenu(menu, at: PopupAnchor(point), onPick)
    }

    /// Opens an asynchronous OS file-open sheet (`NSOpenPanel`) after this frame commits.
    public mutating func openFile<State>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (inout State, FileDialogResult, inout Tx) -> Void
    ) {
        enqueueFileDialog(kind: .open, options: options, onAnswer)
    }

    /// Opens an asynchronous OS file-save sheet (`NSSavePanel`) after this frame commits.
    public mutating func saveFile<State>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (inout State, FileDialogResult, inout Tx) -> Void
    ) {
        enqueueFileDialog(kind: .save, options: options, onAnswer)
    }

    /// Opens an asynchronous OS folder-picker sheet (`NSOpenPanel` directories) after this frame commits.
    public mutating func openFolder<State>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (inout State, FileDialogResult, inout Tx) -> Void
    ) {
        enqueueFileDialog(kind: .folder, options: options, onAnswer)
    }

    private mutating func enqueueFileDialog<State>(
        kind: FileDialogKind,
        options: FileDialogOptions,
        _ onAnswer: @escaping (inout State, FileDialogResult, inout Tx) -> Void
    ) {
        let req = ErasedFileDialogRequest(
            kind: kind,
            options: options,
            onAnswer: { anyState, result, tx in
                guard var typed = anyState as? State else { return }
                onAnswer(&typed, result, &tx)
                anyState = typed
            }
        )
        var list = (runtimeActions["erasedActions"] as? [ErasedRuntimeAction]) ?? []
        list.append(.fileDialog(req))
        runtimeActions["erasedActions"] = list
    }

    /// Cursor position inside the element during `onDropFiles`, `onDropMove`, or `onDropRejected`
    /// (also readable in `onDropHover` when `true` / `onDropRejectedHover` when `true`).
    public var dropPoint: PointerPress? {
        get { runtimeActions["dropPoint"] as? PointerPress }
        set { runtimeActions["dropPoint"] = newValue }
    }
}

extension El {
    /// Uses a native backdrop in transparent macOS windows and a fill elsewhere.
    /// Glass uses continuous corners for the backdrop, content clip, and shadows.
    public func systemMaterial(_ material: SystemMaterial, blending: MaterialBlendingMode = .behindWindow) -> Self {
        var copy = material == .glass ? continuousCorners() : self
        copy.runtimeExtras["systemMaterial"] = material
        copy.runtimeExtras["systemMaterialBlending"] = blending
        return copy
    }

    /// Marks this element as an outbound OS drag source carrying `item`.
    public func dragOut(_ item: DragItem) -> Self {
        var copy = self
        copy.runtimeExtras["dragOutItem"] = item
        return copy
    }

    public var attachedSystemMaterial: SystemMaterial? {
        runtimeExtras["systemMaterial"] as? SystemMaterial
    }

    public var attachedDragOutItem: DragItem? {
        runtimeExtras["dragOutItem"] as? DragItem
    }
}

// MARK: - 11. Floating Overlay Panel (overlay.rs)

public enum ScreenEdge: String, Sendable, Equatable {
    case top
    case bottom
    /// Vertical docks and side panels (`ScreenEdge::Left`, `ae992b12f`).
    case left
    case right
}

public enum OverlayPlacement: Sendable, Equatable {
    case edge(ScreenEdge, margin: Float)
    case edgeAligned(ScreenEdge, margin: Float, align: OverlayAlign, inset: Float)
    case rect(MotionRect)
    case fullDisplay
    /// Anchored to the pointer's display-local logical position shifted by `offset` and clamped
    /// inside the display (work area on Windows); centers when no pointer is known
    /// (`OverlayPlacement::AtPointer`, `68ec9b5e6`).
    case atPointer(offset: Vec2)

    public static func edge(
        _ edge: ScreenEdge,
        margin: Float,
        align: OverlayAlign,
        inset: Float = 0
    ) -> OverlayPlacement {
        .edgeAligned(edge, margin: margin, align: align, inset: inset)
    }
}

/// Logical or physical size specification for initial window placement calculations (`window/placement.rs`, `#3055`).
public enum WindowSizeSpec: Sendable, Equatable {
    case logical(Double, Double)
    case physical(UInt32, UInt32)

    public func toPhysical(scale: Double) -> (UInt32, UInt32) {
        let s = (scale > 0 && scale.isFinite) ? scale : 1.0
        switch self {
        case let .logical(w, h):
            let pw = UInt32(max(0.0, (w * s).rounded()))
            let ph = UInt32(max(0.0, (h * s).rounded()))
            return (pw, ph)
        case let .physical(w, h):
            return (w, h)
        }
    }
}

/// Declarative initial window placement mode (`window/placement.rs`, `#3055`).
///
/// Named `WindowCreationPlacement` (not top-level `Placement`) to avoid conflicting with
/// `RuneKit.Placement` when targets import both `Rune` and `RuneKit`.
public enum WindowCreationPlacement: Sendable, Equatable {
    case automatic
    /// Center the window on its display's usable work area at creation without a post-show jump
    /// (`App::centered`, `WindowSpec::centered`, `#3055`).
    case centered
    case physical(Int32, Int32)
    case logical(Double, Double)
    case restored(WindowPlacement)
}

/// Per-app initial placement / logical-position / centering configuration matching
/// `crates/rune/src/window/placement.rs::AppPlacement` (`#3055`).
public struct AppWindowPlacementConfig: Sendable, Equatable {
    public var physicalPosition: (Int32, Int32)?
    public var logicalPosition: (Double, Double)?
    public var initialPlacement: WindowPlacement?
    public var centered: Bool

    public init(
        physicalPosition: (Int32, Int32)? = nil,
        logicalPosition: (Double, Double)? = nil,
        initialPlacement: WindowPlacement? = nil,
        centered: Bool = false
    ) {
        self.physicalPosition = physicalPosition
        self.logicalPosition = logicalPosition
        self.initialPlacement = initialPlacement
        self.centered = centered
    }

    public static func == (lhs: AppWindowPlacementConfig, rhs: AppWindowPlacementConfig) -> Bool {
        lhs.physicalPosition?.0 == rhs.physicalPosition?.0
            && lhs.physicalPosition?.1 == rhs.physicalPosition?.1
            && lhs.logicalPosition?.0 == rhs.logicalPosition?.0
            && lhs.logicalPosition?.1 == rhs.logicalPosition?.1
            && lhs.initialPlacement == rhs.initialPlacement
            && lhs.centered == rhs.centered
    }

    /// Requests jump-free centered window creation, clearing prior explicit positions (`App::centered`).
    public mutating func setCentered() {
        physicalPosition = nil
        logicalPosition = nil
        centered = true
    }

    /// Sets an explicit logical position, superseding physical position and `centered` (`App::logical_position`).
    public mutating func setLogicalPosition(_ position: (Double, Double)) {
        physicalPosition = nil
        logicalPosition = position
        centered = false
    }

    /// Sets a restored `WindowPlacement`, superseding logical position and `centered` (`App::window_placement`).
    public mutating func setWindowPlacement(_ placement: WindowPlacement) {
        logicalPosition = nil
        initialPlacement = placement
        centered = false
    }

    /// Applies a `WindowOptions` position override: only an explicit physical position clears
    /// prior `logicalPosition` and `centered` (`AppPlacement::override_from_options`).
    public mutating func overrideFromOptions(position: (Int32, Int32)?) {
        if let position {
            physicalPosition = position
            logicalPosition = nil
            centered = false
        }
    }

    /// Active declarative creation placement derived from this configuration.
    public var creationPlacement: WindowCreationPlacement {
        if centered { return .centered }
        if let pos = physicalPosition { return .physical(pos.0, pos.1) }
        if let pos = logicalPosition { return .logical(pos.0, pos.1) }
        if let restored = initialPlacement { return .restored(restored) }
        return .automatic
    }
}

/// Shared initial window centering policy (`crates/rune/src/window/placement.rs`, `#3055`).
public enum WindowPlacementPolicy {
    /// Whether native window creation should center the window on its screen before first show
    /// (`window/placement.rs::should_center_on_create`, `#3055`).
    public static func shouldCenterOnCreate(
        centered: Bool,
        optionsPosition: (Int32, Int32)?,
        logicalPosition: (Double, Double)?,
        hasPlaceRequest: Bool,
        reopenPosition: (Int32, Int32)?
    ) -> Bool {
        centered
            && optionsPosition == nil
            && logicalPosition == nil
            && !hasPlaceRequest
            && reopenPosition == nil
    }

    /// Computes the centered physical position `(x, y)` for a window's requested `innerSize` and
    /// min/max bounds inside `(workOrigin, workSize)` at `scale`, using Rune's shared
    /// `WindowFrame.target` centering rule (horizontally centered, a quarter of the spare height
    /// above, clamped to the work area) (`window/placement.rs::centered_physical_position`, `#3055`).
    public static func centeredPhysicalPosition(
        innerSize: WindowSizeSpec?,
        minInnerSize: WindowSizeSpec? = nil,
        maxInnerSize: WindowSizeSpec? = nil,
        workOrigin: (Int32, Int32),
        workSize: (UInt32, UInt32),
        scale: Double
    ) -> (Int32, Int32) {
        let s = (scale > 0 && scale.isFinite) ? scale : 1.0
        var size: (UInt32, UInt32) = innerSize?.toPhysical(scale: s) ?? (800, 600)
        if let maxSpec = maxInnerSize {
            let maxPx = maxSpec.toPhysical(scale: s)
            size.0 = min(size.0, maxPx.0)
            size.1 = min(size.1, maxPx.1)
        }
        if let minSpec = minInnerSize {
            let minPx = minSpec.toPhysical(scale: s)
            size.0 = max(size.0, minPx.0)
            size.1 = max(size.1, minPx.1)
        }
        let visible: [Float] = [
            Float(workOrigin.0),
            Float(workOrigin.1),
            Float(workSize.0),
            Float(workSize.1),
        ]
        let current: [Float] = [visible[0], visible[1], Float(size.0), Float(size.1)]
        let rect = WindowFrame.target(
            current: current,
            outer: nil,
            center: true,
            visible: visible,
            anchor: .topLeft
        )
        return (Int32(rect[0].rounded()), Int32(rect[1].rounded()))
    }
}

/// Tracks one-shot first-fit centering when `fitContentHeight` is paired with `centered()`
/// (`runtime/window_requests.rs::FitWindow`, `#3055`).
public struct FirstFitCenteringState: Sendable, Equatable {
    private var centerOnFirstFit: Bool = false

    public init(centerOnFirstFit: Bool = false) {
        self.centerOnFirstFit = centerOnFirstFit
    }

    public mutating func setCenterOnFirstFit(_ on: Bool) {
        centerOnFirstFit = on
    }

    /// Consumes and returns the pending first-fit centering flag so at most the first content-fit
    /// commit carries `center: true` and later resizes follow `ResizeAnchor`.
    public mutating func takeCenterOnFirstFit() -> Bool {
        let value = centerOnFirstFit
        centerOnFirstFit = false
        return value
    }
}

public enum OverlayKeyPolicy: Sendable, Equatable {
    case nonActivating
    case activating
    /// Exclusive keyboard grab on Wayland layer-shell; treated as `.nonActivating` elsewhere (`#2210`).
    case exclusive
    case none
}

public struct OverlayOptions: Sendable, Equatable {
    public var placement: OverlayPlacement { didSet { legacyPlacement = placement } }
    public var legacyPlacement: OverlayPlacement?
    public var display: DisplayTarget
    public var followPointer: Bool
    public var xwaylandInput = false
    public var level: OverlayLevel
    public var excludeFromCapture: Bool
    public var keyPolicy: OverlayKeyPolicy
    public var input: OverlayInput
    public var prewarm: Bool
    public var releaseGpuWhenHidden: Bool
    public var releaseGpuAfter: Double?
    public var levelOffset: Int
    public var interactive: Bool
    public var srgbBlend: Bool
    public var macosLevel: Int?
    public var modifierKeys: Bool
    public var mediaKeys: Bool = false
    public var animateReveal: Bool
    public var contentSizing: ContentSizing = .fixed
    public var minSize: Vec2? = nil
    public var maxSize: Vec2? = nil
    public var fontSmoothing: FontSmoothing? = nil
    public var wheelGlide: Bool? = nil
    public var wheelCurve: WheelCurve? = nil
    public var wheelLine: Float? = nil
    public var macosColorSpace: MacColorSpace = .srgb
    public var windowBackdrop: WindowBackdrop = .none
    public var frameLatency: UInt32? = nil
    public var wideColor: Bool = false
    public var vsync: Bool = true
    public var keyboardDispatch: KeyboardDispatch = .default
    public var pointerDispatch: PointerDispatch = .default
    public var renderer: RendererKind = .gpu
    public var maxNativeMaterials: Int = 4
    public var revealFps: Float? = nil
    /// Wayland layer-shell layer, exclusive zone, and edge span (`WaylandLayerConfig`, `ae992b12f`).
    public var waylandLayer = WaylandLayerConfig()
    /// Outside-press catcher namespace from `ConfiguredOverlay.outside` (`1c21eea40`).
    public var outsideNamespace: String? = nil
    /// Latest `OverlayHandle.setOutside` area, retained across hide/show (`1c21eea40`).
    public var outsideArea: OutsideArea? = nil

    public init(
        placement: OverlayPlacement,
        keyPolicy: OverlayKeyPolicy = .nonActivating,
        releaseGpuWhenHidden: Bool = false,
        levelOffset: Int = 0
    ) {
        self.placement = placement
        self.legacyPlacement = placement
        self.display = .primary
        self.followPointer = false
        self.level = .status
        self.excludeFromCapture = false
        self.keyPolicy = keyPolicy
        self.input = .legacy
        self.prewarm = false
        self.releaseGpuWhenHidden = releaseGpuWhenHidden
        self.releaseGpuAfter = releaseGpuWhenHidden ? 0.0 : nil
        self.levelOffset = levelOffset
        self.interactive = false
        self.srgbBlend = true
        self.macosLevel = nil
        self.modifierKeys = false
        self.animateReveal = false
        self.contentSizing = .fixed
    }

    public init(
        placement: OverlayPlacement? = nil,
        display: DisplayTarget = .primary,
        followPointer: Bool = false,
        xwaylandInput: Bool = false,
        level: OverlayLevel = .status,
        excludeFromCapture: Bool = false,
        keyPolicy: OverlayKeyPolicy = .nonActivating,
        input: OverlayInput = .legacy,
        prewarm: Bool = false,
        releaseGpuWhenHidden: Bool = false,
        releaseGpuAfter: Double? = nil,
        levelOffset: Int = 0,
        interactive: Bool = false,
        srgbBlend: Bool = true,
        macosLevel: Int? = nil,
        modifierKeys: Bool = false,
        animateReveal: Bool = false,
        contentSizing: ContentSizing = .fixed
    ) {
        self.placement = placement ?? .edge(.top, margin: 16)
        self.legacyPlacement = placement
        self.display = display
        self.followPointer = followPointer
        self.xwaylandInput = xwaylandInput
        self.level = level
        self.excludeFromCapture = excludeFromCapture
        self.keyPolicy = keyPolicy
        self.input = input
        self.prewarm = prewarm
        self.releaseGpuWhenHidden = releaseGpuWhenHidden
        self.releaseGpuAfter = releaseGpuAfter ?? (releaseGpuWhenHidden ? 0.0 : nil)
        self.levelOffset = levelOffset
        self.interactive = interactive
        self.srgbBlend = srgbBlend
        self.macosLevel = macosLevel
        self.modifierKeys = modifierKeys
        self.animateReveal = animateReveal
        self.contentSizing = contentSizing
    }

    public var resolvedPlacement: OverlayPlacement? {
        legacyPlacement
    }

    public var sizingConfig: OverlaySizingConfig {
        OverlaySizingConfig(
            mode: contentSizing,
            minSize: minSize.map { ($0.x, $0.y) },
            maxSize: maxSize.map { ($0.x, $0.y) }
        )
    }
}

public struct OverlaySpec<State> {
    public var name: String
    public var size: Vec2
    public var edge: ScreenEdge
    public var margin: Float
    public var align: OverlayAlign
    public var inset: Float
    public var interactive: Bool
    public var options: OverlayOptions
    public var makeState: () -> State
    public var view: (State, inout Cx<State>) -> El<State>

    public init(
        name: String,
        size: Vec2,
        edge: ScreenEdge = .top,
        margin: Float = 0,
        align: OverlayAlign = .center,
        inset: Float = 0,
        interactive: Bool = false,
        options: OverlayOptions = OverlayOptions(),
        makeState: @escaping () -> State,
        view: @escaping (State, inout Cx<State>) -> El<State>
    ) {
        self.name = name
        self.size = size
        self.edge = edge
        self.margin = margin
        self.align = align
        self.inset = inset
        self.interactive = interactive
        var merged = options
        if interactive {
            merged.interactive = true
        }
        self.options = merged
        self.makeState = makeState
        self.view = view
    }

    public func xwaylandInput(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.xwaylandInput = enabled
        return copy
    }

    public func configured(_ options: OverlayOptions) -> ConfiguredOverlay<State> {
        var copy = options
        if interactive { copy.interactive = true }
        return ConfiguredOverlay(spec: self, options: copy)
    }
}

/// Builder wrapper preserving source compatibility on `OverlaySpec` (`overlay/options.rs`).
public struct ConfiguredOverlay<State> {
    public var spec: OverlaySpec<State>
    public var options: OverlayOptions
    public var onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var onFocus: ((inout State, Bool, inout Tx) -> Void)?
    public var onAvailability: ((inout State, OverlayAvailability, inout Tx) -> Void)?
    public var onPopupMenu: ((inout State, PopupMenuRequest, inout Tx) -> Void)?
    public var onFieldMenu: ((inout State, FieldMenuRequest, inout Tx) -> Void)?
    public var onMaterials: (([MaterialDraw], Float) -> Void)?
    public var poll: ((inout State, Double, inout Tx) -> Bool)?
    public var onCreated: ((OverlayCreated) -> Void)?
    var compositorValue: AnyCompositor<State>?
    public var setup: ((inout State, Waker) -> Void)?
    /// Layer-shell outside-press callback from `outside(_:onPress:)` (`1c21eea40`).
    public var onOutsidePress: ((inout State, PointerButton, inout Tx) -> Void)?
    /// Wayland surface role (`918f497da` `OverlayOptions::wayland`), default `.layer`.
    public var waylandSurface: WaylandSurface = .layer

    public init(spec: OverlaySpec<State>, options: OverlayOptions? = nil) {
        self.spec = spec
        var resolved = options ?? spec.options
        if spec.interactive { resolved.interactive = true }
        self.options = resolved
    }

    public func onKey(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self; copy.onKey = handler; return copy
    }

    public func onFocus(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self; copy.onFocus = handler; return copy
    }

    public func onAvailability(_ handler: @escaping (inout State, OverlayAvailability, inout Tx) -> Void) -> Self {
        var copy = self; copy.onAvailability = handler; return copy
    }

    public func onPopupMenu(_ handler: @escaping (inout State, PopupMenuRequest, inout Tx) -> Void) -> Self {
        var copy = self; copy.onPopupMenu = handler; return copy
    }

    public func onFieldMenu(_ handler: @escaping (inout State, FieldMenuRequest, inout Tx) -> Void) -> Self {
        var copy = self; copy.onFieldMenu = handler; return copy
    }

    public func onMaterials(_ handler: @escaping ([MaterialDraw], Float) -> Void) -> Self {
        var copy = self; copy.onMaterials = handler; return copy
    }

    public func compositor<C: Compositor>(_ compositor: C) -> Self where C.State == State {
        var copy = self
        copy.compositorValue = AnyCompositor(compositor)
        return copy
    }

    public func poll(_ handler: @escaping (inout State, Double, inout Tx) -> Bool) -> Self {
        var copy = self; copy.poll = handler; return copy
    }

    public func onCreated(_ handler: @escaping (OverlayCreated) -> Void) -> Self {
        var copy = self; copy.onCreated = handler; return copy
    }

    public func setup(_ handler: @escaping (inout State, Waker) -> Void) -> Self {
        var copy = self; copy.setup = handler; return copy
    }

    public func srgbBlend(_ enabled: Bool) -> Self {
        var copy = self; copy.options.srgbBlend = enabled; return copy
    }

    public func macosLevel(_ level: Int) -> Self {
        var copy = self; copy.options.macosLevel = level; return copy
    }

    public func macosColorSpace(_ colorSpace: MacColorSpace) -> Self {
        var copy = self; copy.options.macosColorSpace = colorSpace; return copy
    }

    public func windowBackdrop(_ backdrop: WindowBackdrop) -> Self {
        var copy = self; copy.options.windowBackdrop = backdrop; return copy
    }

    public func frameLatency(_ frames: UInt32) -> Self {
        var copy = self; copy.options.frameLatency = min(max(frames, 1), 2); return copy
    }

    public func wideColor(_ enabled: Bool) -> Self {
        var copy = self; copy.options.wideColor = enabled; return copy
    }

    public func vsync(_ enabled: Bool) -> Self {
        var copy = self; copy.options.vsync = enabled; return copy
    }

    public func fontSmoothing(_ mode: FontSmoothing) -> Self {
        var copy = self; copy.options.fontSmoothing = mode; return copy
    }

    public func wheelGlide(_ on: Bool) -> Self {
        var copy = self; copy.options.wheelGlide = on; return copy
    }

    public func wheelLine(_ points: Float) -> Self {
        var copy = self
        copy.options.wheelLine = (points.isFinite && points > 0) ? points : nil
        return copy
    }

    public func keyboardDispatch(_ mode: KeyboardDispatch) -> Self {
        var copy = self; copy.options.keyboardDispatch = mode; return copy
    }

    public func pointerDispatch(_ mode: PointerDispatch) -> Self {
        var copy = self; copy.options.pointerDispatch = mode; return copy
    }

    public func renderer(_ kind: RendererKind) -> Self {
        var copy = self; copy.options.renderer = kind; return copy
    }

    public func sizing(_ sizing: ContentSizing) -> Self {
        var copy = self; copy.options.contentSizing = sizing; return copy
    }

    public func fitContentHeight() -> Self {
        sizing(.fitHeight)
    }

    public func minSize(_ size: (Float, Float)) -> Self {
        var copy = self; copy.options.minSize = Vec2(size.0, size.1); return copy
    }

    public func maxSize(_ size: (Float, Float)) -> Self {
        var copy = self; copy.options.maxSize = Vec2(size.0, size.1); return copy
    }

    public func maxNativeMaterials(_ count: Int) -> Self {
        var copy = self; copy.options.maxNativeMaterials = min(max(count, 0), 64); return copy
    }

    public func revealFps(_ fps: Float) -> Self {
        var copy = self
        copy.options.revealFps = (fps.isFinite && fps > 0) ? max(1.0, fps) : nil
        return copy
    }

    public func modifierKeys(_ enabled: Bool = true) -> Self {
        var copy = self; copy.options.modifierKeys = enabled; return copy
    }

    public func mediaKeys(_ enabled: Bool = true) -> Self {
        var copy = self; copy.options.mediaKeys = enabled; return copy
    }

    public func animateReveal(_ enabled: Bool = true) -> Self {
        var copy = self; copy.options.animateReveal = enabled; return copy
    }

    public func releaseGpuWhenHidden() -> Self {
        var copy = self
        copy.options.releaseGpuWhenHidden = true
        copy.options.releaseGpuAfter = 0.0
        return copy
    }

    public func releaseGpuAfter(_ seconds: Double) -> Self {
        var copy = self
        copy.options.releaseGpuAfter = max(0.0, seconds)
        copy.options.releaseGpuWhenHidden = seconds <= 0.0
        return copy
    }

    public func prewarm(_ enabled: Bool = true) -> Self {
        var copy = self; copy.options.prewarm = enabled; return copy
    }

    public func makeHandle() -> OverlayHandle<State> {
        OverlayHandle(configured: self)
    }
}

/// A floating overlay with its own runtime and a native presentation surface on desktop platforms.
public final class OverlayHandle<State>: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    public let name: String
    public private(set) var isVisible: Bool = false
    public private(set) var size: Vec2
    public private(set) var options: OverlayOptions
    public private(set) var placementSpec: OverlayGeometry.Placement
    public private(set) var availability: OverlayAvailability = .pending
    public private(set) var failure: String? = nil
    public private(set) var surfaceDescription: String? = nil
    public private(set) var surfaceStats: OverlaySurfaceSnapshot = OverlaySurfaceSnapshot()
    public private(set) var overlayPresence: OverlayPresence = .initial
    public private(set) var releasePolicy: OverlayGpuRelease
    public private(set) var isDirty: Bool = true
    public private(set) var isIdle: Bool = true
    public private(set) var isFrameless: Bool = true
    public private(set) var systemDark: Bool = true
    public private(set) var systemContrast: Bool = false
    public private(set) var systemScrollBars = SystemScrollBars.current()
    public private(set) var wakeDeadline: Double? = nil
    public private(set) var pendingInput: OverlayInput? = nil
    public private(set) var isClosed: Bool = false
    public private(set) var keyHold: OverlayKeyHold = .released
    private var screenTransformStorage: ((Int32, Int32), Float)? = nil
    private var activationTokenStorage: String? = nil
    private var injectedPointers = OverlayPointerQueue()
    private var pointerOwnership = OverlayPointerOwnership.idle
    private var afterHiddenPhase: OverlayAfterHiddenPhase = .idle
    private var afterHiddenCallbacks: [@Sendable () -> Void] = []
    private var cachedWindowNumber: UInt32? = nil
    private var cachedCapabilities = OverlayCapabilities()

    public let runtime: Runtime<State>
    private let compositor: AnyCompositor<State>?
    private let pollHandler: ((inout State, Double, inout Tx) -> Bool)?
    private let focusHandler: ((inout State, Bool, inout Tx) -> Void)?
    private let availabilityHandler: ((inout State, OverlayAvailability, inout Tx) -> Void)?
    private let materialsHandler: (([MaterialDraw], Float) -> Void)?
    private let onCreatedHandler: ((OverlayCreated) -> Void)?
    private var didRunSetup: Bool = false
    private let setupHandler: ((inout State, Waker) -> Void)?
    private let outsidePressHandler: ((inout State, PointerButton, inout Tx) -> Void)?

    #if os(Linux) || os(Windows)
    private let desktopID = UUID()
    deinit { DesktopOverlayRegistry.shared.remove(desktopID) }

    private func sendDesktop(_ command: DesktopOverlayCommand) {
        DesktopOverlayRegistry.shared.send(command, handle: self, id: desktopID)
    }
    #endif

    #if os(macOS)
    @MainActor private var lastCompositorTime: Double?
    private var macWakeQueued = false
    private var macFrameRequested = false
    private let macClockOrigin = CACurrentMediaTime()
    private var macPollDeadline: Double?
    private var didPollForFrame = false
    @MainActor private var macHost: RuneOverlayMacOSHost<State>?
    @MainActor private lazy var overlayPopupPresenter = MacOSPopupMenuPresenter()
    @MainActor private lazy var overlayDragOutCoordinator = MacOSDragOutCoordinator()
    #endif

    public convenience init(spec: OverlaySpec<State>) {
        self.init(configured: ConfiguredOverlay(spec: spec))
    }

    public init(configured: ConfiguredOverlay<State>) {
        let spec = configured.spec
        let opts = configured.options
        self.name = spec.name
        self.size = Vec2(max(1, spec.size.x), max(1, spec.size.y))
        self.options = opts
        self.placementSpec = OverlayGeometry.Placement(
            size: self.size,
            edge: spec.edge,
            margin: spec.margin,
            align: spec.align,
            inset: spec.inset
        )
        #if os(macOS)
        let isMacOS = true
        #else
        let isMacOS = false
        #endif
        self.releasePolicy = OverlayGpuRelease.make(afterSeconds: opts.releaseGpuAfter, isMacOS: isMacOS)
        self.compositor = configured.compositorValue
        self.pollHandler = configured.poll
        self.focusHandler = configured.onFocus
        self.availabilityHandler = configured.onAvailability
        self.materialsHandler = configured.onMaterials
        self.onCreatedHandler = configured.onCreated
        self.setupHandler = configured.setup
        self.outsidePressHandler = configured.onOutsidePress

        let prefs = SystemPreferences.current()
        let dark = prefs.darkMode ?? true
        self.systemDark = dark
        self.systemContrast = prefs.contrast != nil

        let initialState = spec.makeState()
        let onKey = configured.onKey
        let rt = Runtime<State>(
            state: initialState,
            viewport: self.size,
            pixelScale: 2.0,
            systemDark: dark,
            reducedMotion: prefs.reducedMotion,
            onKey: onKey.map { handler in
                { state, event, tx in handler(&state, event, &tx) }
            },
            view: spec.view
        )
        rt.recordEvents = false
        rt.nativeOverlay = true
        rt.nonactivatingOverlay = !opts.keyPolicy.takesKeys
        rt.modifierKeysEnabled = opts.modifierKeys
        rt.srgbBlend = opts.srgbBlend
        if let smoothing = opts.fontSmoothing {
            rt.fontSmoothing = smoothing
        }
        if let glide = opts.wheelGlide { rt.setWheelGlide(glide) }
        if let curve = opts.wheelCurve { rt.setWheelCurve(curve) }
        rt.clearColor = Color.transparent
        rt.setSystemContrast(prefs.contrast)
        rt.setLiveVisible(false)
        self.runtime = rt

        if let setupHandler {
            didRunSetup = true
            var st = rt.state
            setupHandler(&st, rt.waker)
            rt.state = st
            rt.markNeedsCommit(settle: true)
        }

        #if os(macOS)
        rt.waker.setCallback { [weak self] in self?.enqueueMacWake(draw: true) }
        if opts.prewarm {
            runOnMainActor {
                let host = self.makeMacHostIfNeeded()
                host.prewarm()
                self.lock.lock()
                self.surfaceDescription = host.surfaceDescription
                self.cachedWindowNumber = host.windowNumber
                self.cachedCapabilities = host.capabilities
                self.lock.unlock()
            }
        }
        #elseif os(Linux) || os(Windows)
        rt.waker.setCallback { [weak self] in self?.sendDesktop(.wake) }
        if opts.prewarm { sendDesktop(.prewarm) }
        #else
        lock.lock()
        self.availability = .available
        self.surfaceDescription = "Software headless overlay"
        lock.unlock()
        #endif
    }

    #if os(macOS)
    private func enqueueMacWake(draw: Bool) {
        let shouldPost = lock.withLock {
            if draw, pollHandler != nil, !overlayPresence.isDrawing || overlayPresence.isOccluded {
                // A setup waker may carry new state to a hidden or covered panel.
                let now = CACurrentMediaTime() - macClockOrigin
                macPollDeadline = min(macPollDeadline ?? .infinity, now)
            }
            guard overlayPresence.isDrawing || macPollDeadline != nil else { return false }
            macFrameRequested = macFrameRequested || draw
            if macWakeQueued { return false }
            macWakeQueued = true
            return true
        }
        guard shouldPost else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let needsFrame = self.lock.withLock {
                self.macWakeQueued = false
                defer { self.macFrameRequested = false }
                return self.macFrameRequested
            }
            let host = self.makeMacHostIfNeeded()
            if host.presence.isOrdered && (needsFrame || host.shouldKeepDrawing?() == true) { host.requestFrame() }
            else { host.scheduleNextFrame() }
        }
    }

    @MainActor
    private func makeMacHostIfNeeded() -> RuneOverlayMacOSHost<State> {
        if let macHost { return macHost }
        lock.lock()
        let currentSize = size
        let currentPlacement = placementSpec
        let currentOptions = options
        let release = releasePolicy == .now
        lock.unlock()

        let host = RuneOverlayMacOSHost<State>(
            size: currentSize,
            placement: currentPlacement,
            options: currentOptions,
            releaseWhenHidden: release
        )
        host.clockOrigin = macClockOrigin
        host.onCreated = { [weak self] created in
            guard let self else { return }
            self.lock.lock()
            let changed = self.setAvailabilityLocked(.available)
            self.cachedWindowNumber = created.windowNumber
            self.cachedCapabilities = created.capabilities
            self.lock.unlock()
            if changed { self.enqueueMacWake(draw: false) }
            self.onCreatedHandler?(created)
        }
        host.onPanelStateChanged = { [weak self] winNum, caps in
            guard let self else { return }
            self.lock.lock()
            self.cachedWindowNumber = winNum
            self.cachedCapabilities = caps
            self.lock.unlock()
        }
        host.onFadeCompleted = { [weak self] _, ordered in
            guard let self, !ordered else { return }
            self.overlayPopupPresenter.cancel()
            self.lock.lock()
            self.runtime.cancelPopups()
            self.lock.unlock()
            self.lock.lock()
            let now: Double
            if let fadeEnd = self.overlayPresence.fadeEnd {
                now = max(Date().timeIntervalSinceReferenceDate, fadeEnd)
            } else {
                now = Date().timeIntervalSinceReferenceDate
            }
            let effects = self.overlayPresence.step(.due(now: now), release: self.releasePolicy)
            self.isVisible = false
            if !self.overlayPresence.isDrawing {
                self.isFrameless = true
                self.isIdle = true
                self.isDirty = false
                self.wakeDeadline = self.overlayPresence.deadline
            }
            self.lock.unlock()
            if effects.contains(.releaseGpu) {
                self.macHost?.releasePanel()
                self.releaseHiddenMasksIfDue()
            }
        }
        host.onFailure = { [weak self] msg in
            guard let self else { return }
            self.lock.lock()
            self.failure = msg
            let changed = self.setAvailabilityLocked(.unavailable)
            self.lock.unlock()
            if changed { self.enqueueMacWake(draw: false) }
        }
        host.onFocusChanged = { [weak self] focused in
            self?.deliverFocus(focused)
        }
        host.onScreenTransformChanged = { [weak self] transform in
            self?.publishScreenTransform(transform)
        }
        host.onSurfaceSnapshot = { [weak self] snap in
            self?.lock.lock()
            self?.surfaceStats = snap
            self?.lock.unlock()
        }
        host.canDraw = { [weak self] in
            guard let self else { return false }
            return self.lock.withLock { self.overlayPresence.isDrawing && !self.overlayPresence.isOccluded }
        }
        host.onOcclusion = { [weak self] covered in
            guard let self else { return false }
            return self.lock.withLock {
                guard self.overlayPresence.isOccluded != covered else { return false }
                return self.setOccludedLocked(covered)
            }
        }
        host.shouldKeepDrawing = { [weak self] in
            guard let self else { return false }
            return self.lock.withLock {
                self.isDirty || self.runtime.isAnimating || self.runtime.hasPendingCommit || self.runtime.hasPendingInput || self.runtime.livePending ||
                    self.compositor?.isAnimating == true
            }
        }
        host.canRestAfterFrame = { [weak self] in
            guard let self else { return false }
            return self.lock.withLock { self.compositor == nil && !self.runtime.windowHasFrameWork }
        }
        host.nextWake = { [weak self] in
            self?.nextMacWake(covered: false)
        }
        host.nextFramelessWake = { [weak self] in self?.nextMacWake(covered: true) }
        host.pollFrameless = { [weak self] now in
            guard let self else { return }
            self.lock.withLock {
                if let deadline = self.macPollDeadline, deadline <= now { _ = self.pollDesktopFrame(at: now) }
                if let deadline = self.runtime.windowWakeDeadline(covered: true), deadline <= now {
                    _ = self.runtime.pollAlone(at: now)
                }
                if self.runtime.hasPendingCommit { self.isDirty = true }
            }
        }
        host.pollResting = { [weak self] now in
            guard let self else { return false }
            return self.lock.withLock {
                // A due runtime timer can affect paint independently of the user's poll
                // (for example caret blink). Only a plain overlay poll can skip the GPU.
                if self.compositor != nil || self.runtime.hasPendingInput ||
                    (self.runtime.windowWakeDeadline(covered: false) ?? .infinity) <= now { return true }
                if let due = self.macPollDeadline, due <= now {
                    let polling = self.pollDesktopFrame(at: now)
                    let changed = self.runtime.hasPendingCommit || self.runtime.isAnimating || self.runtime.livePending
                    self.isIdle = !(changed || polling)
                    self.didPollForFrame = changed
                    return changed
                }
                return false
            }
        }
        host.onHideCleanup = { [weak self] in
            guard let self else { return }
            self.overlayPopupPresenter.cancel()
            self.lock.lock()
            self.runtime.cancelPopups()
            self.didPollForFrame = false
            self.macFrameRequested = false
            self.lock.unlock()
        }
        host.configureView = { [weak self] view in
            guard let self else { return }
            view.onWindowOrigin = { [weak self] origin in
                guard let self else { return }
                let needsDraw = self.lock.withLock {
                    guard self.runtime.updateMacOSOrigin(origin) else { return false }
                    self.isDirty = true
                    if self.overlayPresence.isDrawing { self.isIdle = false }
                    return self.overlayPresence.isDrawing
                }
                if needsDraw { self.enqueueMacWake(draw: true) }
            }
            view.onEvaluateFrame = { [weak self] now, settle, renderer, nativeMaterials in
                self?.evaluateMetalFrame(at: now, settle: settle, renderer: renderer, nativeMaterials: nativeMaterials)
            }
            view.onPresentFrame = { [weak self] frame, drawable, renderer, time, updateMs, synchronized in
                guard let self else { return false }
                return self.lock.withLock {
                    let dt = Float(max(0, time - (self.lastCompositorTime ?? time)))
                    self.lastCompositorTime = time
                    return renderer.present(frame: frame, drawable: drawable, compositor: self.compositor, runtime: self.runtime,
                                            dt: dt, updateMilliseconds: updateMs, synchronized: synchronized) != nil
                }
            }
            view.onPointerMove = { [weak self] pt, mods, now in
                // Idle pointer moves present nothing (`overlay/input.rs` `observe_pointer`).
                let dirty = self?.withLockedRuntime { rt in
                    rt.overlayObservePointer(at: rt.inputPoint(fromWindow: pt), mods: mods, at: now)
                } ?? false
                if dirty {
                    self?.macHost?.requestFrame()
                }
            }
            view.onPointerExit = { [weak self] now in
                self?.withLockedRuntime { rt in rt.pointerExit(at: now) }
                self?.macHost?.requestFrame()
            }
            view.onPointerDown = { [weak self] pt, btn, mods, now in
                self?.withLockedRuntime { rt in rt.pointerDown(at: rt.inputPoint(fromWindow: pt), button: btn, mods: mods, at: now) }
                self?.macHost?.requestFrame()
            }
            view.onPointerUp = { [weak self] pt, btn, mods, now in
                self?.withLockedRuntime { rt in rt.pointerUp(at: rt.inputPoint(fromWindow: pt), button: btn, mods: mods, at: now) }
                self?.applyInput()
                self?.macHost?.requestFrame()
            }
            view.onPointerReleaseLost = { [weak self] pt, now in
                self?.withLockedRuntime { rt in rt.pointerReleaseLost(at: rt.inputPoint(fromWindow: pt), at: now) }
                self?.applyInput()
                self?.macHost?.requestFrame()
            }
            view.onWheel = { [weak self] wev, pt, now in
                self?.withLockedRuntime { rt in rt.wheelFromWindow(wev, at: rt.inputPoint(fromWindow: pt), now: now) }
                self?.macHost?.requestFrame()
            }
            view.onMagnify = { [weak self] delta, pt, phase, now in
                self?.withLockedRuntime { rt in
                    let p = rt.inputPoint(fromWindow: pt)
                    _ = rt.magnify(MagnifyEvent(delta: delta, x: p.x, y: p.y, phase: phase), at: p, now: now)
                }
                self?.macHost?.requestFrame()
            }
            view.onRotate = { [weak self] degrees, pt, phase, now in
                self?.withLockedRuntime { rt in
                    let p = rt.inputPoint(fromWindow: pt)
                    _ = rt.rotate(RotateEvent(degrees: degrees, x: p.x, y: p.y, phase: phase), at: p, now: now)
                }
                self?.macHost?.requestFrame()
            }
            view.onSmartMagnify = { [weak self] pt, now in
                self?.withLockedRuntime { rt in
                    _ = rt.smartMagnify(at: rt.inputPoint(fromWindow: pt), now: now)
                }
                self?.macHost?.requestFrame()
            }
            view.onKeyDown = { [weak self] kev, now in
                guard let self else { return false }
                let handled = self.withLockedRuntime { rt in rt.keyDown(kev, at: now) }
                if handled {
                    self.macHost?.requestFrame()
                }
                return handled
            }
            view.onAppearanceChanged = { [weak self] dark in
                self?.setThemeDark(dark)
            }
            view.onAfterFrame = { [weak self] metalView in
                guard let self else { return }
                let dragStart = self.withLockedRuntime { rt in rt.takeDragOutStart() }
                if let dragStart {
                    self.overlayDragOutCoordinator.start(dragStart, in: metalView) { [weak self] outcome in
                        guard let self else { return }
                        let now = metalView.nowSeconds()
                        self.withLockedRuntime { rt in rt.finishDragOut(outcome, at: now) }
                        self.macHost?.requestFrame()
                    }
                }
                if !self.overlayPopupPresenter.isPresenting {
                    let showOpt: PopupShow? = self.withLockedRuntime { rt in
                        while let taken = rt.takePopup() {
                            switch taken {
                            case .failure: continue
                            case .success(let show): return show
                            }
                        }
                        return nil
                    }
                    if let show = showOpt {
                        self.overlayPopupPresenter.present(show, in: metalView) { [weak self] picked in
                            guard let self else { return }
                            self.withLockedRuntime { rt in try? rt.resolvePopup(picked) }
                            self.macHost?.requestFrame()
                        }
                    }
                }
            }
            view.onNeedsResyncGeometry = { [weak self] w, h, scale in
                let changed = self?.withLockedRuntime { rt in
                    let size = Vec2(max(1, w), max(1, h))
                    guard rt.viewport != size || rt.pixelScale != scale else { return false }
                    rt.setViewport(size, pixelScale: max(0.5, scale))
                    return true
                }
                if changed == true { self?.enqueueMacWake(draw: false) }
            }
        }
        self.macHost = host
        return host
    }
    #endif

    public var windowNumber: UInt32? {
        lock.lock()
        defer { lock.unlock() }
        return cachedWindowNumber
    }

    public var capabilities: OverlayCapabilities {
        lock.lock()
        defer { lock.unlock() }
        return cachedCapabilities
    }

    public var captureExclusion: OverlaySupport {
        capabilities.captureExclusion
    }

    public func show() {
        fadeIn(0.0)
    }

    public func hide() {
        fadeOut(0.0)
    }

    public func fadeIn(_ durationSeconds: Double) {
        let dur = max(0.0, durationSeconds)
        lock.lock()
        guard !isClosed else { lock.unlock(); return }
        let wasFading = overlayPresence.isFading
        _ = overlayPresence.step(.show, release: releasePolicy)
        _ = stepOverlayAfterHidden(phase: &afterHiddenPhase, event: .shown)
        isVisible = true
        isFrameless = false
        let settle = !wasFading && !options.animateReveal
        if settle {
            runtime.settleReveal()
        }
        resumeLiveLocked()
        isDirty = true
        isIdle = false
        lock.unlock()

        #if os(macOS)
        runOnMainActor {
            let host = self.makeMacHostIfNeeded()
            host.show(fadeSeconds: dur, settleBeforeReveal: settle)
            self.lock.lock()
            self.surfaceDescription = host.surfaceDescription
            self.cachedWindowNumber = host.windowNumber
            self.cachedCapabilities = host.capabilities
            self.lock.unlock()
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.show(dur))
        #endif
    }

    public func fadeOut(_ durationSeconds: Double, now: Double = Date().timeIntervalSinceReferenceDate) {
        let dur = max(0.0, durationSeconds)
        lock.lock()
        let effects = overlayPresence.step(.hide(fadeSeconds: dur, now: now), release: releasePolicy)
        isVisible = false
        keyHold.step(.release)
        screenTransformStorage = nil
        _ = pointerOwnership.step(.reset)
        if effects.contains(.stopDrawing) || !overlayPresence.isShown {
            runtime.releaseHeldModifiers(at: now)
        }
        var shouldFlushAfterHidden = false
        for effect in effects {
            switch effect {
            case .stopDrawing:
                runtime.setLiveVisible(false)
                isFrameless = true
                isIdle = true
                wakeDeadline = nil
                let ahEffects = stepOverlayAfterHidden(
                    phase: &afterHiddenPhase,
                    event: .hidden(usesSync: false, surfaceDestroyed: false)
                )
                if ahEffects.contains(.wake) { shouldFlushAfterHidden = true }
            case .hideWindow:
                if let deadline = overlayPresence.deadline {
                    wakeDeadline = deadline
                }
            case .releaseGpu:
                break
            }
        }
        lock.unlock()
        if shouldFlushAfterHidden {
            #if os(macOS)
            DispatchQueue.main.async { [weak self] in self?.flushAfterHiddenTurn() }
            #else
            flushAfterHiddenTurn()
            #endif
        }

        #if os(macOS)
        runOnMainActor {
            self.macHost?.hide(fadeSeconds: dur)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.hide(dur))
        if effects.contains(.releaseGpu) { sendDesktop(.release) }
        #endif
    }

    public func advanceDue(at now: Double) {
        lock.lock()
        let effects = overlayPresence.step(.due(now: now), release: releasePolicy)
        for effect in effects {
            switch effect {
            case .stopDrawing:
                runtime.setLiveVisible(false)
                isFrameless = true
                isIdle = true
                wakeDeadline = nil
            case .hideWindow:
                break
            case .releaseGpu:
                break
            }
        }
        lock.unlock()
        #if os(macOS)
        if effects.contains(.releaseGpu) {
            runOnMainActor {
                self.macHost?.releasePanel()
                self.releaseHiddenMasksIfDue()
            }
        }
        #elseif os(Linux) || os(Windows)
        if effects.contains(.releaseGpu) {
            sendDesktop(.release)
            releaseHiddenMasksIfDue()
        }
        #endif
    }

    /// Drops the hidden overlay's glyph masks (atlas pages, glyph cache, shaped runs) together
    /// with its GPU surface unless it is prewarmed (`lifetime.rs::drop_hidden_masks`, `72250ec39`).
    private func releaseHiddenMasksIfDue() {
        lock.withLock {
            guard overlayPresence.masksReleased(releasePolicy, prewarm: options.prewarm) else { return }
            runtime.textSystem.releaseMasks()
        }
    }

    @discardableResult
    public func setOccluded(_ covered: Bool) -> Bool {
        let accepted = lock.withLock { setOccludedLocked(covered) }
        #if os(macOS)
        if accepted { enqueueMacWake(draw: !covered) }
        #endif
        return accepted
    }

    private func setOccludedLocked(_ covered: Bool) -> Bool {
        #if os(macOS)
        let wasCovered = overlayPresence.isOccluded
        #endif
        guard overlayPresence.setOccluded(covered) else { return false }
        #if os(macOS)
        if wasCovered != covered {
            isIdle = true
            runtime.setLiveVisible(!covered)
            if !covered { isDirty = true }
        }
        #endif
        return true
    }

    public func requestKeys() {
        lock.withLock {
            guard !isClosed else { return }
            keyHold = OverlayKeys.nextKeyHold(
                wasHeld: keyHold.isHeld,
                willShow: overlayPresence.isShown,
                policy: options.keyPolicy,
                request: .take
            )
        }
        #if os(macOS)
        runOnMainActor {
            self.macHost?.requestKeys()
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.focus)
        #endif
    }

    /// Releases keyboard focus on a key-taking overlay (`OverlayHandle::release_keys`, `#2210`).
    public func releaseKeys() {
        lock.withLock {
            keyHold.step(.release)
        }
        #if os(macOS)
        runOnMainActor {
            self.macHost?.releaseKeys()
        }
        #endif
    }

    /// Permanently closes this overlay, hiding its surface, dropping queued updates and pending
    /// `afterHidden` callbacks, and rejecting future updates (`OverlayHandle::close`, `#2618`, `#2800`).
    public func close() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        isVisible = false
        isFrameless = true
        isIdle = true
        isDirty = false
        keyHold.step(.release)
        screenTransformStorage = nil
        injectedPointers.clear()
        _ = pointerOwnership.step(.reset)
        _ = stepOverlayAfterHidden(phase: &afterHiddenPhase, event: .cancel)
        afterHiddenCallbacks.removeAll()
        _ = setAvailabilityLocked(.unavailable)
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.releasePanel()
            self.macHost = nil
        }
        #elseif os(Linux) || os(Windows)
        DesktopOverlayRegistry.shared.remove(desktopID)
        #endif
    }

    /// Registers a one-shot callback to run once this overlay has finished hiding (`OverlayHandle::after_hidden`, `#2508`).
    /// Callbacks are dropped unrun if the overlay closes before hiding completes.
    public func afterHidden(_ callback: @escaping @Sendable () -> Void) {
        let shouldRunNow: Bool = lock.withLock {
            guard !isClosed else { return false }
            afterHiddenCallbacks.append(callback)
            let effects = stepOverlayAfterHidden(
                phase: &afterHiddenPhase,
                event: .queued(hidden: !overlayPresence.isDrawing, usesSync: false)
            )
            return effects.contains(.wake)
        }
        if shouldRunNow {
            let flush = { [weak self] in
                self?.flushAfterHiddenTurn()
            }
            #if os(macOS)
            DispatchQueue.main.async { flush() }
            #else
            flush()
            #endif
        }
    }

    /// Advances the `afterHidden` state machine across a turn boundary and runs ready callbacks.
    public func flushAfterHiddenTurn() {
        let callbacks: [@Sendable () -> Void] = lock.withLock {
            guard !isClosed else {
                afterHiddenCallbacks.removeAll()
                return []
            }
            _ = stepOverlayAfterHidden(phase: &afterHiddenPhase, event: .newTurn)
            let effects = stepOverlayAfterHidden(phase: &afterHiddenPhase, event: .aboutToWaitHidden)
            if effects.contains(.runCallbacks) {
                let out = afterHiddenCallbacks
                afterHiddenCallbacks.removeAll()
                return out
            }
            if effects.contains(.dropCallbacks) {
                afterHiddenCallbacks.removeAll()
            }
            return []
        }
        for cb in callbacks { cb() }
    }

    /// Injects a cross-thread pointer event into this overlay (`OverlayHandle::send_pointer`, `#2325`).
    @discardableResult
    public func sendPointer(_ input: OverlayPointerInput) -> Bool {
        let woke: Bool = lock.withLock {
            guard !isClosed else { return false }
            return injectedPointers.push(input)
        }
        if woke {
            #if os(macOS)
            enqueueMacWake(draw: true)
            #elseif os(Linux) || os(Windows)
            sendDesktop(.wake)
            #endif
        }
        return woke
    }

    /// Drains queued injected pointer events and applies ownership filtering into `runtime`.
    @discardableResult
    public func drainInjectedPointers(at now: Double = Date().timeIntervalSinceReferenceDate) -> Int {
        let batch: [OverlayPointerInput] = lock.withLock {
            guard !isClosed else { return [] }
            return injectedPointers.drain()
        }
        var dispatched = 0
        for event in batch {
            let ownEvent: OverlayOwnershipEvent
            switch event {
            case .move: ownEvent = .move(.injected)
            case .down(_, _, let btn, _): ownEvent = .down(source: .injected, button: btn)
            case .up(_, _, let btn, _): ownEvent = .up(source: .injected, button: btn)
            case .wheel: ownEvent = .wheel(.injected)
            case .leave: ownEvent = .leave(.injected)
            case .cancel: ownEvent = .cancel(.injected)
            }
            let effects = lock.withLock { pointerOwnership.step(ownEvent) }
            if effects.contains(.dispatch) {
                dispatched += 1
                withLockedRuntime { rt in
                    switch event {
                    case .move(let x, let y, let mods):
                        rt.pointerMove(to: Vec2(x, y), mods: mods, at: now)
                    case .down(let x, let y, let btn, let mods):
                        rt.pointerDown(at: Vec2(x, y), button: btn, mods: mods, at: now)
                    case .up(let x, let y, let btn, let mods):
                        rt.pointerUp(at: Vec2(x, y), button: btn, mods: mods, at: now)
                    case .wheel(let x, let y, let dx, let dy, let mods):
                        rt.wheelFromWindow(WheelEvent(dx: dx, dy: dy, mods: mods, x: x, y: y), at: Vec2(x, y), now: now)
                    case .leave:
                        rt.pointerExit(at: now)
                    case .cancel:
                        break
                    }
                    isDirty = true
                }
            }
            if effects.contains(.cancelCapture) {
                dispatched += 1
                withLockedRuntime { rt in
                    rt.pointerExit(at: now)
                    isDirty = true
                }
            }
        }
        return dispatched
    }

    /// Publishes the overlay's current physical origin and backing scale (`publish_screen_transform`).
    public func publishScreenTransform(_ transform: ((Int32, Int32), Float)?) {
        lock.withLock { screenTransformStorage = transform }
    }

    /// Converts physical desktop pixels to overlay-local logical points (`OverlayHandle::screen_to_local`, `#2332`).
    public func screenToLocal(_ screenPx: (Int32, Int32)) -> (Float, Float)? {
        let transform = lock.withLock { screenTransformStorage }
        return overlayScreenToLocal(transform: transform, screenPx: screenPx)
    }

    /// Updates this overlay's whole-window backdrop material (`OverlayHandle::set_window_backdrop`).
    public func setWindowBackdrop(_ backdrop: WindowBackdrop) {
        lock.withLock { options.windowBackdrop = backdrop }
    }

    /// Returns a Wayland/X11 activation token exported from this overlay's last input, if any (`#2235`).
    public func activationToken() -> String? {
        lock.withLock { activationTokenStorage }
    }

    /// Sets the overlay's exported activation token (for host/test integration).
    public func setActivationToken(_ token: String?) {
        lock.withLock { activationTokenStorage = token }
    }

    /// Updates `availability` and invokes `onAvailability` only when the value actually changed (`#1978`).
    @discardableResult
    public func setAvailability(_ next: OverlayAvailability) -> Bool {
        lock.withLock { setAvailabilityLocked(next) }
    }

    @discardableResult
    private func setAvailabilityLocked(_ next: OverlayAvailability) -> Bool {
        guard availability != next else { return false }
        availability = next
        if let handler = availabilityHandler {
            var s = runtime.state
            var tx = Tx()
            handler(&s, next, &tx)
            runtime.state = s
            runtime.markNeedsCommit(settle: tx.settleRequested)
            isDirty = true
        }
        return true
    }

    /// Resumes `Live`/`Pixels` wake sampling and marks dirty when pending publications exist (`overlay/lifetime.rs::resume_live`).
    public func resumeLive() {
        lock.lock()
        resumeLiveLocked()
        lock.unlock()
    }

    private func resumeLiveLocked() {
        runtime.setLiveVisible(true)
        if runtime.livePending {
            isDirty = true
        }
    }

    /// Defers input-mode changes while a pointer drag/press is captured, applying on release (`overlay/input.rs::apply_input`).
    public func setInput(_ input: OverlayInput) {
        lock.lock()
        pendingInput = input
        let applied = applyInputLocked()
        lock.unlock()
        #if os(macOS)
        if let (currentPlacement, opts) = applied {
            runOnMainActor {
                self.macHost?.updatePlacement(currentPlacement, options: opts)
            }
        }
        #elseif os(Linux) || os(Windows)
        if applied != nil { sendDesktop(.configure) }
        #endif
    }

    /// Applies any queued input-mode change once the runtime pointer is no longer captured (`overlay/input.rs::apply_input`).
    @discardableResult
    public func applyInput() -> Bool {
        lock.lock()
        let applied = applyInputLocked()
        lock.unlock()
        #if os(macOS)
        if let (currentPlacement, opts) = applied {
            runOnMainActor {
                self.macHost?.updatePlacement(currentPlacement, options: opts)
            }
        }
        #elseif os(Linux) || os(Windows)
        if applied != nil { sendDesktop(.configure) }
        #endif
        return applied != nil
    }

    private func applyInputLocked() -> (OverlayGeometry.Placement, OverlayOptions)? {
        if runtime.pointerCaptured {
            return nil
        }
        #if os(macOS)
        if Thread.isMainThread {
            let captured = MainActor.assumeIsolated { self.macHost?.pointerState.isCaptured ?? false }
            if captured {
                return nil
            }
        }
        #endif
        guard let next = pendingInput else {
            return nil
        }
        pendingInput = nil
        options.input = next
        return (placementSpec, options)
    }

    public func setFollowPointer(_ follow: Bool) {
        lock.lock()
        options.followPointer = follow
        let currentPlacement = placementSpec
        let opts = options
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.updatePlacement(currentPlacement, options: opts)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func setXwaylandInput(_ enabled: Bool) {
        lock.withLock { options.xwaylandInput = enabled }
        #if os(Linux)
        sendDesktop(.configure)
        #endif
    }

    public func refollowPointer() {
        #if os(macOS)
        runOnMainActor {
            self.macHost?.placePanel()
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.refollow)
        #endif
    }

    public func setPlacement(_ placement: OverlayPlacement?) {
        lock.lock()
        options.legacyPlacement = placement
        if let placement {
            options.placement = placement
        }
        let currentPlacement = placementSpec
        let opts = options
        isDirty = true
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.updatePlacement(currentPlacement, options: opts)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func setDisplay(_ display: DisplayTarget) {
        lock.lock()
        options.display = display
        let currentPlacement = placementSpec
        let opts = options
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.updatePlacement(currentPlacement, options: opts)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func setEdge(_ edge: ScreenEdge) {
        lock.lock()
        placementSpec.edge = edge
        options.legacyPlacement = nil
        let currentPlacement = placementSpec
        let opts = options
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.updatePlacement(currentPlacement, options: opts)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func place(edge: ScreenEdge, margin: Float) {
        lock.lock()
        placementSpec.edge = edge
        placementSpec.margin = margin
        options.legacyPlacement = nil
        let currentPlacement = placementSpec
        let opts = options
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.updatePlacement(currentPlacement, options: opts)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func setAlign(_ align: OverlayAlign, inset: Float) {
        lock.lock()
        placementSpec.align = align
        placementSpec.inset = inset
        options.legacyPlacement = nil
        let currentPlacement = placementSpec
        let opts = options
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.updatePlacement(currentPlacement, options: opts)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func resize(_ newSize: Vec2) {
        let clamped = Vec2(max(1, newSize.x), max(1, newSize.y))
        lock.lock()
        size = clamped
        placementSpec.size = clamped
        runtime.viewport = clamped
        isDirty = true
        let currentPlacement = placementSpec
        let opts = options
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.updatePlacement(currentPlacement, options: opts)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func setMacosLevel(_ level: Int) {
        lock.lock()
        options.macosLevel = level
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.setMacosLevel(level)
        }
        #endif
    }

    public func setExcludeFromCapture(_ exclude: Bool) {
        lock.lock()
        options.excludeFromCapture = exclude
        lock.unlock()
        #if os(macOS)
        runOnMainActor {
            self.macHost?.setCaptureExclusion(exclude)
        }
        #elseif os(Linux) || os(Windows)
        sendDesktop(.configure)
        #endif
    }

    public func update(_ body: (inout State) -> Void) {
        lock.lock()
        guard !isClosed else { lock.unlock(); return }
        var s = runtime.state
        body(&s)
        runtime.state = s
        runtime.markNeedsCommit(settle: false)
        isDirty = true
        isIdle = false
        lock.unlock()
        #if os(macOS)
        enqueueMacWake(draw: false)
        #elseif os(Linux) || os(Windows)
        sendDesktop(.wake)
        #endif
    }

    public func updateTx(_ body: (inout State, inout Tx) -> Void) {
        _ = updateIf { state, tx in
            body(&state, &tx)
            return true
        }
    }

    @discardableResult
    public func updateIf(_ body: (inout State, inout Tx) -> Bool) -> Bool {
        lock.lock()
        guard !isClosed else { lock.unlock(); return false }
        var s = runtime.state
        var tx = Tx()
        let changed = body(&s, &tx)
        runtime.state = s
        if changed {
            runtime.markNeedsCommit(settle: tx.settleRequested)
            isDirty = true
            isIdle = false
        }
        if let wake = tx.runtimeActions["wakeAfter"] as? Double {
            wakeDeadline = runtime.currentTime + wake
            #if os(macOS)
            macPollDeadline = CACurrentMediaTime() - macClockOrigin + wake
            #endif
            isIdle = false
        }
        lock.unlock()
        #if os(macOS)
        if changed || tx.runtimeActions["wakeAfter"] != nil { enqueueMacWake(draw: false) }
        #elseif os(Linux) || os(Windows)
        if changed || tx.runtimeActions["wakeAfter"] != nil { sendDesktop(.wake) }
        #endif
        return changed
    }

    public func readState<R>(_ body: (State) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(runtime.state)
    }

    public func setThemeDark(_ dark: Bool) {
        lock.lock()
        if systemDark != dark || runtime.systemDark != dark {
            systemDark = dark
            runtime.systemDark = dark
            isDirty = true
            isIdle = false
        }
        lock.unlock()
        #if os(macOS)
        enqueueMacWake(draw: false)
        #elseif os(Linux) || os(Windows)
        sendDesktop(.wake)
        #endif
    }

    public func setScrollBars(_ prefs: SystemScrollBars) {
        lock.lock()
        if systemScrollBars != prefs {
            systemScrollBars = prefs
            runtime.markNeedsCommit(settle: false)
            isDirty = true
            isIdle = false
        }
        lock.unlock()
        #if os(macOS)
        enqueueMacWake(draw: false)
        #elseif os(Linux) || os(Windows)
        sendDesktop(.wake)
        #endif
    }

    public func setContrast(_ highContrast: Bool) {
        lock.lock()
        if systemContrast != highContrast {
            systemContrast = highContrast
            runtime.markNeedsCommit(settle: false)
            isDirty = true
            isIdle = false
        }
        lock.unlock()
        #if os(macOS)
        enqueueMacWake(draw: false)
        #elseif os(Linux) || os(Windows)
        sendDesktop(.wake)
        #endif
    }

    public func setAccent(_ accent: SystemAccent) {
        lock.lock()
        if runtime.systemAccent() != accent {
            runtime.setSystemAccent(accent)
            runtime.markNeedsCommit(settle: false)
            isDirty = true
            isIdle = false
        }
        lock.unlock()
        #if os(macOS)
        enqueueMacWake(draw: false)
        #elseif os(Linux) || os(Windows)
        sendDesktop(.wake)
        #endif
    }

    public func deliverFocus(_ focused: Bool) {
        lock.lock()
        if !focused {
            runtime.releaseHeldModifiers(at: runtime.currentTime)
        }
        if let focusHandler {
            var s = runtime.state
            var tx = Tx()
            focusHandler(&s, focused, &tx)
            runtime.state = s
            runtime.markNeedsCommit(settle: tx.settleRequested)
            isDirty = true
        }
        lock.unlock()
        #if os(macOS)
        enqueueMacWake(draw: false)
        #endif
    }

    /// Runs the `outside` callback for a caught outside press; hides when it requests `Shell.close`
    /// (`OverlayCore::deliver_outside_press`, `1c21eea40`). Returns whether a callback ran.
    @discardableResult
    public func deliverOutsidePress(_ button: PointerButton) -> Bool {
        lock.lock()
        guard let outsidePressHandler else { lock.unlock(); return false }
        var s = runtime.state
        var tx = Tx()
        outsidePressHandler(&s, button, &tx)
        runtime.state = s
        runtime.markNeedsCommit(settle: tx.settleRequested)
        isDirty = true
        lock.unlock()
        if tx.shellRequest == .close { hide() }
        #if os(macOS)
        enqueueMacWake(draw: false)
        #endif
        return true
    }

    /// Mutates layer-shell `options` under the handle lock and reconfigures the native host
    /// (`set_wayland_layer` / `set_exclusive_zone` / `set_span_edge` / `set_outside`, `ae992b12f`).
    func updateLayerShellOptions(_ body: (inout OverlayOptions) -> Void) {
        lock.lock()
        body(&options)
        isDirty = true
        lock.unlock()
        #if os(Linux)
        sendDesktop(.configure)
        #endif
    }

    /// Evaluates a single frame deterministically at `now` (used both live and in headless tests).
    @discardableResult
    public func present(at now: Double) -> RefScene? {
        lock.lock()
        if let deadline = overlayPresence.deadline, deadline <= now {
            _ = overlayPresence.step(.due(now: now), release: releasePolicy)
        }
        guard overlayPresence.isDrawing else {
            isFrameless = true
            isIdle = true
            lock.unlock()
            return nil
        }
        isFrameless = false
        let (scene, _, _, _) = evaluateStateAndFrameLocked(at: now, forceSettle: false)
        lock.unlock()
        return scene
    }

    #if os(macOS)
    private func nextMacWake(covered: Bool) -> Double? {
        lock.withLock {
            let due = min(macPollDeadline ?? .infinity, runtime.windowWakeDeadline(covered: covered) ?? .infinity)
            return due.isFinite ? due : nil
        }
    }

    private func evaluateMetalFrame(at now: Double, settle: Bool, renderer: MetalRenderer, nativeMaterials: Bool)
        -> (frame: RenderFrame, regions: [MotionRect], isAnimating: Bool) {
        lock.withLock {
            if settle { runtime.settleReveal() }
            let polling = didPollForFrame ? wakeDeadline != nil : pollDesktopFrame(at: now)
            didPollForFrame = false
            runtime.nativeMaterials = nativeMaterials
            let frame = renderer.frame(runtime, at: now)
            materialsHandler?(frame.materials, runtime.pixelScale)
            finishOverlayEvaluation(polling: polling)
            return (frame, runtime.overlayInteractiveRegions(), runtime.isAnimating || compositor?.isAnimating == true)
        }
    }
    #endif

    private func evaluateStateAndFrameLocked(
        at now: Double,
        forceSettle: Bool
    ) -> (scene: RefScene, regions: [MotionRect], isAnimating: Bool, srgbBlend: Bool) {
        if forceSettle {
            runtime.settleReveal()
        }
        let pollAskedNextFrame = pollDesktopFrame(at: now)

        let scene = runtime.frame(at: now)
        finishOverlayEvaluation(polling: pollAskedNextFrame)
        surfaceStats = OverlaySurfaceSnapshot(
            frameCount: surfaceStats.frameCount &+ 1,
            pixelWidth: scene.width,
            pixelHeight: scene.height,
            backingScale: runtime.pixelScale,
            srgbBlend: runtime.srgbBlend,
            isVisible: isVisible,
            isDrawing: overlayPresence.isDrawing,
            isAnimating: runtime.isAnimating
        )
        return (scene, runtime.overlayInteractiveRegions(), runtime.isAnimating, runtime.srgbBlend)
    }

    private func finishOverlayEvaluation(polling: Bool) {
        isDirty = false
        isIdle = !(runtime.isAnimating || compositor?.isAnimating == true || polling)
    }

    private func pollDesktopFrame(at now: Double) -> Bool {
        var pollAskedNextFrame = false
        if let pollHandler {
            var s = runtime.state
            var tx = Tx()
            let changed = pollHandler(&s, now, &tx)
            runtime.state = s
            if changed {
                runtime.markNeedsCommit(settle: tx.settleRequested)
            }
            let deadline = (tx.runtimeActions["wakeAfter"] as? Double).map { now + $0 }
            #if os(macOS)
            macPollDeadline = deadline
            wakeDeadline = overlayPresence.deadline ?? deadline
            #else
            wakeDeadline = deadline
            #endif
            pollAskedNextFrame = deadline != nil
        }
        return pollAskedNextFrame
    }

    #if os(Windows) || os(Linux)
    func desktopPresence() -> OverlayPresence { lock.withLock { overlayPresence } }

    func desktopConfiguration() -> (placement: OverlayGeometry.Placement, options: OverlayOptions, visible: Bool) {
        lock.withLock { (placementSpec, options, isVisible) }
    }

    func desktopRenderFrame(at now: Double, viewport: Vec2, scale: Float, renderer: PortableGLRenderer, prewarm: Bool = false)
        -> (frame: RenderFrame, regions: [MotionRect], isAnimating: Bool, nextWake: Double?)? {
        lock.withLock {
            guard prewarm || overlayPresence.isDrawing && !overlayPresence.isOccluded else { return nil }
            if prewarm { runtime.settleReveal() }
            runtime.setViewport(viewport, pixelScale: scale)
            let polling = pollDesktopFrame(at: now)
            let frame = renderer.frame(runtime, at: now)
            materialsHandler?(frame.materials, runtime.pixelScale)
            finishOverlayEvaluation(polling: polling)
            let next = [wakeDeadline, runtime.nextWakeDeadline(after: now)].compactMap { $0 }.min()
            return (frame, runtime.overlayInteractiveRegions(), runtime.isAnimating || compositor?.isAnimating == true || runtime.hasPendingCommit || runtime.livePending, next)
        }
    }

    func desktopDraw(_ frame: RenderFrame, at time: Double, renderer: PortableGLRenderer) throws {
        try lock.withLock {
            _ = try renderer.draw(frame, compositor: compositor, runtime: runtime, at: time)
        }
    }

    func desktopSubmitted(_ frame: RenderFrame, scale: Float) {
        lock.withLock {
            surfaceStats = OverlaySurfaceSnapshot(frameCount: surfaceStats.frameCount &+ 1,
                pixelWidth: frame.width, pixelHeight: frame.height, backingScale: scale, srgbBlend: runtime.srgbBlend,
                isVisible: isVisible, isDrawing: overlayPresence.isDrawing,
                isAnimating: runtime.isAnimating || compositor?.isAnimating == true)
        }
    }

    #if os(Windows)
    @MainActor func windowsPopups(window: OpaquePointer) -> WindowsPopup<State> {
        WindowsPopup(window: window, runtime: runtime, lock: lock)
    }
    #endif

    func desktopPrewarm(at time: Double, viewport: Vec2, scale: Float, renderer: PortableGLRenderer) throws {
        guard let batch = desktopRenderFrame(at: time, viewport: viewport, scale: scale, renderer: renderer, prewarm: true) else { return }
        try renderer.withOverlayPrewarmTarget(width: batch.frame.width, height: batch.frame.height) {
            try desktopDraw(batch.frame, at: time, renderer: renderer)
        }
    }

    func desktopCreated(windowNumber: UInt32?, capabilities: OverlayCapabilities, description: String) {
        lock.withLock {
            availability = .available
            failure = nil
            cachedWindowNumber = windowNumber
            cachedCapabilities = capabilities
            surfaceDescription = description
        }
        onCreatedHandler?(OverlayCreated(windowNumber: windowNumber, capabilities: capabilities))
    }

    func desktopClosed() {
        lock.withLock { cachedWindowNumber = nil; cachedCapabilities = OverlayCapabilities(); surfaceDescription = nil }
    }

    func desktopCapabilities(_ capabilities: OverlayCapabilities) {
        lock.withLock { cachedCapabilities = capabilities }
    }

    func desktopFailure(_ message: String) {
        lock.withLock { availability = .unavailable; failure = message }
    }
    #endif

    func withLockedRuntime<R>(_ body: (Runtime<State>) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(runtime)
    }

    #if os(macOS)
    private func runOnMainActor(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            Task { @MainActor in work() }
        }
    }
    #endif
}

// MARK: - 12. Web Scene Export (runtime/web/)

/// Serializes a `RefScene` into portable JSON or standalone HTML5 Canvas markup for web showcase targets.
public enum WebSceneExporter {
    public static func exportJSON(scene: RefScene) throws -> Data {
        let prims: [[String: Any]] = scene.primitives.map { p in
            [
                "kind": Int(p.params.y),
                "rect": [p.rect.x, p.rect.y, p.rect.z, p.rect.w],
                "radii": [p.radii.x, p.radii.y, p.radii.z, p.radii.w],
                "fill": [p.fill.x, p.fill.y, p.fill.z, p.fill.w],
                "border": [p.border.x, p.border.y, p.border.z, p.border.w],
                "clip": [p.clip.x, p.clip.y, p.clip.z, p.clip.w],
            ]
        }
        let doc: [String: Any] = [
            "width": scene.width,
            "height": scene.height,
            "primitiveCount": scene.primitives.count,
            "primitives": prims,
        ]
        return try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
    }

    public static func exportHTML(title: String, scene: RefScene) throws -> String {
        let json = String(data: try exportJSON(scene: scene), encoding: .utf8) ?? "{}"
        return """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>\(title)</title></head>
        <body style="margin:0;background:#111;display:grid;place-items:center;min-height:100vh;">
        <canvas id="rune" width="\(scene.width)" height="\(scene.height)"></canvas>
        <script>const RUNE_SCENE = \(json);</script>
        </body>
        </html>
        """
    }
}
