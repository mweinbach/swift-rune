import Foundation

/// A bounded reader and stable writer for manifest.json. The wire format
/// keeps optional nulls, lowercase hexadecimal escapes and two-space indents.
extension PreviewManifest {
    public static func fromJSON(_ text: String) throws -> Self {
        guard text.utf8.count <= PreviewLimits.maxManifestBytes else {
            throw PreviewError.diagnostic("manifest size exceeds maximum \(PreviewLimits.maxManifestBytes)")
        }
        let result: Self
        do {
            result = try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        } catch {
            throw PreviewError.diagnostic("invalid preview manifest JSON: \(error)")
        }
        try result.validate()
        return result
    }

    /// A structured value for embedding in reports, including diagnostics
    /// for manifests that haven’t passed validation yet. Non-finite fields
    /// use JSON null. A malformed document produces no value.
    public func toJSONValue() -> [String: Any]? {
        var writer = ManifestWriter()
        writeJSON(to: &writer)
        return try? JSONSerialization.jsonObject(with: Data(writer.bytes)) as? [String: Any]
    }

    public func jsonPretty() throws -> String {
        try validate()
        var writer = ManifestWriter()
        writeJSON(to: &writer)
        writer.bytes.append(10)
        guard writer.bytes.count <= PreviewLimits.maxManifestBytes else {
            throw PreviewError.diagnostic("serialized manifest exceeds maximum \(PreviewLimits.maxManifestBytes)")
        }
        return String(decoding: writer.bytes, as: UTF8.self)
    }
}

protocol ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter)
}

struct ManifestWriter {
    var bytes: [UInt8] = []
    private var depth = 0
    private var needsComma = false

    mutating func raw(_ text: String) { bytes.append(contentsOf: text.utf8) }

    private mutating func indent() {
        bytes.append(10)
        bytes.append(contentsOf: repeatElement(32, count: depth * 2))
    }

    mutating func object(_ write: (inout Self) -> Void) {
        bytes.append(123)
        depth += 1
        let old = needsComma
        needsComma = false
        write(&self)
        depth -= 1
        if needsComma { indent() }
        needsComma = old
        bytes.append(125)
    }

    mutating func field(_ key: String, _ value: some ManifestEncodable) {
        if needsComma { bytes.append(44) }
        needsComma = true
        indent()
        bytes.append(34)
        raw(key)
        raw("\": ")
        value.writeJSON(to: &self)
    }

    mutating func array<T: ManifestEncodable>(_ values: [T]) {
        bytes.append(91)
        depth += 1
        for index in values.indices {
            if index != 0 { bytes.append(44) }
            indent()
            values[index].writeJSON(to: &self)
        }
        depth -= 1
        if !values.isEmpty { indent() }
        bytes.append(93)
    }
}

extension String: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.bytes.append(34)
        for b in utf8 {
            switch b {
            case 34, 92: writer.bytes.append(92); writer.bytes.append(b)
            case 8: writer.raw("\\b")
            case 9: writer.raw("\\t")
            case 10: writer.raw("\\n")
            case 12: writer.raw("\\f")
            case 13: writer.raw("\\r")
            case 0..<32:
                writer.raw("\\u00")
                writer.bytes.append(48 + (b >> 4))
                let digit = b & 15
                writer.bytes.append((digit < 10 ? 48 : 87) + digit)
            default: writer.bytes.append(b)
            }
        }
        writer.bytes.append(34)
    }
}

extension Double: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        guard isFinite else { writer.raw("null"); return }
        let s = String(self)
        // serde_json keeps decimal notation down to 1e-5, and emits no
        // leading zero in the exponent for smaller magnitudes.
        if let e = s.firstIndex(of: "e"), let n = Int(s[s.index(after: e)...]), n < 0 {
            if n == -5 {
                writer.raw(self < 0 ? "-0.0000" : "0.0000")
                for b in s[..<e].utf8 where b != 45 && b != 46 { writer.bytes.append(b) }
            } else {
                writer.raw(String(s[...e]))
                writer.raw(String(n))
            }
        } else {
            writer.raw(s)
        }
    }
}

extension Float: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) { Double(self).writeJSON(to: &writer) }
}

extension ManifestEncodable where Self: FixedWidthInteger {
    func writeJSON(to writer: inout ManifestWriter) { writer.raw(String(self)) }
}

extension Int: ManifestEncodable {}
extension UInt32: ManifestEncodable {}
extension UInt64: ManifestEncodable {}
extension Int64: ManifestEncodable {}

extension Bool: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) { writer.raw(self ? "true" : "false") }
}

extension AssetRole: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) { rawValue.writeJSON(to: &writer) }
}

extension PreviewTheme: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) { rawValue.writeJSON(to: &writer) }
}

extension Array: ManifestEncodable where Element: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) { writer.array(self) }
}

extension Optional: ManifestEncodable where Wrapped: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        if let self { self.writeJSON(to: &writer) } else { writer.raw("null") }
    }
}
