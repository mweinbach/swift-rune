import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif

// iOS `UIPasteboard.generalPasteboard` clipboard backend model (`crates/rune/src/clipboard/ios.rs`,
// upstream 7cc1a5736).
//
// Form preparation (`prepareWrite`, `prepareOffer`), UTI -> MIME mapping (`mapPasteboardTypes`),
// read-back assembly (`assembleContent`) and `changeCount` conversion are pure so tests verify every
// form off-device.
//
// iOS 16+ paste privacy: `revision` reads `UIPasteboard.changeCount` and `availableFormats` reads
// `UIPasteboard.types` — both metadata-only, never triggering the paste permission banner. Contents
// are read only on explicit paste/read requests, and secrets are written with
// `UIPasteboard.OptionsKey.localOnly` + `.expirationDate` so Universal Clipboard never syncs them and
// iOS expires them even while the app is backgrounded.

/// One typed entry placed into a `UIPasteboard` item dictionary (`IosItemValue`).
public enum IOSPasteboardValue: Sendable, Hashable {
    /// Stored as `NSString` (for `public.utf8-plain-text` so `UIPasteboard.string` works cleanly).
    case string(String)
    /// Stored as `NSData` (HTML, RTF, PNG or custom MIME bytes).
    case data(Data)
}

/// Complete, atomic `setItems(_:options:)` write plan for `UIPasteboard.general` (`IosWritePlan`).
public struct IOSPasteboardWritePlan: Sendable, Hashable {
    public var entries: [(type: String, value: IOSPasteboardValue)]
    /// `UIPasteboard.OptionsKey.localOnly = true` (suppresses Universal Clipboard sync).
    public var localOnly: Bool
    /// `UIPasteboard.OptionsKey.expirationDate = Date(timeIntervalSinceNow: secs)`.
    public var expirationSecs: Double?

    public init(entries: [(type: String, value: IOSPasteboardValue)], localOnly: Bool = false, expirationSecs: Double? = nil) {
        self.entries = entries
        self.localOnly = localOnly
        self.expirationSecs = expirationSecs
    }

    public var types: [String] { entries.map(\.type) }

    public static func == (a: Self, b: Self) -> Bool {
        a.localOnly == b.localOnly && a.expirationSecs == b.expirationSecs
            && a.entries.count == b.entries.count
            && zip(a.entries, b.entries).allSatisfy { $0.type == $1.type && $0.value == $1.value }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(localOnly)
        hasher.combine(expirationSecs)
        for e in entries {
            hasher.combine(e.type)
            hasher.combine(e.value)
        }
    }
}

/// Pasteboard contents read back from `UIPasteboard` plus the metadata-only offered MIME list.
public struct IOSPasteboardContent: Sendable, Equatable {
    public var content: ClipboardContent
    /// Canonical MIME types the pasteboard offered (`ClipboardContent::offered_types`).
    public var offeredTypes: [String]

    public init(content: ClipboardContent, offeredTypes: [String] = []) {
        self.content = content
        self.offeredTypes = offeredTypes
    }

    /// Whether the read-back carried plain text (`ClipboardContent::has_plain`).
    public var hasPlain: Bool { !content.text.isEmpty }

    /// Same content with untrusted HTML sanitized (`ClipboardContent::untrusted`).
    public func untrusted() -> IOSPasteboardContent {
        var out = self
        out.content.html = content.html.map(RichClipboardPayload.sanitizeHTML)
        return out
    }
}

public struct IOSPasteboardError: Error, Sendable, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public enum IOSPasteboard {
    public static let utiUTF8PlainText = "public.utf8-plain-text"
    public static let utiHTML = "public.html"
    public static let utiRTF = "public.rtf"
    public static let utiPNG = "public.png"

    public static let mimeTextUTF8 = "text/plain;charset=utf-8"
    public static let mimeTextPlain = "text/plain"
    public static let mimeHTML = "text/html"
    public static let mimeRTF = "text/rtf"
    public static let mimePNG = "image/png"
    public static let mimeURIList = "text/uri-list"

    /// Maximum accepted HTML/RTF payload (4 MiB, `clipboard::html::MAX_RICH_BYTES`).
    public static let maxRichBytes = 4 * 1024 * 1024
    /// Maximum bytes read for one explicitly requested format (`offer::MAX_FORMAT_BYTES`).
    public static let maxFormatBytes = 64 * 1024 * 1024
    /// Maximum PNG bytes accepted from the pasteboard (`MAX_IMAGE_BYTES`).
    public static let maxImageBytes = 64 * 1024 * 1024

    public static let filesUnsupportedError = "iOS clipboard does not support local file paths"

    /// Converts UIKit's signed `changeCount` into a clipboard revision; negative values are invalid.
    public static func revision(changeCount: Int) -> UInt64? {
        changeCount >= 0 ? UInt64(changeCount) : nil
    }

    /// WebKit reads pasteboard HTML without a charset as Latin-1; declare UTF-8 when absent
    /// (matching `clipboard::macos`). Only the first 1024 bytes are searched.
    public static func declareUTF8(_ html: String) -> String {
        let head = Data(html.utf8.prefix(1024))
        if let s = String(data: head, encoding: .isoLatin1), s.range(of: "charset", options: .caseInsensitive) != nil {
            return html
        }
        return "<meta charset=\"utf-8\">" + html
    }

    /// Builds an atomic write plan from a rich payload (`prepare_write`).
    ///
    /// Secrets (`isConcealed`) always write plain text only with `localOnly` and `expirationSecs`
    /// matching `clearAfter`, so no HTML/RTF/image lingers beside a password and Universal Clipboard
    /// never propagates it. A files-only write fails instead of wiping the pasteboard with empty text.
    /// Custom payloads are written in sorted type order (Swift stores them in a dictionary).
    public static func prepareWrite(_ payload: RichClipboardPayload, clearAfter: Double? = nil) -> Result<IOSPasteboardWritePlan, IOSPasteboardError> {
        let content = payload.content
        if payload.isConcealed {
            let expiration = clearAfter.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            return .success(IOSPasteboardWritePlan(entries: [(utiUTF8PlainText, .string(content.text))],
                                                   localOnly: true, expirationSecs: expiration))
        }
        var entries: [(type: String, value: IOSPasteboardValue)] = []
        let image = payload.image ?? content.image
        let hasOtherSupported = content.html != nil || content.rtf != nil || image != nil || !payload.customPayloads.isEmpty
        let files = payload.files.isEmpty ? content.files : payload.files
        if !content.text.isEmpty || (!hasOtherSupported && files.isEmpty) {
            entries.append((utiUTF8PlainText, .string(content.text)))
        }
        if let html = content.html {
            entries.append((utiHTML, .data(Data(declareUTF8(html).utf8))))
        }
        if let rtf = content.rtf {
            entries.append((utiRTF, .data(Data(rtf.utf8))))
        }
        if let image {
            entries.append((utiPNG, .data(image.pngData)))
        }
        for type in payload.customPayloads.keys.sorted() {
            entries.append((type, .data(payload.customPayloads[type]!)))
        }
        if entries.isEmpty { return .failure(IOSPasteboardError(filesUnsupportedError)) }
        return .success(IOSPasteboardWritePlan(entries: entries))
    }

    private static func eq(_ a: String, _ b: String) -> Bool {
        a.caseInsensitiveCompare(b) == .orderedSame
    }

    /// Builds an atomic write plan from an ordered multi-format offer (`prepare_offer`).
    ///
    /// `formats` lists `(mime, bytes)` in offer order; the first plain-text form wins.
    public static func prepareOffer(_ formats: [(mime: String, bytes: Data)], secret: Bool) -> Result<IOSPasteboardWritePlan, IOSPasteboardError> {
        func isText(_ mime: String) -> Bool { eq(mime, mimeTextUTF8) || eq(mime, mimeTextPlain) }
        if secret {
            guard let text = formats.first(where: { isText($0.mime) }).flatMap({ String(data: $0.bytes, encoding: .utf8) }) else {
                return .failure(IOSPasteboardError("secret clipboard offer contained no plain text"))
            }
            return .success(IOSPasteboardWritePlan(entries: [(utiUTF8PlainText, .string(text))], localOnly: true))
        }
        var entries: [(type: String, value: IOSPasteboardValue)] = []
        var wroteText = false
        for (mime, bytes) in formats {
            if isText(mime) {
                if !wroteText, let text = String(data: bytes, encoding: .utf8) {
                    entries.append((utiUTF8PlainText, .string(text)))
                    wroteText = true
                }
            } else if eq(mime, mimeHTML) {
                if let html = String(data: bytes, encoding: .utf8) {
                    entries.append((utiHTML, .data(Data(declareUTF8(html).utf8))))
                }
            } else if eq(mime, mimeRTF) || eq(mime, "application/rtf") {
                entries.append((utiRTF, .data(bytes)))
            } else if eq(mime, mimePNG) {
                entries.append((utiPNG, .data(bytes)))
            } else {
                entries.append((mime, .data(bytes)))
            }
        }
        if entries.isEmpty { return .failure(IOSPasteboardError("clipboard offer contained no writable formats")) }
        return .success(IOSPasteboardWritePlan(entries: entries))
    }

    /// Maps UIKit pasteboard types (UTIs or custom MIME strings) to canonical MIME names, keeping
    /// first-seen order, dropping empty entries and deduplicating (`map_pasteboard_types`).
    public static func mapPasteboardTypes(_ types: [String]) -> [String] {
        var out: [String] = []
        for type in types {
            let mapped: String
            switch type {
            case "public.utf8-plain-text", "public.plain-text", "public.text": mapped = mimeTextUTF8
            case "public.html": mapped = mimeHTML
            case "public.rtf": mapped = mimeRTF
            case "public.png", "public.jpeg", "public.tiff", "public.heic": mapped = mimePNG
            case "public.file-url": mapped = mimeURIList
            default: mapped = type.trimmingCharacters(in: .whitespaces)
            }
            if !mapped.isEmpty, !out.contains(where: { eq($0, mapped) }) { out.append(mapped) }
        }
        return out
    }

    /// Assembles read-back contents, capping HTML/RTF to `maxRichBytes` and validating PNG bytes
    /// through `ClipboardImage.fromPNG` (`assemble_content`).
    public static func assembleContent(text: String?, html: String?, rtf: String?, png: Data?,
                                       offeredTypes: [String] = []) -> IOSPasteboardContent? {
        let html = html.flatMap { !$0.isEmpty && $0.utf8.count <= maxRichBytes ? $0 : nil }
        let rtf = rtf.flatMap { !$0.isEmpty && $0.utf8.count <= maxRichBytes ? $0 : nil }
        let image = png.flatMap(ClipboardImage.fromPNG)
        if text == nil && html == nil && rtf == nil && image == nil { return nil }
        return IOSPasteboardContent(content: ClipboardContent(text ?? "", html: html, rtf: rtf, image: image),
                                    offeredTypes: offeredTypes)
    }

    /// Pasteboard type to read for an explicitly requested MIME (`read_format` fallbacks).
    public static func pasteboardType(forMIME mime: String) -> String? {
        if eq(mime, mimeTextUTF8) || eq(mime, mimeTextPlain) { return utiUTF8PlainText }
        if eq(mime, mimeHTML) { return utiHTML }
        if eq(mime, mimeRTF) || eq(mime, "application/rtf") { return utiRTF }
        if eq(mime, mimePNG) { return utiPNG }
        return nil
    }
}

#if canImport(UIKit) && os(iOS)
/// Non-generic UIKit glue executing `IOSPasteboard` plans against `UIPasteboard.general`.
public enum IOSPasteboardBackend {
    /// Metadata-only revision (`changeCount`; never triggers the iOS 16+ paste banner).
    public static func revision(_ pb: UIPasteboard = .general) -> UInt64? {
        IOSPasteboard.revision(changeCount: pb.changeCount)
    }

    /// Writes `plan` atomically as one pasteboard item with local-only / expiration options.
    public static func write(_ plan: IOSPasteboardWritePlan, to pb: UIPasteboard = .general) {
        var item: [String: Any] = [:]
        for (type, value) in plan.entries {
            switch value {
            case .string(let s): item[type] = s
            case .data(let d): item[type] = d
            }
        }
        var options: [UIPasteboard.OptionsKey: Any] = [:]
        if plan.localOnly { options[.localOnly] = true }
        if let secs = plan.expirationSecs { options[.expirationDate] = Date(timeIntervalSinceNow: secs) }
        pb.setItems(item.isEmpty ? [] : [item], options: options)
    }

    /// Clears the pasteboard (bumps `changeCount`).
    public static func clear(_ pb: UIPasteboard = .general) {
        pb.setItems([], options: [:])
    }

    /// Metadata-only canonical MIME listing (`UIPasteboard.types`).
    public static func availableFormats(_ pb: UIPasteboard = .general) -> [String] {
        IOSPasteboard.mapPasteboardTypes(pb.types)
    }

    static func data(_ pb: UIPasteboard, type: String, max: Int) -> Data? {
        if let data = pb.data(forPasteboardType: type) {
            return !data.isEmpty && data.count <= max ? data : nil
        }
        if let s = pb.value(forPasteboardType: type) as? String {
            let bytes = Data(s.utf8)
            return !bytes.isEmpty && bytes.count <= max ? bytes : nil
        }
        return nil
    }

    static func text(_ pb: UIPasteboard) -> String? {
        if let s = pb.string { return s }
        return data(pb, type: IOSPasteboard.utiUTF8PlainText, max: IOSPasteboard.maxFormatBytes)
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    static func png(_ pb: UIPasteboard) -> Data? {
        if let png = data(pb, type: IOSPasteboard.utiPNG, max: IOSPasteboard.maxImageBytes) { return png }
        guard pb.hasImages, let data = pb.image?.pngData() else { return nil }
        return !data.isEmpty && data.count <= IOSPasteboard.maxImageBytes ? data : nil
    }

    /// Explicit paste/read: reads contents (may show the iOS 16+ paste banner).
    public static func content(_ pb: UIPasteboard = .general, all: Bool) -> IOSPasteboardContent? {
        let html = data(pb, type: IOSPasteboard.utiHTML, max: IOSPasteboard.maxRichBytes)
            .map { String(decoding: $0, as: UTF8.self) }
        let rtf = data(pb, type: IOSPasteboard.utiRTF, max: IOSPasteboard.maxRichBytes)
            .map { String(decoding: $0, as: UTF8.self) }
        return IOSPasteboard.assembleContent(text: text(pb), html: html, rtf: rtf, png: all ? png(pb) : nil,
                                             offeredTypes: all ? availableFormats(pb) : [])
    }

    /// Explicit read of one MIME format with standard-type fallbacks (`read_format`).
    public static func readFormat(_ mime: String, from pb: UIPasteboard = .general) -> Data? {
        if let exact = data(pb, type: mime, max: IOSPasteboard.maxFormatBytes) { return exact }
        switch IOSPasteboard.pasteboardType(forMIME: mime) {
        case IOSPasteboard.utiUTF8PlainText?: return text(pb).map { Data($0.utf8) }
        case IOSPasteboard.utiPNG?: return png(pb)
        case let type?: return data(pb, type: type, max: IOSPasteboard.maxFormatBytes)
        case nil: return nil
        }
    }
}
#endif
