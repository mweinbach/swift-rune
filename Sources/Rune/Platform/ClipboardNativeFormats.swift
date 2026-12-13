import Foundation

extension ClipboardMIME {
    /// Native clipboard APIs address a small number of built-in types by name.
    /// Preserve all other strings exactly, including non-UTF-8 text charsets.
    static func nativeType(_ type: String) -> String {
        switch mediaType(type).lowercased() {
        case textPlain where isPlainText(type): textUTF8
        case html: html
        case rtf, "application/rtf": rtf
        case png: png
        case uriList: uriList
        default: type
        }
    }
}

extension ClipboardURIList {
    /// Foundation may require non-ASCII bytes to be escaped before creating a
    /// pasteboard URL. Keep file URLs on their separate file-transfer path.
    static func appleURLString(_ raw: String) -> String? {
        guard let clean = sanitizeURL(raw),
              let url = URL(string: clean) ?? URL(string: percentEncodeNonASCII(clean)),
              !url.isFileURL else { return nil }
        return url.absoluteString
    }
}

/// Conversion for Windows CFSTR_INETURLW and CFSTR_INETURLA. Prefer Unicode
/// and only advertise the ANSI form for URLs representable without a code page.
enum WindowsClipboardURL {
    static let unicode = "UniformResourceLocatorW"
    static let ansi = "UniformResourceLocator"

    static func encodeUnicode(_ input: String) -> Data? {
        guard let clean = ClipboardURIList.sanitizeURL(input) else { return nil }
        var units = clean.utf16.map { $0.littleEndian }
        units.append(0)
        return units.withUnsafeBytes { Data($0) }
    }

    static func encodeASCII(_ input: String) -> Data? {
        guard let clean = ClipboardURIList.sanitizeURL(input), clean.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        var bytes = Data(clean.utf8)
        bytes.append(0)
        return bytes
    }

    static func decodeUnicode(_ data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            var units: [UInt16] = []
            for offset in stride(from: 0, to: raw.count - 1, by: 2) {
                let unit = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                if unit == 0 { break }
                guard units.count < ClipboardURIList.maxURLBytes else { return nil }
                units.append(unit)
            }
            return ClipboardURIList.sanitizeURL(String(decoding: units, as: UTF16.self))
        }
    }

    static func decodeANSI(_ data: Data) -> String? {
        let bytes = data.prefix { $0 != 0 }
        guard bytes.count <= ClipboardURIList.maxURLBytes, let value = String(data: bytes, encoding: .utf8) else { return nil }
        return ClipboardURIList.sanitizeURL(value)
    }

    static func read(from formats: [String: Data]) -> String? {
        formats[unicode].flatMap(decodeUnicode) ?? formats[ansi].flatMap(decodeANSI)
    }
}
