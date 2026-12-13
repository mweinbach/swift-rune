import Foundation

/// Images supplied by a keyboard use the active paste callback, bypassing
/// the clipboard. A failed read or a declined callback is a failed commit.
public enum AndroidCommitContent {
    public static let supportedMIMETypes = ["image/png", "image/jpeg", "image/gif", "image/webp"]
    public static let maxContentBytes = 25 * 1024 * 1024

    public static func canonicalMIME(_ raw: String) -> String? {
        let base = String(raw.prefix { $0 != ";" }).trimmingCharacters(in: .whitespacesAndNewlines)
        guard base.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let mime = base.lowercased()
        if mime == "image/jpg" { return "image/jpeg" }
        return supportedMIMETypes.contains(mime) ? mime : nil
    }

    public static func buildClipboardContent(_ mime: String, bytes: Data, linkURI: String? = nil) -> ClipboardContent? {
        guard let canonical = canonicalMIME(mime), (1...maxContentBytes).contains(bytes.count) else { return nil }
        var content = ClipboardContent()
        switch canonical {
        case "image/png":
            guard let image = ClipboardImage.fromPNG(bytes) else { return nil }
            content.image = image
        case "image/jpeg":
            guard bytes.starts(with: [255, 216]), (try? probeRaster(bytes)) != nil else { return nil }
        case "image/gif":
            guard bytes.starts(with: "GIF89a".utf8) || bytes.starts(with: "GIF87a".utf8),
                  (try? probeRaster(bytes)) != nil else { return nil }
        case "image/webp":
            guard bytes.starts(with: "RIFF".utf8), bytes.dropFirst(8).starts(with: "WEBP".utf8),
                  (try? probeRaster(bytes)) != nil else { return nil }
        default: return nil
        }
        if let linkURI { content = content.addingURL(linkURI, title: nil, textFallback: false) }
        content.offeredTypes = [canonical]
        return content.withType(canonical, bytes)
    }

    /// The high half carries the MIME index. The low half is the optional
    /// UTF-8 URL prefix length, so image bytes never pass through JSON.
    static func unpack(_ header: Int32, _ bytes: Data) -> (String, Data, String?)? {
        let kind = Int(header >> 16), n = Int(header & 0xffff)
        guard supportedMIMETypes.indices.contains(kind), n <= ClipboardURIList.maxURLBytes,
              n < bytes.count, bytes.count - n <= maxContentBytes else { return nil }
        let url = n == 0 ? nil : String(data: bytes.prefix(n), encoding: .utf8)
        return (supportedMIMETypes[kind], n == 0 ? bytes : Data(bytes.dropFirst(n)), url)
    }

    @discardableResult public static func dispatch<State>(
        to runtime: Runtime<State>, mime: String, bytes: Data, linkURI: String? = nil
    ) -> Bool {
        guard runtime.acceptsCommitContent(), !runtime.insideFramePollOrInput else { return false }
        let target = runtime.pasteTarget
        guard let content = buildClipboardContent(mime, bytes: bytes, linkURI: linkURI) else { return false }
        runtime.clearPasteAccepted()
        runtime.commitContentPaste(target: target, content)
        _ = runtime.frame(at: runtime.currentTime)
        return runtime.takePasteAccepted()
    }
}
