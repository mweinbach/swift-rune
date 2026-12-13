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
public enum ClipboardMIME {
    public static let textUTF8 = "text/plain;charset=utf-8"
    public static let textPlain = "text/plain"
    public static let html = "text/html"
    public static let rtf = "text/rtf"
    public static let png = "image/png"
    public static let uriList = "text/uri-list"
    public static let utiURL = "public.url"
    public static let utiURLName = "public.url-name"

    /// Image types map to the PNG bytes produced by the pasteboard decoder.
    /// Unknown UTIs remain available to callers as custom types.
    public static func appleUTIToMIME(_ uti: String) -> String {
        switch uti {
        case "public.utf8-plain-text", "public.plain-text", "public.text": textUTF8
        case "public.html": html
        case "public.rtf": rtf
        case "public.png", "public.jpeg", "public.heic", "com.compuserve.gif", "public.tiff": png
        case "public.file-url", utiURL: uriList
        default: uti
        }
    }

    public static let passwordHint = "x-kde-passwordManagerHint"
    public static let textAliases = [textUTF8, "UTF8_STRING", textPlain, "STRING", "TEXT"]

    private static func trimmed(_ input: Substring) -> Substring {
        var text = input
        while let c = text.first, c.isASCII && c.isWhitespace { text.removeFirst() }
        while let c = text.last, c.isASCII && c.isWhitespace { text.removeLast() }
        return text
    }

    /// The media type alone, trimming ASCII whitespace around it.
    public static func mediaType(_ mime: String) -> String {
        String(trimmed(mime.prefix { $0 != ";" }))
    }

    /// RFC 2045 charset parameter, retaining the sender's case. The first
    /// declaration wins, including when a later declaration contradicts it.
    public static func charset(_ mime: String) -> String? {
        // A semicolon in a quoted parameter belongs to that parameter,
        // including one following an escaped quote.
        let bytes = mime.utf8
        guard let separator = bytes.firstIndex(of: 59) else { return nil }
        enum ParameterState { case key, valueStart, unquoted, quoted, escaped }
        var state = ParameterState.key
        var start = bytes.index(after: separator)
        var equal: String.Index?
        var index = start
        while true {
            let atEnd = index == bytes.endIndex
            let byte: UInt8 = atEnd ? 0 : bytes[index]
            if atEnd || (byte == 59 && state != .quoted && state != .escaped) {
                if let equal, trimmed(mime[start..<equal]).lowercased() == "charset" {
                    var value = trimmed(mime[bytes.index(after: equal)..<index])
                    if value.count >= 2 && value.first == "\"" && value.last == "\"" {
                        value = value.dropFirst().dropLast()
                    }
                    return String(value)
                }
                if atEnd { break }
                start = bytes.index(after: index)
                equal = nil
                state = .key
            } else {
                switch state {
                case .key where byte == 61: equal = index; state = .valueStart
                case .valueStart where byte == 34: state = .quoted
                case .valueStart where byte != 32 && !(9...13).contains(byte): state = .unquoted
                case .quoted where byte == 92: state = .escaped
                case .quoted where byte == 34: state = .unquoted
                case .escaped: state = .quoted
                default: break
                }
            }
            bytes.formIndex(after: &index)
        }
        return nil
    }

    /// X11 text atoms, unqualified plain text and UTF-8 all share the same
    /// decoding path. Other explicit charsets remain separate custom forms.
    public static func isPlainText(_ mime: String) -> Bool {
        switch trimmed(mime[...]).lowercased() {
        case "utf8_string", "string", "text": return true
        default: return mediaType(mime).lowercased() == textPlain && (charset(mime)?.lowercased() ?? "utf-8") == "utf-8"
        }
    }

    public static func isUTF8Text(_ mime: String) -> Bool {
        mediaType(mime).lowercased() == textPlain && charset(mime)?.lowercased() == "utf-8"
    }

    /// The exact spelling wins. For a text request prefer UTF-8, then X11's
    /// text targets in their established order, then a charset-free fallback.
    public static func match<S: Sequence>(_ offered: S, _ requested: String) -> String? where S.Element == String {
        let plain = isPlainText(requested)
        var best: String?
        var priority = Int.max
        for mime in offered {
            if mime == requested { return mime }
            guard plain else { continue }
            let rank: Int
            if isUTF8Text(mime) {
                rank = 0
            } else if let index = textAliases.indices.dropFirst().first(where: {
                mime.caseInsensitiveCompare(textAliases[$0]) == .orderedSame
            }) {
                rank = index
            } else if mediaType(mime).lowercased() == textPlain && charset(mime) == nil {
                rank = textAliases.count
            } else {
                continue
            }
            if rank < priority { priority = rank; best = mime }
        }
        return best
    }

    /// Drops empty and repeated names, keeping first-seen order.
    public static func normalize<S: Sequence>(_ raw: S) -> [String] where S.Element == String {
        var seen = Set<String>()
        return raw.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Decodes a PRIMARY text selection, replacing malformed UTF-8.
    public static func decodePrimaryText(_ bytes: Data) -> String? {
        bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
    }

    public static func uriList(from files: [URL]) -> Data {
        ClipboardURIList.encode(files: files)
    }

    public static func parseURIList(_ bytes: Data) -> [URL] {
        ClipboardURIList.parseFileURLs(bytes)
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
    public private(set) var urlTitle: String?
    #if os(Linux)
    internal var hasLazyEntries: Bool {
        entries.contains { if case .lazy = $0.payload { return true }; return false }
    }
    internal var eagerOnly: ClipboardOffer {
        var copy = self
        copy.entries.removeAll { if case .lazy = $0.payload { return true }; return false }
        return copy
    }
    #endif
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

    /// A link uses URI list bytes and offers text fallback when one has not already been supplied.
    public func url(_ url: String) -> Self { addingURL(url, title: nil) }

    public func urlWithTitle(_ url: String, title: String) -> Self { addingURL(url, title: title) }

    private func addingURL(_ url: String, title: String?) -> Self {
        guard let clean = ClipboardURIList.sanitizeURL(url), let bytes = ClipboardURIList.encodeURL(clean) else {
            return self
        }
        var copy = self
        copy.insert(ClipboardMIME.uriList, .eager(bytes))
        copy.urlTitle = title.flatMap(ClipboardURIList.sanitizeURLTitle)
        if !copy.entries.contains(where: { ClipboardMIME.isPlainText($0.mime) }) {
            let text = Data(clean.utf8)
            copy.insert(ClipboardMIME.textUTF8, .eager(text))
            copy.insert(ClipboardMIME.textPlain, .eager(text))
        }
        return copy
    }

    /// Collapse parameterized built-ins to the first available native format.
    /// Carry payloads through without evaluating lazy providers during mapping.
    func windowsProjection() -> Self {
        var result = Self()
        for entry in entries {
            let type = ClipboardMIME.nativeType(entry.mime)
            if !result.hasMIME(type) { result.insert(type, entry.payload) }
        }
        result.urlTitle = urlTitle
        result.lostNotice = lostNotice
        return result
    }

    /// Pack all forms into one offer. Explicit custom MIME types take precedence over derived forms.
    public static func fromContent(_ content: ClipboardContent) -> ClipboardOffer {
        var offer = ClipboardOffer()
        for (mime, bytes) in content.customTypes { offer.insert(mime, .eager(bytes)) }
        if !content.files.isEmpty && !offer.hasMIME(ClipboardMIME.uriList) {
            let bytes = ClipboardMIME.uriList(from: content.files)
            if !bytes.isEmpty { offer.insert(ClipboardMIME.uriList, .eager(bytes)) }
        }
        if content.files.isEmpty, let url = content.url {
            if !offer.hasMIME(ClipboardMIME.uriList), let bytes = ClipboardURIList.encodeURL(url) {
                offer.insert(ClipboardMIME.uriList, .eager(bytes))
            }
            offer.urlTitle = content.urlTitle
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
        let text = content.text.isEmpty ? (content.url ?? "") : content.text
        if !text.isEmpty || offer.isEmpty {
            let shared = Data(text.utf8)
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
        guard let matched = ClipboardMIME.match(entries.lazy.map(\.mime), mime) else { return nil }
        return entries.first(where: { $0.mime == matched })?.payload.resolve()
    }

    /// Plain UTF-8 text if any plain text form is present (`resolve_text`).
    public func resolveText() -> String? {
        resolve(ClipboardMIME.textUTF8).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Fires the ownership-loss callback if armed (`fire_lost`).
    internal func fireLost() { lostNotice?.fire() }

    /// A `ClipboardContent` projection of this offer for platforms and memory clipboards that
    /// inspect standard forms beside custom MIME types (`to_content`).
    public func toContent() -> ClipboardContent {
        let text = resolveText()
        var content = ClipboardContent(text ?? "")
        if let html = resolve(ClipboardMIME.html).flatMap({ String(data: $0, encoding: .utf8) }) { content.html = html }
        if let rtf = resolve(ClipboardMIME.rtf).flatMap({ String(data: $0, encoding: .utf8) }) { content.rtf = rtf }
        if let png = resolve(ClipboardMIME.png).flatMap(ClipboardImage.fromPNG) { content.image = png }
        if let uris = resolve(ClipboardMIME.uriList) {
            let files = ClipboardMIME.parseURIList(uris)
            if !files.isEmpty { content.files = files }
            if let url = ClipboardURIList.parseFirstURL(uris) {
                content = content.addingURL(url, title: urlTitle, textFallback: false)
            }
        }
        for entry in entries {
            let standard = ClipboardMIME.isPlainText(entry.mime) || entry.mime == ClipboardMIME.html
                || entry.mime == ClipboardMIME.rtf || entry.mime == ClipboardMIME.png || entry.mime == ClipboardMIME.uriList
            if !standard, let bytes = entry.payload.resolve() {
                content = content.withType(entry.mime, bytes)
            }
        }
        content.offeredTypes = formats
        content.offeredOnly = text == nil && !content.isRich && !entries.isEmpty
        return content
    }

    /// Same formats in the same order with the same payloads (lazy providers and loss notices by identity).
    public static func == (a: ClipboardOffer, b: ClipboardOffer) -> Bool {
        a.entries.count == b.entries.count
            && zip(a.entries, b.entries).allSatisfy { $0.mime == $1.mime && $0.payload == $1.payload }
            && a.lostNotice === b.lostNotice && a.urlTitle == b.urlTitle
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
