import Foundation

/// RFC 4647 lookup. Truncating an extension must also remove a trailing singleton.
internal enum LocaleFallback {
    static func tags(_ tag: String) -> [String] {
        var parts = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
        var result = [String]()
        while !parts.isEmpty {
            result.append(parts.joined(separator: "-"))
            parts.removeLast()
            while parts.last?.count == 1 { parts.removeLast() }
        }
        return result
    }

    /// Catalog zero is always the source, even if its own parent is also installed.
    static func chains(_ locales: [String]) -> [[Int]] {
        let candidates = locales.map(tags)
        var index: [String: Int] = [:]
        for (i, chain) in candidates.enumerated() {
            if let key = chain.first, index[key] == nil { index[key] = i }
        }
        return candidates.indices.map { i in
            var chain = [i]
            guard i != 0 else { return chain }
            for tag in candidates[i].dropFirst() {
                guard let parent = index[tag] else { continue }
                if parent == 0 { break }
                chain.append(parent)
            }
            return chain + [0]
        }
    }

    /// Only materialize a left-to-right fallback that would win at runtime.
    /// Baking a source plural too early can mask a translation in an RTL parent.
    static func isolatedFallback(
        _ key: String, plurals: [String], chain: [Int],
        isRTL: (Int) -> Bool, message: (Int, String) -> String?
    ) -> String? {
        guard let current = chain.first, isRTL(current) else { return nil }
        if let dot = key.lastIndex(of: "."),
           let category = PluralCategory(rawValue: String(key[key.index(after: dot)...])),
           Catalog.find(plurals, name: String(key[..<dot])) != nil {
            let prefix = String(key[...dot])
            let other = prefix + "other"
            if category != .other && message(current, other) != nil { return nil }
            for ancestor in chain.dropFirst() {
                if let value = message(ancestor, key) { return isRTL(ancestor) ? nil : value }
                if category != .other {
                    if message(ancestor, other) != nil { return nil }
                } else if isRTL(ancestor) && PluralCategory.allCases.contains(where: {
                    message(ancestor, prefix + $0.rawValue) != nil
                }) { return nil }
            }
            return nil
        }
        for ancestor in chain.dropFirst() {
            if let value = message(ancestor, key) { return isRTL(ancestor) ? nil : value }
        }
        return nil
    }
}
