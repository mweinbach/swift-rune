import Foundation

// MARK: - Multi-format clipboard offers (`crates/rune/src/clipboard/offer.rs`, upstream cf4c3dd10 + c8d492dda)
//
// `ClipboardOffer` carries several MIME representations in one atomic copy, with optional lazy
// providers and an ownership-loss notice, plus the cross-platform MIME / URI-list helpers the
// backends share.

/// Which X11 / Wayland selection a clipboard read targets (`offer::SelectionKind`).
internal enum ClipboardSelectionKind: Sendable, Equatable {
    case clipboard
    case primary
}

/// MIME names and helpers shared by every clipboard backend (`offer.rs` `MIME_*`, `is_plain_text_mime`,
/// `match_mime`, `normalize_offered_types`, `uri_list_from_paths`, `parse_uri_list_paths`).
internal enum ClipboardMIME {
    static let textUTF8 = "text/plain;charset=utf-8"
    static let textPlain = "text/plain"
    static let html = "text/html"
    static let rtf = "text/rtf"
    static let png = "image/png"
    static let uriList = "text/uri-list"
    static let passwordHint = "x-kde-passwordManagerHint"

    /// Whether `mime` represents a plain UTF-8 / text clipboard format (`is_plain_text_mime`).
    static func isPlainText(_ mime: String) -> Bool {
        mime.caseInsensitiveCompare(textUTF8) == .orderedSame
            || mime.caseInsensitiveCompare(textPlain) == .orderedSame
            || mime == "UTF8_STRING" || mime == "STRING" || mime == "TEXT"
    }

    /// `text/plain` with a `charset=utf-8` parameter, in any spacing or quoting (`is_utf8_text_mime`).
    static func isUTF8Text(_ mime: String) -> Bool {
        let parts = mime.split(separator: ";", omittingEmptySubsequences: false)
        guard let base = parts.first,
              base.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(textPlain) == .orderedSame else {
            return false
        }
        return parts.dropFirst().contains { part in
            guard let eq = part.firstIndex(of: "=") else { return false }
            let key = part[..<eq].trimmingCharacters(in: .whitespaces)
            var value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            return key.caseInsensitiveCompare("charset") == .orderedSame
                && value.caseInsensitiveCompare("utf-8") == .orderedSame
        }
    }

    /// Chooses the best advertised MIME type from `offered` for `requested` (`match_mime`).
    ///
    /// An exact match wins first. A plain text request falls back through the UTF-8 text aliases
    /// (`text/plain;charset=utf-8`, `UTF8_STRING`, `text/plain`, `STRING`, `TEXT`).
    static func match(_ offered: [String], _ requested: String) -> String? {
        if let exact = offered.first(where: { $0 == requested }) { return exact }
        guard isPlainText(requested) else { return nil }
        if let found = offered.first(where: { $0.caseInsensitiveCompare(textUTF8) == .orderedSame || isUTF8Text($0) }) {
            return found
        }
        for pref in ["UTF8_STRING", textPlain, "STRING", "TEXT"] {
            if let found = offered.first(where: { $0.caseInsensitiveCompare(pref) == .orderedSame }) { return found }
        }
        return nil
    }

    /// Drops empty and repeated names, keeping first-seen order (`normalize_offered_types`).
    static func normalize<S: Sequence>(_ raw: S) -> [String] where S.Element == String {
        var out: [String] = []
        for mime in raw where !mime.isEmpty && !out.contains(mime) { out.append(mime) }
        return out
    }

    /// Raw primary-selection bytes as UTF-8 text (lossily if needed); `nil` when empty
    /// (`decode_primary_text`).
    static func decodePrimaryText(_ bytes: Data) -> String? {
        guard !bytes.isEmpty else { return nil }
        let text = String(decoding: bytes, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    /// Encodes absolute file paths as an RFC 2483 `text/uri-list` (`file://...\r\n`)
    /// (`uri_list_from_paths`). Non-file URLs and paths holding NUL are skipped.
    static func uriList(from files: [URL]) -> Data {
        let hex = Array("0123456789ABCDEF".utf8)
        var out = Data()
        for url in files where url.isFileURL {
            var path = url.path(percentEncoded: false)
            #if os(Windows)
            path = path.replacingOccurrences(of: "\\", with: "/")
            #endif
            if !path.hasPrefix("/") { path = "/" + path }
            let raw = Array(path.utf8)
            if raw.isEmpty || raw.contains(0) { continue }
            out.append(contentsOf: Array("file://".utf8))
            for b in raw {
                let unreserved = (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                    || b == UInt8(ascii: "/") || b == UInt8(ascii: "-") || b == UInt8(ascii: ".")
                    || b == UInt8(ascii: "_") || b == UInt8(ascii: "~") || b == UInt8(ascii: ":")
                if unreserved {
                    out.append(b)
                } else {
                    out.append(UInt8(ascii: "%"))
                    out.append(hex[Int(b >> 4)])
                    out.append(hex[Int(b & 0x0F)])
                }
            }
            out.append(contentsOf: [0x0D, 0x0A])
        }
        return out
    }

    /// Parses an RFC 2483 `text/uri-list` into local file URLs (`parse_uri_list_paths`): comments,
    /// blank lines, non-`file://` and remote-host entries are skipped.
    static func parseURIList(_ bytes: Data) -> [URL] {
        guard let text = String(data: bytes, encoding: .utf8) else { return [] }
        var out: [URL] = []
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard line.hasPrefix("file://") else { continue }
            let rest = line.dropFirst("file://".count)
            let pathPart: Substring
            if rest.hasPrefix("localhost/") {
                pathPart = rest.dropFirst("localhost".count)
            } else if rest.hasPrefix("/") {
                pathPart = rest
            } else {
                continue
            }
            let decoded = percentDecode(pathPart)
            if decoded.contains(0) { continue }
            #if os(Windows)
            guard var s = String(bytes: decoded, encoding: .utf8) else { continue }
            if s.utf8.count > 2, Array(s.utf8)[2] == UInt8(ascii: ":"), s.hasPrefix("/") { s.removeFirst() }
            out.append(URL(fileURLWithPath: s))
            #else
            let path = decoded.withUnsafeBufferPointer { buffer in
                buffer.withMemoryRebound(to: CChar.self) {
                    FileManager.default.string(withFileSystemRepresentation: $0.baseAddress!, length: $0.count)
                }
            }
            out.append(URL(fileURLWithPath: path))
            #endif
        }
        return out
    }

    private static func percentDecode(_ s: Substring) -> [UInt8] {
        let bytes = Array(s.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        func hexVal(_ b: UInt8) -> UInt8? {
            switch b {
            case 0x30...0x39: return b - 0x30
            case 0x61...0x66: return b - 0x61 + 10
            case 0x41...0x46: return b - 0x41 + 10
            default: return nil
            }
        }
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%"), i + 2 < bytes.count,
               let hi = hexVal(bytes[i + 1]), let lo = hexVal(bytes[i + 2]) {
                out.append((hi << 4) | lo)
                i += 3
                continue
            }
            out.append(bytes[i])
            i += 1
        }
        return out
    }
}

/// One-shot callback invoked at most once when another application claims the clipboard, a newer
/// copy supersedes the offer, or the write fails to take ownership (`offer::LostNotice`).
internal final class ClipboardLostNotice: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable () -> Void)?

    init(_ callback: @escaping @Sendable () -> Void) { self.callback = callback }

    /// Runs the callback at most once.
    func fire() {
        let f = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { callback = nil }
            return callback
        }
        f?()
    }

    var isArmed: Bool { lock.withLock { callback != nil } }
}

/// A lazy MIME provider, compared by identity.
internal final class ClipboardLazyProvider: Sendable {
    let provide: @Sendable () -> Data?
    init(_ provide: @escaping @Sendable () -> Data?) { self.provide = provide }
}

/// Identity shared by an offer and every copy built from it, so a repeated write of the same offer
/// (for example the macOS host mirroring the runtime's own copy) does not count as losing it.
internal final class ClipboardOfferToken: Sendable {}

/// A multi-format clipboard offer carrying several MIME representations in one atomic copy, with
/// optional lazy providers and an ownership-loss notice (`rune::ClipboardOffer`).
///
/// Use this when one copy needs custom MIME types (such as `x-special/gnome-copied-files`,
/// `application/x-kde-cutselection`, or an app-defined `application/x-*` format) alongside plain
/// text, HTML, images, or file URIs, or when large payloads should be generated lazily on paste and
/// dropped once another application takes the clipboard.
///
/// Its description never includes payload bytes.
///
/// ```swift
/// let offer = ClipboardOffer()
///     .mime("text/uri-list", Data("file:///tmp/a.txt\r\n".utf8))
///     .mime("x-special/gnome-copied-files", Data("cut\nfile:///tmp/a.txt".utf8))
///     .text("/tmp/a.txt")
/// offer.formats[0] // "text/uri-list"
/// ```
public struct ClipboardOffer: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Maximum payload size accepted when reading or writing a single custom clipboard MIME format
    /// (32 MiB, `rune::MAX_FORMAT_BYTES`).
    public static let maxFormatBytes = 32 * 1024 * 1024

    /// Whether `mime` is a valid, safe MIME type identifier for clipboard offers and queries
    /// (`rune::is_valid_mime`): non-empty, at most 255 bytes, printable ASCII without whitespace,
    /// NUL or control characters.
    public static func isValidMIME(_ mime: String) -> Bool {
        let bytes = mime.utf8
        return !bytes.isEmpty && bytes.count <= 255 && bytes.allSatisfy { $0 > 0x20 && $0 < 0x7F }
    }

    internal enum Payload: Sendable {
        case eager(Data)
        case lazy(ClipboardLazyProvider)

        /// The bytes, running a lazy provider (`OfferData::resolve`). Swift cannot isolate a trapping
        /// provider as Rust isolates a panic, so providers should return `nil` on failure instead.
        func resolve() -> Data? {
            switch self {
            case .eager(let bytes): return bytes
            case .lazy(let provider):
                guard let bytes = provider.provide(), bytes.count <= ClipboardOffer.maxFormatBytes else { return nil }
                return bytes
            }
        }

        static func == (a: Payload, b: Payload) -> Bool {
            switch (a, b) {
            case (.eager(let x), .eager(let y)): return x == y
            case (.lazy(let x), .lazy(let y)): return x === y
            default: return false
            }
        }
    }

    internal struct Entry: Sendable {
        var mime: String
        var payload: Payload
    }

    internal private(set) var entries: [Entry] = []
    internal private(set) var lostNotice: ClipboardLostNotice?
    internal let token = ClipboardOfferToken()

    /// Creates an empty multi-format clipboard offer.
    public init() {}

    private mutating func insert(_ mime: String, _ payload: Payload) {
        guard Self.isValidMIME(mime) else { return }
        if let i = entries.firstIndex(where: { $0.mime == mime }) {
            entries[i].payload = payload
        } else {
            entries.append(Entry(mime: mime, payload: payload))
        }
    }

    /// Adds or replaces an eager MIME form in insertion order. Invalid MIME names and payloads over
    /// `maxFormatBytes` are ignored (`ClipboardOffer::mime`).
    public func mime(_ mime: String, _ bytes: Data) -> ClipboardOffer {
        var copy = self
        if bytes.count <= Self.maxFormatBytes { copy.insert(mime, .eager(bytes)) }
        return copy
    }

    /// Adds or replaces a lazy MIME form whose bytes are generated when a pasting application asks
    /// for `mime` (`ClipboardOffer::mime_lazy`). Rune's native backends (macOS, Windows, and the
    /// GTK/Wayland services in `CRuneDesktopServices`) all take data at copy time, so `provider`
    /// runs during the copy write there; memory clipboards and `resolve(_:)` run it on demand.
    public func mimeLazy(_ mime: String, _ provider: @escaping @Sendable () -> Data?) -> ClipboardOffer {
        var copy = self
        copy.insert(mime, .lazy(ClipboardLazyProvider(provider)))
        return copy
    }

    /// Adds plain UTF-8 text (`text/plain;charset=utf-8` and `text/plain`) sharing one buffer.
    public func text(_ text: String) -> ClipboardOffer {
        var copy = self
        let shared = Data(text.utf8)
        if shared.count <= Self.maxFormatBytes {
            copy.insert(ClipboardMIME.textUTF8, .eager(shared))
            copy.insert(ClipboardMIME.textPlain, .eager(shared))
        }
        return copy
    }

    /// Adds an HTML form (`text/html`).
    public func html(_ html: String) -> ClipboardOffer { mime(ClipboardMIME.html, Data(html.utf8)) }

    /// Adds an RTF form (`text/rtf`).
    public func rtf(_ rtf: String) -> ClipboardOffer { mime(ClipboardMIME.rtf, Data(rtf.utf8)) }

    /// Adds a PNG image form (`image/png`).
    public func image(_ image: ClipboardImage) -> ClipboardOffer { mime(ClipboardMIME.png, image.pngData) }

    /// Adds a `text/uri-list` form encoded from absolute file URLs.
    public func files(_ files: [URL]) -> ClipboardOffer {
        let bytes = ClipboardMIME.uriList(from: files)
        return bytes.isEmpty ? self : mime(ClipboardMIME.uriList, bytes)
    }

    /// Packs every form in `content` (custom MIME types, files, image, HTML, RTF, and plain text)
    /// into one offer. Explicit custom MIME types keep precedence over derived forms
    /// (`ClipboardOffer::from_content`).
    public static func fromContent(_ content: ClipboardContent) -> ClipboardOffer {
        var offer = ClipboardOffer()
        for (mime, bytes) in content.customTypes { offer.insert(mime, .eager(bytes)) }
        if !content.files.isEmpty && !offer.hasMIME(ClipboardMIME.uriList) {
            let bytes = ClipboardMIME.uriList(from: content.files)
            if !bytes.isEmpty { offer.insert(ClipboardMIME.uriList, .eager(bytes)) }
        }
        if let image = content.image, !offer.hasMIME(ClipboardMIME.png) {
            offer.insert(ClipboardMIME.png, .eager(image.pngData))
        }
        if let html = content.html, !offer.hasMIME(ClipboardMIME.html) {
            offer.insert(ClipboardMIME.html, .eager(Data(html.utf8)))
        }
        if let rtf = content.rtf, !offer.hasMIME(ClipboardMIME.rtf) {
            offer.insert(ClipboardMIME.rtf, .eager(Data(rtf.utf8)))
        }
        if !content.text.isEmpty || offer.isEmpty {
            let shared = Data(content.text.utf8)
            if !offer.hasMIME(ClipboardMIME.textUTF8) { offer.insert(ClipboardMIME.textUTF8, .eager(shared)) }
            if !offer.hasMIME(ClipboardMIME.textPlain) { offer.insert(ClipboardMIME.textPlain, .eager(shared)) }
        }
        return offer
    }

    /// Registers a one-shot callback invoked when another application claims the clipboard, when a
    /// newer copy replaces this offer, or if the clipboard write fails to take ownership
    /// (`ClipboardOffer::on_lost`). Rune notices the loss on its next clipboard access, on the next
    /// copy or clear, and on macOS, Windows and Linux from a change-count watch while armed.
    public func onLost(_ f: @escaping @Sendable () -> Void) -> ClipboardOffer {
        var copy = self
        copy.lostNotice = ClipboardLostNotice(f)
        return copy
    }

    /// MIME types offered, in insertion order.
    public var formats: [String] { entries.map(\.mime) }

    /// Whether no MIME formats have been added to this offer.
    public var isEmpty: Bool { entries.isEmpty }

    /// Whether this offer explicitly includes `mime`.
    public func hasMIME(_ mime: String) -> Bool { entries.contains { $0.mime == mime } }

    /// Resolves the payload bytes for `mime`, running a lazy provider if needed. A plain text request
    /// falls back between `text/plain;charset=utf-8`, `text/plain`, and X11 `UTF8_STRING` / `STRING`
    /// (`ClipboardOffer::resolve`).
    public func resolve(_ mime: String) -> Data? {
        if let entry = entries.first(where: { $0.mime == mime }) { return entry.payload.resolve() }
        if ClipboardMIME.isPlainText(mime) {
            for candidate in [ClipboardMIME.textUTF8, ClipboardMIME.textPlain] {
                if let entry = entries.first(where: { $0.mime.caseInsensitiveCompare(candidate) == .orderedSame }) {
                    return entry.payload.resolve()
                }
            }
        }
        return nil
    }

    /// Plain UTF-8 text if any plain text form is present (`resolve_text`).
    internal func resolveText() -> String? {
        resolve(ClipboardMIME.textUTF8).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Fires the ownership-loss callback if armed (`fire_lost`).
    internal func fireLost() { lostNotice?.fire() }

    /// A `ClipboardContent` projection of this offer for platforms and memory clipboards that
    /// inspect standard forms beside custom MIME types (`to_content`).
    internal func toContent() -> ClipboardContent {
        var content = ClipboardContent(resolveText() ?? "")
        if let html = resolve(ClipboardMIME.html).flatMap({ String(data: $0, encoding: .utf8) }) { content.html = html }
        if let rtf = resolve(ClipboardMIME.rtf).flatMap({ String(data: $0, encoding: .utf8) }) { content.rtf = rtf }
        if let png = resolve(ClipboardMIME.png).flatMap(ClipboardImage.fromPNG) { content.image = png }
        if let uris = resolve(ClipboardMIME.uriList) {
            let files = ClipboardMIME.parseURIList(uris)
            if !files.isEmpty { content.files = files }
        }
        for entry in entries {
            let standard = ClipboardMIME.isPlainText(entry.mime) || entry.mime == ClipboardMIME.html
                || entry.mime == ClipboardMIME.rtf || entry.mime == ClipboardMIME.png || entry.mime == ClipboardMIME.uriList
            if !standard, let bytes = entry.payload.resolve() {
                content = content.withType(entry.mime, bytes)
            }
        }
        content.offeredTypes = formats
        return content
    }

    /// Same formats in the same order with the same payloads (lazy providers and loss notices by identity).
    public static func == (a: ClipboardOffer, b: ClipboardOffer) -> Bool {
        a.entries.count == b.entries.count
            && zip(a.entries, b.entries).allSatisfy { $0.mime == $1.mime && $0.payload == $1.payload }
            && a.lostNotice === b.lostNotice
    }

    public var description: String { "ClipboardOffer(formats: \(formats), hasOnLost: \(lostNotice != nil))" }
    public var debugDescription: String { description }
}

extension ClipboardContent {
    /// Adds or replaces an arbitrary MIME type (for example `x-special/gnome-copied-files` or
    /// `application/x-my-app`) written beside the other forms in one copy
    /// (`ClipboardContent::with_type`). Invalid MIME names and payloads over
    /// `ClipboardOffer.maxFormatBytes` are ignored.
    public func withType(_ mime: String, _ bytes: Data) -> ClipboardContent {
        guard ClipboardOffer.isValidMIME(mime), bytes.count <= ClipboardOffer.maxFormatBytes else { return self }
        var copy = self
        if let i = copy.customTypes.firstIndex(where: { $0.mime == mime }) {
            copy.customTypes[i].bytes = bytes
        } else {
            copy.customTypes.append((mime: mime, bytes: bytes))
        }
        return copy
    }

    /// Raw bytes for a custom MIME type stored on this content, if present (`custom_type`).
    public func customType(_ mime: String) -> Data? {
        customTypes.first(where: { $0.mime == mime })?.bytes
    }
}
