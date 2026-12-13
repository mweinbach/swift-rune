#if canImport(ImageIO)
import Foundation
import CoreGraphics
import ImageIO

/// Inspect image size and primary-image metadata before allocating a pixel
/// buffer. HEIC collections can have a nonzero primary index. Requesting a
/// full-size transformed thumbnail applies EXIF orientation exactly once.
enum AppleClipboardRaster {
    static let tiffLimit = 8 * ClipboardImage.maxImageBytes

    static func image(_ bytes: Data, limit: Int) -> CGImage? {
        guard !bytes.isEmpty, bytes.count <= limit,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        let primary = CGImageSourceGetPrimaryImageIndex(source)
        let index = (0..<count).contains(primary) ? primary : 0
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
              let w = UInt32(exactly: width), let h = UInt32(exactly: height),
              ClipboardImage.validSize(width: w, height: h) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: NSNumber(value: max(w, h)),
            kCGImageSourceShouldCache: false,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              let actualW = UInt32(exactly: image.width), let actualH = UInt32(exactly: image.height),
              ClipboardImage.validSize(width: actualW, height: actualH) else { return nil }
        return image
    }

    static func transcode(_ image: CGImage, to type: String, limit: Int) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, type as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), out.length > 0, out.length <= limit else { return nil }
        return out as Data
    }

    static func png(_ bytes: Data, limit: Int) -> ClipboardImage? {
        guard let decoded = image(bytes, limit: limit),
              let data = transcode(decoded, to: "public.png", limit: ClipboardImage.maxImageBytes) else { return nil }
        return ClipboardImage.fromPNG(data)
    }

    static func tiff(_ png: Data) -> Data? {
        guard ClipboardImage.fromPNG(png) != nil,
              let decoded = image(png, limit: ClipboardImage.maxImageBytes) else { return nil }
        return transcode(decoded, to: "public.tiff", limit: tiffLimit)
    }
}
#endif

#if os(macOS)
import AppKit

extension Clipboard {
    static let macRasterTypes = ["public.jpeg", "public.heic", "com.compuserve.gif", "public.tiff"]

    static func macImage(_ board: NSPasteboard) -> ClipboardImage? {
        if let data = board.data(forType: .png), let png = ClipboardImage.fromPNG(data) { return png }
        for type in macRasterTypes {
            let limit = type == "public.tiff" ? AppleClipboardRaster.tiffLimit : ClipboardImage.maxImageBytes
            if let data = board.data(forType: NSPasteboard.PasteboardType(type)),
               let image = AppleClipboardRaster.png(data, limit: limit) { return image }
        }
        return nil
    }

    static func macFiles(_ board: NSPasteboard) -> [URL] {
        (board.pasteboardItems ?? []).compactMap { item -> URL? in
            guard let text = item.string(forType: .fileURL), let url = URL(string: text), url.isFileURL,
                  !url.path(percentEncoded: false).utf8.contains(0) else { return nil }
            return url
        }
    }

    static func macRTFToHTML(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= 1024 * 1024 else { return nil }
        return autoreleasepool {
            guard let string = NSAttributedString(rtf: data, documentAttributes: nil) else { return nil }
            let attributes: [NSAttributedString.DocumentAttributeKey: Any] = [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue,
            ]
            guard let html = try? string.data(from: NSRange(location: 0, length: string.length),
                                              documentAttributes: attributes),
                  html.count <= ClipboardHTMLSanitizer.maxInputBytes else { return nil }
            return String(data: html, encoding: .utf8)
        }
    }

    static func macRead(_ board: NSPasteboard, sanitizeHTML: Bool, all: Bool = true) -> RichClipboardPayload {
        let text = board.string(forType: .string)
        let limit = ClipboardHTMLSanitizer.maxInputBytes
        let rtf = board.data(forType: .rtf).flatMap { !$0.isEmpty && $0.count <= limit ? $0 : nil }
        var html = board.string(forType: .html).flatMap { !$0.isEmpty && $0.utf8.count <= limit ? $0 : nil }
        if html == nil { html = rtf.flatMap(macRTFToHTML) }
        if sanitizeHTML { html = html.map(RichClipboardPayload.sanitizeHTML) }
        let files = all ? macFiles(board) : []
        let url = all && files.isEmpty ? board.string(forType: .init(ClipboardMIME.utiURL)) : nil
        let title = url == nil ? nil : board.string(forType: .init(ClipboardMIME.utiURLName))
        let content = ClipboardContent.fromReadForms(ClipboardReadForms(
            text: text, html: html, rtf: rtf.map { String(decoding: $0, as: UTF8.self) },
            image: all ? macImage(board) : nil, files: files, url: url, urlTitle: title,
            offeredTypes: all ? macAvailableFormats(board) : []
        ))
        let types = board.types ?? []
        let concealed = types.contains(NSPasteboard.PasteboardType(concealedPasteboardType))
        // Keep Swift's eager customPayloads convenience while enumerating all
        // unique MIME types separately for lazy, explicit readFormat calls.
        var custom: [String: Data] = [:]
        if all {
            let standard = Set(macRasterTypes + ["public.utf8-plain-text", "public.html", "public.rtf",
                                                   "public.png", "public.file-url", ClipboardMIME.utiURL,
                                                   ClipboardMIME.utiURLName, concealedPasteboardType])
            var remaining = ClipboardOffer.maxFormatBytes
            for type in types where !standard.contains(type.rawValue) {
                if let data = board.data(forType: type), data.count <= remaining {
                    custom[type.rawValue] = data
                    remaining -= data.count
                }
            }
        }
        return RichClipboardPayload(content: content ?? ClipboardContent(), customPayloads: custom, isConcealed: concealed)
    }

    /// Build the complete item array before changing ownership. File URLs
    /// occupy one item each. Text, image and custom forms share the first.
    static func macWrite(_ payload: RichClipboardPayload, to board: NSPasteboard) -> Bool {
        let files = payload.files.isEmpty ? payload.content.files : payload.files
        let items = (0..<max(files.count, 1)).map { _ in NSPasteboardItem() }
        let first = items[0]
        let plain = payload.content.text.isEmpty ? (payload.content.url ?? "") : payload.content.text
        if !plain.isEmpty || !payload.isRich {
            guard first.setString(plain, forType: .string) else { return false }
        }
        if files.isEmpty, let url = payload.content.url.flatMap(ClipboardURIList.appleURLString) {
            guard first.setString(url, forType: .init(ClipboardMIME.utiURL)) else { return false }
            if let title = payload.content.urlTitle,
               !first.setString(title, forType: .init(ClipboardMIME.utiURLName)) { return false }
        }
        if let html = payload.content.html,
           !first.setString(IOSPasteboard.declareUTF8(html), forType: .html) { return false }
        if let rtf = payload.content.rtf, !first.setData(Data(rtf.utf8), forType: .rtf) { return false }
        if let image = payload.image ?? payload.content.image {
            guard let tiff = AppleClipboardRaster.tiff(image.pngData),
                  first.setData(image.pngData, forType: .png), first.setData(tiff, forType: .tiff) else { return false }
        }
        for (item, url) in zip(items, files) {
            guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0),
                  item.setString(url.absoluteString, forType: .fileURL) else { return false }
        }
        var custom = payload.customPayloads
        for (type, data) in payload.content.customTypes where custom[type] == nil { custom[type] = data }
        if payload.isConcealed { custom[concealedPasteboardType] = Data() }
        var direct: [(type: NSPasteboard.PasteboardType, bytes: Data, required: Bool)] = []
        for (name, data) in custom.sorted(by: { $0.key < $1.key }) {
            guard !name.isEmpty, !name.utf8.contains(0), data.count <= ClipboardOffer.maxFormatBytes else { return false }
            let type = NSPasteboard.PasteboardType(name)
            if name.contains("/") || !first.setData(data, forType: type) { direct.append((type, data, true)) }
        }
        return macCommit(items, direct: direct, to: board)
    }

    static func macCommit(_ items: [NSPasteboardItem],
                          direct: [(type: NSPasteboard.PasteboardType, bytes: Data, required: Bool)],
                          to board: NSPasteboard) -> Bool {
        board.clearContents()
        let populated = items.filter { !$0.types.isEmpty }
        guard populated.isEmpty ? !direct.isEmpty : board.writeObjects(populated) else { return false }
        if !direct.isEmpty {
            board.addTypes(direct.map(\.type), owner: nil)
            for form in direct where !board.setData(form.bytes, forType: form.type) && form.required { return false }
        }
        return true
    }
}
#endif
