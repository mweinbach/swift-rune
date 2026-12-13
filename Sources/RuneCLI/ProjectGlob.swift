import Foundation

/// POSIX-style path patterns. Stars match within a component, while a
/// standalone double star matches zero or more complete components.
enum ProjectGlob {
    static func components(_ value: String) -> [String] {
        var result = [String]()
        for part in value.split(whereSeparator: { $0 == "/" || $0 == "\\" }) where part != "." {
            if part == "..", let last = result.last, last != ".." { result.removeLast() }
            else { result.append(String(part)) }
        }
        return result
    }

    static func normalize(_ value: String) -> String { components(value).joined(separator: "/") }

    static func matches(_ path: String, pattern: String) -> Bool {
        matches(components(path), pattern: components(pattern))
    }

    static func matchesAny(_ path: String, patterns: [String]) -> Bool {
        let parts = components(path)
        return patterns.contains { matches(parts, pattern: components($0)) }
    }

    private static func matches(_ path: [String], pattern: [String]) -> Bool {
        var p = 0, t = 0, star: Int?, resume = 0
        while t < path.count {
            if p < pattern.count && pattern[p] == "**" {
                star = p
                p += 1
                resume = t
            } else if p < pattern.count && segment(path[t], pattern: pattern[p]) {
                p += 1
                t += 1
            } else if let star {
                resume += 1
                t = resume
                p = star + 1
            } else { return false }
        }
        return pattern[p...].allSatisfy { $0 == "**" }
    }

    static func wildcard(_ part: String) -> Bool {
        part.utf8.contains { $0 == 42 || $0 == 63 || $0 == 91 }
    }

    static func segment(_ text: String, pattern: String) -> Bool {
        guard wildcard(pattern) else { return text.utf8.elementsEqual(pattern.utf8) }
        let input = Array(text.unicodeScalars)
        let rule = Array(pattern.unicodeScalars)
        func matching(_ scalar: Unicode.Scalar, at i: Int) -> Int? {
            if rule[i] == "?" { return i + 1 }
            if rule[i] == "[", i + 2 < rule.count {
                let negate = rule[i + 1] == "!" || rule[i + 1] == "^"
                let start = i + (negate ? 2 : 1)
                if let close = rule[(start + 1)...].firstIndex(of: "]") {
                    var j = start, hit = false
                    while j < close {
                        if j + 2 < close, rule[j + 1] == "-" {
                            if rule[j] <= scalar && scalar <= rule[j + 2] { hit = true }
                            j += 3
                        } else {
                            if rule[j] == scalar { hit = true }
                            j += 1
                        }
                    }
                    return hit != negate ? close + 1 : nil
                }
            }
            return rule[i] == scalar ? i + 1 : nil
        }
        // Retry only at the latest star. Deep globs never consume the
        // call stack and repeated alternatives do not branch exponentially.
        var p = 0, t = 0, star: Int?, resume = 0
        while t < input.count {
            if p < rule.count && rule[p] == "*" {
                star = p
                p += 1
                resume = t
            } else if p < rule.count, let next = matching(input[t], at: p) {
                p = next
                t += 1
            } else if let star {
                resume += 1
                t = resume
                p = star + 1
            } else { return false }
        }
        return rule[p...].allSatisfy { $0 == "*" }
    }
}
