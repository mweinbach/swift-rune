import Foundation

extension FontFamily {
    /// WASI's host owns font installation. Empty slots must cross the bridge
    /// unchanged so a document can use its own families without Inter or Plex.
    func browserStack(sans: String, mono: String) -> String {
        switch self {
        case .systemUI:
            return sans
        case .monospace, .systemMono:
            return mono
        case .custom(let names):
            guard !names.isEmpty else { return sans }
            return sans.isEmpty || TextUTF8Key.equalBytes(names, sans) ? names : names + ", " + sans
        }
    }

    /// Check the authored list before appending fallback faces. A synthetic
    /// Inter tail should only trigger the full download when it supplies ink.
    func browserNamesInter(sans: String, mono: String) -> Bool {
        func namesInter(_ list: String) -> Bool {
            Self.candidates(in: list).contains { $0.lowercased() == "inter" }
        }
        switch self {
        case .systemUI: return namesInter(sans)
        case .monospace, .systemMono:
            if namesInter(mono) { return true }
            guard Self.namesSystemMono(mono) else { return false }
            return Self.namedCandidates(in: mono, singleLiteral: false).isEmpty && namesInter(sans)
        case .custom(let list):
            return namesInter(list.isEmpty ? sans : list)
        }
    }

    /// Reconstruct the CSS family list after selecting local faces and
    /// resolving OpenType aliases. A native family may contain a comma or a
    /// CSS delimiter. A quoted generic is a literal name in a Swift stack.
    static func browserCSSStack(_ source: String, resolved: [String]) -> String {
        var quoted = Set<String>()
        if source.contains("\"") || source.contains("'") {
            forEachFamily(in: source) { name, token in
                if let start = token.first(where: { !$0.isWhitespace }), start == "\"" || start == "'" {
                    quoted.insert(name.lowercased())
                }
            }
        }
        var seen = Set<String>()
        var css: [String] = []
        for raw in resolved {
            // NUL in particular must be removed before the C string bridge.
            let clean = raw.unicodeScalars.filter { scalar in
                let code = scalar.value
                return code >= 0x20 && !(0x7f...0x9f).contains(code)
            }
            let name = String(clean).trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.lowercased()
            guard !name.isEmpty, key != "rune platform", seen.insert(key).inserted else { continue }
            if !quoted.contains(key),
               cssGenericFamilies.contains(key) || key == "ui-monospace" ||
               key == "-apple-system" || key == "blinkmacsystemfont" {
                css.append(name)
            } else {
                let literal = name.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                css.append("\"\(literal)\"")
            }
        }
        return css.joined(separator: ", ")
    }
}
