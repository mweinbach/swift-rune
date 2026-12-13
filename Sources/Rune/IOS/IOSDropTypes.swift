import Foundation

/// Ordered provider negotiation shared by canHandle, hover and load. Keep
/// exact types ahead of broader conforming types so providers offering both
/// a document and its plain-text preview retain the document.
enum IOSDropTypes {
    static let maxItems = 64
    static let fileLimit = 64 * 1024 * 1024
    static let imageLimit = 32 * 1024 * 1024
    static let textLimit = 4 * 1024 * 1024
    static let batchLimit = 256 * 1024 * 1024

    private static let images: [(String, String)] = [
        ("public.png", "png"), ("public.jpeg", "jpg"), ("public.heic", "heic"),
        ("public.heif", "heif"), ("com.compuserve.gif", "gif"), ("org.webmproject.webp", "webp"),
        ("public.tiff", "tiff"), ("public.svg-image", "svg"), ("com.microsoft.bmp", "bmp"),
        ("public.avif", "avif")
    ]
    private static let documents: [(String, String)] = [
        ("com.adobe.pdf", "pdf"), ("public.mpeg-4", "mp4"), ("com.apple.quicktime-movie", "mov"),
        ("public.movie", "mov"), ("public.mp3", "mp3"), ("public.mpeg-4-audio", "m4a"),
        ("com.microsoft.waveform-audio", "wav"), ("public.audio", "m4a"),
        ("public.zip-archive", "zip"), ("org.gnu.gnu-zip-archive", "gz"),
        ("public.tar-archive", "tar"), ("public.archive", "zip"),
        ("public.json", "json"), ("public.comma-separated-values-text", "csv"),
        ("public.xml", "xml"), ("public.html", "html"), ("public.rtf", "rtf"),
        ("net.daringfireball.markdown", "md")
    ]
    static let textTypes = ["public.utf8-plain-text", "public.plain-text", "public.text"]
    private static let subtypes: [String: Set<String>] = [
        "public.image": [
            "public.camera-raw-image", "com.adobe.photoshop-image", "com.apple.icns",
            "com.microsoft.ico", "com.canon.cr2-raw-image", "com.nikon.raw-image", "com.adobe.raw-image",
            "com.apple.pict", "public.jpeg-2000", "public.radiance", "public.openexr-image"
        ],
        "public.url": ["public.file-url", "com.apple.web-internet-location"],
        "public.plain-text": [
            "public.utf8-plain-text", "public.utf16-plain-text", "public.utf16-external-plain-text",
            "public.source-code", "public.c-source", "public.c-header", "public.c-plus-plus-source",
            "public.swift-source", "public.objective-c-source", "public.shell-script",
            "public.python-script", "public.javascript-source", "public.yaml", "public.css",
            "public.tab-separated-values-text", "public.utf8-tab-separated-values-text",
            "public.comma-separated-values-text", "net.daringfireball.markdown"
        ],
        "public.text": ["public.plain-text", "public.html", "public.xml", "public.rtf", "public.json",
                        "com.apple.flat-rtfd", "com.apple.rtfd"],
        "public.movie": ["public.mpeg-4", "com.apple.quicktime-movie", "public.mpeg", "public.avi",
                         "com.apple.m4v-video", "public.mpeg-2-video", "public.mpeg-2-transport-stream"],
        "public.audio": ["public.mp3", "public.mpeg-4-audio", "com.microsoft.waveform-audio",
                         "public.aiff-audio", "public.aifc-audio", "org.xiph.flac", "public.ac3-audio",
                         "com.apple.coreaudio-format"],
        "public.archive": ["public.zip-archive", "org.gnu.gnu-zip-archive", "public.tar-archive",
                           "public.bzip2-archive", "org.7-zip.7-zip-archive", "com.apple.bom-compressed-cpio"]
    ]
    private static let mimeTypes = [
        "text/plain": "public.utf8-plain-text", "text/html": "public.html",
        "text/xml": "public.xml", "application/xml": "public.xml",
        "text/csv": "public.comma-separated-values-text", "text/markdown": "net.daringfireball.markdown",
        "application/json": "public.json", "text/rtf": "public.rtf", "application/rtf": "public.rtf",
        "image/png": "public.png", "image/jpeg": "public.jpeg", "image/gif": "com.compuserve.gif",
        "image/webp": "org.webmproject.webp", "image/svg+xml": "public.svg-image", "image/tiff": "public.tiff",
        "image/heic": "public.heic", "image/heif": "public.heif", "application/pdf": "com.adobe.pdf",
        "video/mp4": "public.mpeg-4", "video/quicktime": "com.apple.quicktime-movie",
        "audio/mpeg": "public.mp3", "audio/wav": "com.microsoft.waveform-audio",
        "application/zip": "public.zip-archive", "application/octet-stream": "public.data"
    ]

    static func conforms(_ type: String, to ancestor: String) -> Bool {
        if type == ancestor || subtypes[ancestor]?.contains(type) == true { return true }
        if ancestor == "public.image" { return images.contains { $0.0 == type } }
        return ancestor == "public.text" && conforms(type, to: "public.plain-text")
    }

    static func ext(_ type: String) -> String? {
        if type == "public.image" { return "png" }
        if textTypes.contains(type) { return "txt" }
        return images.first { $0.0 == type }?.1 ?? documents.first { $0.0 == type }?.1
    }

    static func uti(extension suffix: String) -> String? {
        guard !suffix.isEmpty, suffix.utf8.count <= 8 else { return nil }
        let lower = suffix.lowercased()
        let name = ["htm": "html", "jpeg": "jpg", "tif": "tiff", "markdown": "md", "gzip": "gz", "m4v": "mp4"][lower] ?? lower
        if name == "txt" || name == "text" { return textTypes[0] }
        return images.first { $0.1 == name }?.0 ?? documents.first { $0.1 == name }?.0
    }

    static func uti(mime: String) -> String? {
        let base = mime.prefix { $0 != ";" }.trimmingCharacters(in: .whitespacesAndNewlines)
        return mimeTypes[base.lowercased()]
    }

    enum Kind: Sendable, Equatable { case file, image, url, text }

    struct Item: Sendable, Equatable {
        let kind: Kind
        let type: String
        let name: String?
        let suffix: String?

        var hoverName: String? {
            guard kind == .file || kind == .image else { return nil }
            let base = name ?? (kind == .image ? "Image" : "File")
            if let suffix, (base as NSString).pathExtension.isEmpty { return base + "." + suffix }
            return base
        }
    }

    static func classify(_ types: [String], name: String? = nil, provider: (String) -> Bool = { _ in false }) -> Item? {
        func offers(_ candidate: String) -> Bool {
            types.contains { conforms($0, to: candidate) } || provider(candidate)
        }
        let cleaned = name.flatMap(IOSDropStaging.leaf)
        let exact = images.first { types.contains($0.0) }
        let isImage = exact != nil || offers("public.image")
        let image = exact ?? (isImage ? images.first { provider($0.0) } : nil)
        let doc = documents.first { types.contains($0.0) } ?? documents.first { offers($0.0) }
        if offers("public.file-url") {
            let file = image ?? doc
            let suffix = file?.1 ?? cleaned.flatMap { uti(extension: ($0 as NSString).pathExtension) }.flatMap(ext)
            return Item(kind: .file, type: file?.0 ?? "public.file-url", name: cleaned, suffix: suffix)
        }
        if isImage { return Item(kind: .image, type: image?.0 ?? "public.image", name: cleaned, suffix: image?.1 ?? "png") }
        if let doc { return Item(kind: .file, type: doc.0, name: cleaned, suffix: doc.1) }
        if offers("public.url") { return Item(kind: .url, type: "public.url", name: cleaned, suffix: nil) }
        if let text = textTypes.first(where: offers) { return Item(kind: .text, type: text, name: cleaned, suffix: nil) }
        return nil
    }

    static func canHandle(hasTargets: Bool, local: Bool, withinApp: Bool, supported: Bool) -> Bool {
        supported && hasTargets && (!local || withinApp)
    }

    struct Plan: Equatable {
        let paths: [String]
        let text: Bool
        var supported: Bool { !paths.isEmpty || text }

        init(_ items: [Item]) {
            let limited = items.prefix(maxItems)
            paths = limited.compactMap(\.hoverName)
            text = limited.contains { $0.hoverName == nil }
        }
    }
}
