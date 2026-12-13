// rune/src/runtime/selection/image_menu/file_name.rs
import Foundation

/// Menu construction can run on the input thread. Inspect only a bounded
/// header of supplied bytes and leave file access to the save callback.
enum ImageSaveName {
    static func sanitized(_ raw: String) -> String? {
        let scalars = raw.unicodeScalars
        let first = scalars.lastIndex { $0 == "/" || $0 == "\\" }.map {
            scalars.index(after: $0)
        } ?? scalars.startIndex
        let prohibited = "/\\:*?\"<>|".unicodeScalars
        var out = String()
        for c in scalars[first...] where c.properties.generalCategory != .control && !prohibited.contains(c) {
            out.unicodeScalars.append(c)
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
                 .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return out.isEmpty || out.contains("..") ? nil : out
    }

    static func detectedExtension(_ bytes: Data) -> String {
        let head = bytes.prefix(1024)
        func has(_ s: String, at start: Int = 0) -> Bool {
            head.dropFirst(start).starts(with: s.utf8)
        }
        if head.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return "png" }
        if head.starts(with: [255, 216, 255]) { return "jpg" }
        if has("RIFF") && has("WEBP", at: 8) { return "webp" }
        if has("GIF87a") || has("GIF89a") { return "gif" }
        if head.count >= 12 && has("ftyp", at: 4) {
            for i in 8...(min(32, head.count) - 4) where has("avif", at: i) || has("avis", at: i) {
                return "avif"
            }
        }
        if head.starts(with: [255, 10]) ||
            head.starts(with: [0, 0, 0, 12, 74, 88, 76, 32, 13, 10, 135, 10]) { return "jxl" }
        if head.starts(with: [31, 139]) { return "svgz" }
        if has("BM") { return "bmp" }
        if head.starts(with: [0, 0, 1, 0]) { return "ico" }
        if has("icns") { return "icns" }
        if let text = String(validating: head, as: UTF8.self) {
            let trimmed = text.unicodeScalars.drop(while: { $0 == "\u{feff}" })
                .drop(while: { $0.properties.isWhitespace })
            let lower = String(trimmed).lowercased()
            if lower.hasPrefix("<svg") || (lower.hasPrefix("<?xml") && lower.contains("<svg")) {
                return "svg"
            }
        }
        return "png"
    }

    private static func knownExtension(_ name: String) -> String? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        let value = name[name.index(after: dot)...]
        guard value.utf8.count <= 4, value.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let ext = value.lowercased()
        return formats[ext] != nil ? ext : nil
    }

    private static let formats: [String: String] = [
        "avif": "AVIF Image", "bmp": "BMP Image", "gif": "GIF Image", "icns": "Apple Icon",
        "ico": "Icon", "jpeg": "JPEG Image", "jpg": "JPEG Image", "jxl": "JPEG XL Image",
        "png": "PNG Image", "svg": "SVG Image", "svgz": "Compressed SVG Image", "webp": "WebP Image",
    ]

    static func options(
        _ source: ImageMenu.SaveSource, name: String?, address: String?
    ) -> FileDialogOptions {
        let chosen = name.flatMap(sanitized)
        var fromPath: String?
        if case .filePath(let path) = source { fromPath = sanitized(path) }
        var fromURL: String?
        if let address, let url = try? UrlOpener.validate(address),
           let candidate = sanitized(String(url.prefix(while: { $0 != "?" && $0 != "#" }))),
           knownExtension(candidate) != nil {
            fromURL = candidate
        }
        let ext = chosen.flatMap(knownExtension) ?? fromPath.flatMap(knownExtension)
            ?? fromURL.flatMap(knownExtension) ?? {
                if case .bytes(let data) = source { return detectedExtension(data) }
                return "png"
            }()
        let file = chosen ?? fromPath ?? fromURL ?? "image.\(ext)"
        let extensions = ext == "jpg" || ext == "jpeg" ? ["jpg", "jpeg"] : [ext]
        return FileDialogOptions(title: RuneLabels.shared.label(for: .saveImageAs), fileName: file)
            .filter(formats[ext] ?? "Image", extensions: extensions)
    }
}
