import Foundation

extension FileDialogFilter {
    /// One normalized entry from a `FileDialogOptions.filters` list (`filter::Pattern`).
    public enum Pattern: Equatable, Sendable {
        /// Matches any file (`"*"`, `"*.*"`, `"*/*"`).
        case wildcard
        /// A validated lowercase MIME type or media range without parameters (`"image/*"`, `"image/png"`).
        case mime(String)
        /// A file extension stripped of leading wildcards and dots (`"png"`).
        case fileExtension(String)
    }

    /// Parses one raw filter entry (`filter::parse_filter_pattern`), returning `nil` for empty
    /// entries, entries containing interior NULs, or malformed slash strings that are not valid MIME
    /// patterns.
    public static func parsePattern(_ raw: String) -> Pattern? {
        if raw.unicodeScalars.contains("\0") { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed == "*" || trimmed == "*.*" || trimmed == "*/*" { return .wildcard }
        if trimmed.contains("/") {
            return parseMimePattern(trimmed).map(Pattern.mime)
        }
        var ext = Substring(trimmed)
        while ext.first == "*" { ext = ext.dropFirst() }
        while ext.first == "." { ext = ext.dropFirst() }
        let cleaned = String(ext).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "*" { return .wildcard }
        return .fileExtension(cleaned)
    }

    private static func parseMimePattern(_ trimmed: String) -> String? {
        guard let slash = trimmed.firstIndex(of: "/") else { return nil }
        let ty = trimmed[..<slash]
        let sub = trimmed[trimmed.index(after: slash)...]
        if ty.isEmpty || sub.isEmpty || ty == "*" || sub.contains("/") { return nil }
        func isToken(_ s: Substring) -> Bool {
            s.utf8.allSatisfy { b in
                (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                    || "!#$%&'+-.^_`|~".utf8.contains(b)
            }
        }
        if !isToken(ty) || (sub != "*" && !isToken(sub)) { return nil }
        return trimmed.lowercased()
    }

    internal var patterns: [Pattern] { extensions.compactMap(Self.parsePattern) }
}

extension FileDialogOptions {
    struct MacFormat: Equatable {
        let index: Int
        let label: String
        let allowedExtensions: [String]?
    }

    var macFormats: [MacFormat] {
        filters.enumerated().compactMap { index, filter in
            var labels: [String] = []
            var extensions: [String] = []
            var unrestricted = false
            for pattern in filter.patterns {
                switch pattern {
                case .wildcard:
                    if !unrestricted { labels.append("*") }
                    unrestricted = true
                case .fileExtension(let ext):
                    if !extensions.contains(ext) {
                        extensions.append(ext)
                        labels.append("*.\(ext)")
                    }
                case .mime: continue
                }
            }
            guard !labels.isEmpty else { return nil }
            let name = filter.name.isEmpty ? labels.joined(separator: ", ") : filter.name
            return MacFormat(index: index, label: name, allowedExtensions: unrestricted ? nil : extensions)
        }
    }

    var macOpenExtensions: [String]? {
        var extensions: [String] = []
        for format in macFormats {
            guard let allowed = format.allowedExtensions else { return nil }
            for ext in allowed where !extensions.contains(ext) { extensions.append(ext) }
        }
        return extensions.isEmpty ? nil : extensions
    }

    // Preserve spacing in a customized label. Never send an empty string
    // or a C string truncated at an interior NUL to an OS dialog.
    private func nativeLabel(_ text: String?) -> String? {
        guard let text, !text.utf8.contains(0),
              text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else { return nil }
        return text
    }

    var macFilterLabel: String { nativeLabel(filterLabel) ?? "Format:" }
    var nativeConfirmLabel: String? { nativeLabel(confirmLabel) }
    var nativeNameFieldLabel: String? { nativeLabel(nameFieldLabel) }
    var nativeMessage: String? { nativeLabel(message) }

    struct PortalFilter: Equatable {
        enum Pattern: Equatable {
            case glob(String)
            case mime(String)
        }
        let index: Int
        let label: String
        let patterns: [Pattern]

        /// GTK accepts several patterns per filter. NUL framing preserves
        /// literal semicolons, including in a class or escaped glob.
        var encodedPatterns: [UInt8] {
            var output: [UInt8] = []
            for pattern in patterns {
                switch pattern {
                case .glob(let value):
                    output.append(1)
                    output.append(contentsOf: value.utf8)
                case .mime(let value):
                    output.append(2)
                    output.append(contentsOf: value.utf8)
                }
                output.append(0)
            }
            return output
        }
    }

    var portalFilters: [PortalFilter] {
        filters.enumerated().compactMap { index, filter in
            var labels: [String] = []
            var patterns: [PortalFilter.Pattern] = []
            for pattern in filter.patterns {
                switch pattern {
                case .wildcard:
                    labels.append("*")
                    patterns.append(.glob("*"))
                case .mime(let mime):
                    labels.append(mime)
                    patterns.append(.mime(mime))
                case .fileExtension(let ext):
                    labels.append("*.\(ext)")
                    patterns.append(.glob(Self.portalExtensionGlob(ext)))
                }
            }
            guard !patterns.isEmpty else { return nil }
            let label = filter.name.isEmpty || filter.name.contains("\0") ? labels.joined(separator: ", ") : filter.name
            return PortalFilter(index: index, label: label, patterns: patterns)
        }
    }

    /// The desktop portal and GTK use case-sensitive globs. Fold ASCII
    /// letters outside of escapes and existing bracket expressions.
    static func portalExtensionGlob(_ ext: String) -> String {
        var bytes: [UInt8] = [42, 46]
        let input = Array(ext.utf8)
        var index = 0
        func copy() { bytes.append(input[index]); index += 1 }
        while index < input.count {
            let byte = input[index]
            switch byte {
            case 92: // Backslash and the escaped byte.
                copy()
                if index < input.count { copy() }
            case 91: // A class may begin with a negation and a literal ']'.
                copy()
                if index < input.count, input[index] == 33 || input[index] == 94 { copy() }
                if index < input.count, input[index] == 93 { copy() }
                while index < input.count {
                    let next = input[index]
                    copy()
                    if next == 92, index < input.count { copy() }
                    else if next == 93 { break }
                }
            case 65...90, 97...122:
                bytes.append(contentsOf: [91, byte | 32, byte & ~32, 93])
                index += 1
            default: copy()
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
