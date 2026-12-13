import Foundation

/// Conservative work estimates for raster SVG style resolution. Resource
/// references from a potentially matching rule are charged even when another
/// declaration might win the cascade.
internal struct SVGStylesheet {
    static let scanLimit = 16_000_000
    static let matchLimit = 4_000_000
    static let sheetLimit = 64 << 10
    static let ruleLimit = 1024
    static let declarationLimit = 2048
    static let expandedLimit = 8192
    static let termLimit = 4096
    static let inlineLimit = 4 << 10
    static let inlineDeclarationLimit = 128
    static let inlineTermLimit = 256
    static let combinedInlineLimit = 512 << 10
    static let combinedDeclarationLimit = 16_384
    static let componentLimit = 32
    static let descendantLimit = 8

    enum Property: Int, CaseIterable {
        case mask, clipPath, filter, fill, stroke, markerStart, markerMid, markerEnd

        func accepts(_ tag: String) -> Bool {
            switch self {
            case .mask: tag == "mask"
            case .clipPath: tag == "clipPath"
            case .filter: tag == "filter"
            case .fill, .stroke: tag == "pattern"
            case .markerStart, .markerMid, .markerEnd: tag == "marker"
            }
        }
    }

    enum Target {
        case url(String), inherit, concrete, filterFunction
    }

    struct Reference {
        let property: Property
        let target: Target
    }

    struct Simple {
        var tag: String?
        var id: String?
        var classes: Set<String> = []
        var relation: UInt8 = 0

        func matches(_ node: SVGDocument.Element) -> Bool {
            if let tag, node.tag != tag { return false }
            if let id, node.id != id { return false }
            if classes.isEmpty { return true }
            guard let raw = node.attributes["class"] else { return false }
            let present = Set(raw.split(whereSeparator: { $0.isWhitespace }).map(String.init))
            return classes.isSubset(of: present)
        }
    }

    struct Selector {
        var components: [Simple] = []
        var descendants = 0

        /// Count possible combinations of ancestor matches without enumerating
        /// them. The cap also bounds intermediate values on 32-bit WebAssembly.
        func work(depth: Int) -> Int {
            var total = 1
            var binomial: Int64 = 1
            for j in 0..<min(descendants, depth) {
                binomial = binomial * Int64(depth - j) / Int64(j + 1)
                if binomial > Int64(SVGStylesheet.matchLimit) { return SVGStylesheet.matchLimit + 1 }
                total += Int(binomial)
                if total > SVGStylesheet.matchLimit { return SVGStylesheet.matchLimit + 1 }
            }
            return total * max(1, components.count)
        }
    }

    struct Declarations {
        var entries: [(String, String)] = []
        var references: [Reference] = []
        var scanBytes = 0
        var terms = 0
    }

    struct Rule {
        let selector: Selector
        let declarations: Declarations
    }

    private(set) var rules: [Rule] = []
    private(set) var inline: [Int: Declarations] = [:]
    private(set) var scanBytes = 0
    private var sheetBytes = 0
    private var selectors = 0
    private var declarations = 0
    private var terms = 0
    private var expanded = 0

    init(_ nodes: [SVGDocument.Element]) throws {
        var inlineBytes = 0, inlineCount = 0, inlineScan = 0
        for (index, node) in nodes.enumerated() {
            if node.isStyle { try stylesheet(node.text) }
            for source in node.inlineStyles {
                let length = source.utf8.count
                inlineBytes += length
                guard length <= Self.inlineLimit, inlineBytes <= Self.combinedInlineLimit else {
                    throw ImageLoadError("SVG inline styles exceed per-element or combined byte limit")
                }
                var scanner = SVGStyleScanner(source)
                let block = try scanner.declarations(inline: true)
                inlineCount += block.entries.count
                inlineScan += block.scanBytes
                guard inlineCount <= Self.combinedDeclarationLimit else {
                    throw ImageLoadError("SVG inline styles exceed \(Self.combinedDeclarationLimit) combined declarations")
                }
                var info = inline[index] ?? Declarations()
                info.entries += block.entries
                info.references += block.references
                info.scanBytes += block.scanBytes
                inline[index] = info
            }
            try Self.checkScan(scanBytes + inlineScan)
        }
    }

    private mutating func stylesheet(_ source: String) throws {
        sheetBytes += source.utf8.count
        guard sheetBytes <= Self.sheetLimit else {
            throw ImageLoadError("SVG <style> exceeds maximum size of \(Self.sheetLimit) bytes")
        }
        var scanner = SVGStyleScanner(source)
        while let group = try scanner.nextSelectors() {
            selectors += group.count
            guard selectors <= Self.ruleLimit else {
                throw ImageLoadError("SVG <style> exceeds maximum of \(Self.ruleLimit) CSS rules")
            }
            let block = try scanner.declarations(inline: false)
            declarations += block.entries.count
            terms += block.terms
            expanded += group.count * block.entries.count
            guard declarations <= Self.declarationLimit, terms <= Self.termLimit, expanded <= Self.expandedLimit else {
                throw ImageLoadError("SVG <style> exceeds CSS declaration, term or expanded declaration limit")
            }
            if !block.entries.isEmpty {
                for selector in group { rules.append(Rule(selector: selector, declarations: block)) }
            }
        }
        scanBytes += scanner.scan
        try Self.checkScan(scanBytes)
    }

    static func checkScan(_ bytes: Int) throws {
        guard bytes <= scanLimit else { throw ImageLoadError("SVG CSS exceeds maximum scan budget of \(scanLimit) bytes") }
    }

    func matchWork(depth: Int) throws -> Int {
        var total = 0
        for rule in rules {
            total += rule.selector.work(depth: depth) + rule.declarations.entries.count
            if total > Self.matchLimit { throw Self.matchFailure }
        }
        return total
    }

    static var matchFailure: ImageLoadError {
        ImageLoadError("SVG CSS selector matching exceeds maximum work budget of \(matchLimit)")
    }

    static func references(_ name: String, _ raw: String, concrete: Bool) throws -> [Reference] {
        let properties: [Property]
        switch name.lowercased() {
        case "mask": properties = [.mask]
        case "clip-path": properties = [.clipPath]
        case "filter": properties = [.filter]
        case "fill": properties = [.fill]
        case "stroke": properties = [.stroke]
        case "marker": properties = [.markerStart, .markerMid, .markerEnd]
        case "marker-start": properties = [.markerStart]
        case "marker-mid": properties = [.markerMid]
        case "marker-end": properties = [.markerEnd]
        default: return []
        }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased() == "inherit" {
            return properties.map { Reference(property: $0, target: .inherit) }
        }
        let bytes = SVGStyleScanner(value).bytes
        var found: [Reference] = []
        var index = 0
        while index < bytes.count {
            guard let open = bytes[index...].firstIndex(of: 40) else { break }
            var start = open
            while start > index, SVGStyleScanner.identifier(bytes[start - 1]) { start -= 1 }
            let name = String(decoding: bytes[start..<open], as: UTF8.self).lowercased()
            let close = bytes[(open + 1)...].firstIndex(of: 41) ?? bytes.count
            if name == "url" {
                var id = String(decoding: bytes[(open + 1)..<close], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let quote = id.first, quote == "\"" || quote == "'", id.last == quote, id.count > 1 {
                    id = String(id.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if id.hasPrefix("#"), id.utf8.count > 1 {
                    let target = Target.url(String(id.dropFirst()))
                    found += properties.map { Reference(property: $0, target: target) }
                }
            } else if properties.first == .filter {
                found.append(Reference(property: .filter, target: .filterFunction))
            }
            if found.count > SVGDocument.referenceLimit {
                throw ImageLoadError("SVG exceeds maximum resource reference count of \(SVGDocument.referenceLimit)")
            }
            index = min(close + 1, bytes.count)
        }
        if found.isEmpty && concrete {
            return properties.map { Reference(property: $0, target: .concrete) }
        }
        return found
    }
}

/// Scan CSS tokens once while charging the offsets that the downstream
/// selector and value parsers may revisit.
private struct SVGStyleScanner {
    typealias Sheet = SVGStylesheet
    let bytes: [UInt8]
    var index = 0
    var scan = 0

    init(_ text: String) {
        let input = Array(text.utf8)
        guard text.contains("/*") else { bytes = input; return }
        var output: [UInt8] = []
        var i = 0
        while i < input.count {
            if input[i] == 47, i + 1 < input.count, input[i + 1] == 42 {
                // Join tokens split by comments, including obfuscated url().
                scan = min(Sheet.scanLimit + 1, scan + i)
                i += 2
                while i + 1 < input.count, !(input[i] == 42 && input[i + 1] == 47) { i += 1 }
                i += 2
            } else {
                output.append(input[i])
                i += 1
            }
        }
        bytes = output
    }

    static func identifier(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) ||
            byte == 45 || byte == 95 || byte >= 128
    }

    private var byte: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func charge() throws {
        scan += index
        try Sheet.checkScan(scan)
    }

    @discardableResult
    private mutating func spaces() -> Bool {
        let start = index
        while let byte, byte == 32 || (9...13).contains(byte) { index += 1 }
        return index != start
    }

    private mutating func name() -> String {
        let start = index
        while let byte, Self.identifier(byte) { index += 1 }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func skipString(_ quote: UInt8) {
        index += 1
        while let value = byte {
            index += 1
            if value == quote { return }
            if value == 92 && byte != nil { index += 1 }
        }
    }

    private mutating func skipGroup(_ open: UInt8, _ close: UInt8) {
        index += 1
        var depth = 1
        while let c = byte {
            if c == 34 || c == 39 { skipString(c); continue }
            index += 1
            if c == open { depth += 1 }
            if c == close {
                depth -= 1
                if depth == 0 { return }
            }
        }
    }

    mutating func nextSelectors() throws -> [Sheet.Selector]? {
        while true {
            spaces()
            guard byte != nil else { return nil }
            guard byte == 64 else { break }
            try charge()
            index += 1
            if !name().isEmpty {
                while let byte, byte != 59, byte != 123 { index += 1 }
                if byte == 123 { skipGroup(123, 125) }
                else if byte == 59 { index += 1 }
            }
        }
        var group: [Sheet.Selector] = []
        while byte != nil {
            let selector = try selector()
            group.append(selector)
            guard group.count <= Sheet.ruleLimit else { throw ImageLoadError("SVG exceeds CSS rule limit") }
            if byte == 44 { index += 1; continue }
            if byte == 123 {
                try charge()
                index += 1
                return group
            }
            break
        }
        return nil
    }

    private mutating func selector() throws -> Sheet.Selector {
        var selector = Sheet.Selector()
        var relation: UInt8 = 0
        spaces()
        while let first = byte, first != 44, first != 123 {
            if first == 62 || first == 43 {
                relation = first
                index += 1
                spaces()
                continue
            }
            var simple = Sheet.Simple(relation: relation)
            if first == 42 {
                index += 1
            } else if Self.identifier(first) {
                simple.tag = name()
            }
            while let character = byte, character != 44, character != 123, character != 62, character != 43,
                  character != 32, !(9...13).contains(character) {
                switch character {
                case 35:
                    index += 1
                    simple.id = name()
                case 46:
                    index += 1
                    simple.classes.insert(name())
                case 91: skipGroup(91, 93)
                case 40: skipGroup(40, 41)
                case 58: index += 1; _ = name()
                default:
                    // Unknown selector syntax is charged as a wildcard.
                    simple = Sheet.Simple(relation: relation)
                    index += 1
                }
            }
            if relation == 32 {
                selector.descendants += 1
                guard selector.descendants <= Sheet.descendantLimit else {
                    throw ImageLoadError("SVG CSS selector exceeds maximum of \(Sheet.descendantLimit) descendant combinators")
                }
            }
            selector.components.append(simple)
            guard selector.components.count <= Sheet.componentLimit else {
                throw ImageLoadError("SVG CSS selector exceeds maximum of \(Sheet.componentLimit) components")
            }
            relation = spaces() ? 32 : 0
        }
        return selector
    }

    mutating func declarations(inline: Bool) throws -> Sheet.Declarations {
        let maxTerms = inline ? Sheet.inlineTermLimit : Sheet.termLimit
        let maxDecls = inline ? Sheet.inlineDeclarationLimit : Sheet.declarationLimit
        var result = Sheet.Declarations()
        let initialScan = scan
        while index < bytes.count {
            spaces()
            guard let first = byte else { break }
            if first == 125 { index += 1; break }
            if first == 59 { index += 1; continue }
            if first == 42 { index += 1 }
            let key = name()
            spaces()
            guard !key.isEmpty, byte == 58 else {
                try charge()
                while let byte, byte != 59, byte != 125 { index += 1 }
                continue
            }
            index += 1
            spaces()
            let start = index
            var end = index
            while let value = byte, value != 59, value != 125, value != 33 {
                switch value {
                case 34, 39: skipString(value)
                case 35: try charge(); index += 1; _ = name()
                case 40: skipGroup(40, 41)
                case 43, 45, 46, 48...57:
                    index += 1
                    while let byte, (48...57).contains(byte) { index += 1 }
                    if byte == 46 {
                        index += 1
                        while let byte, (48...57).contains(byte) { index += 1 }
                    }
                    if byte == 37 { index += 1 }
                    else if name().isEmpty { try charge() }
                case 44: index += 1
                default:
                    if name().isEmpty { index += 1 }
                    if byte == 40 { skipGroup(40, 41) }
                }
                result.terms += 1
                guard result.terms <= maxTerms else {
                    throw ImageLoadError("SVG style exceeds maximum of \(maxTerms) CSS value terms")
                }
                end = index
                spaces()
            }
            try charge()
            if byte == 33 {
                index += 1
                spaces()
                _ = name()
                spaces()
            }
            guard end > start else { continue }
            let value = String(decoding: bytes[start..<end], as: UTF8.self)
            result.entries.append((key, value))
            guard result.entries.count <= maxDecls else {
                throw ImageLoadError("SVG style exceeds maximum of \(maxDecls) CSS declarations")
            }
            result.references += try Sheet.references(key, value, concrete: inline)
        }
        result.scanBytes = inline ? scan : scan - initialScan
        return result
    }
}

extension SVGStylesheet {
    /// Preserve filter order and parenthesized colors inside drop-shadow().
    static func filterFunctions(_ raw: String) throws -> [(String, String)] {
        let bytes = SVGStyleScanner(raw).bytes
        var values: [(String, String)] = []
        var index = 0
        while index < bytes.count {
            guard let open = bytes[index...].firstIndex(of: 40) else { break }
            var start = open
            while start > index, SVGStyleScanner.identifier(bytes[start - 1]) { start -= 1 }
            let name = String(decoding: bytes[start..<open], as: UTF8.self).lowercased()
            var depth = 1, quote: UInt8?, cursor = open + 1
            while cursor < bytes.count {
                let byte = bytes[cursor]
                if let q = quote {
                    if q == byte { quote = nil }
                } else if byte == 34 || byte == 39 {
                    quote = byte
                } else if byte == 40 {
                    depth += 1
                } else if byte == 41 {
                    depth -= 1
                    if depth == 0 { break }
                }
                cursor += 1
            }
            guard depth == 0 else { break }
            let arguments = String(decoding: bytes[(open + 1)..<cursor], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            values.append((name, arguments))
            guard values.count <= SVGDocument.referenceLimit else {
                throw ImageLoadError("SVG exceeds maximum filter count")
            }
            index = cursor + 1
        }
        return values
    }
}
