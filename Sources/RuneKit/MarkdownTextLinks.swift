import Foundation
import Rune

/// One link in a run of rendered Markdown text, addressed by UTF-8 bytes.
/// A replacement changes its visible label while keeping the authored range
/// available for highlights and selection.
public struct MarkdownTextLink: Sendable, Hashable {
    public let range: Range<Int>
    public let target: String
    public private(set) var replacement: String?

    public init(_ range: Range<Int>, _ target: String) {
        self.range = range
        self.target = target
    }

    public init(range: Range<Int>, target: String) { self.init(range, target) }

    public func text(_ label: String) -> Self {
        var link = self
        link.replacement = label
        return link
    }
}

extension Markdown {
    public typealias TextLink = MarkdownTextLink

    /// Turn patterns such as mentions and issue numbers into links. The
    /// callback receives contiguous prose, excluding code, links, image
    /// labels and math. Change the key when captured policy values change.
    public func textLinks<Key: Hashable>(
        _ key: Key, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ find: @escaping @Sendable (String) -> [TextLink]
    ) -> Self {
        var copy = self
        copy.textLinksWire = .init(key, file: file, line: line, column: column, find: find)
        return copy
    }
}

extension MarkdownView {
    public func textLinks<Key: Hashable>(
        _ key: Key, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ find: @escaping @Sendable (String) -> [MarkdownTextLink]
    ) -> Self {
        var copy = self
        copy.config = config.textLinks(key, file: file, line: line, column: column, find)
        return copy
    }
}

internal struct MarkdownTextLinks: Sendable {
    let id: MarkdownDigest128
    let find: @Sendable (String) -> [MarkdownTextLink]

    init<Key: Hashable>(
        _ key: Key, file: StaticString, line: UInt, column: UInt,
        find: @escaping @Sendable (String) -> [MarkdownTextLink]
    ) {
        var hash = MarkdownPairHasher()
        hash.writeString(file.description)
        hash.writeUInt64(UInt64(line))
        hash.writeUInt64(UInt64(column))
        hash.writeString(String(reflecting: Key.self))
        if let string = key as? String {
            hash.writeString(string)
        } else {
            for lane in 0..<2 {
                var h = Hasher()
                h.combine(lane)
                h.combine(key)
                hash.writeInt(h.finalize())
            }
        }
        self.id = hash.finish128()
        self.find = find
    }

    struct Edit: Sendable {
        let old: Range<Int>
        let new: Range<Int>
        var delta: Int { new.upperBound - old.upperBound }
    }

    struct Linked: Sendable {
        let inline: MarkdownInline
        let edits: [Edit]
    }

    func link(_ value: MarkdownInline) -> Linked? {
        guard !value.text.isEmpty else { return nil }
        var excluded = value.imageRanges
        for span in value.spans {
            switch span.style {
            case .code, .codePad, .link, .math: excluded.append(span.start..<span.end)
            default: break
            }
        }
        for link in value.links { excluded.append(link.start..<link.end) }
        excluded.sort { $0.lowerBound < $1.lowerBound }

        var text = value.text
        return text.withUTF8 { bytes in
            var found: [MarkdownTextLink] = []
            func scan(_ start: Int, _ end: Int) {
                let limit = min(end, bytes.count)
                guard start >= 0, start < limit else { return }
                func boundary(_ index: Int) -> Bool {
                    index >= 0 && index <= bytes.count && (index == bytes.count || bytes[index] & 0xc0 != 0x80)
                }
                guard boundary(start), boundary(limit) else { return }
                let run = String(decoding: bytes[start..<limit], as: UTF8.self)
                let candidates = find(run).sorted { $0.range.lowerBound < $1.range.lowerBound }
                var accepted = 0
                for item in candidates {
                    let r = item.range
                    guard !r.isEmpty, r.lowerBound >= accepted, r.upperBound <= limit - start,
                          item.replacement?.isEmpty != true, boundary(start + r.lowerBound),
                          boundary(start + r.upperBound) else { continue }
                    let link = MarkdownTextLink((start + r.lowerBound)..<(start + r.upperBound), item.target)
                    found.append(item.replacement.map(link.text) ?? link)
                    accepted = r.upperBound
                }
            }
            var cursor = 0
            for range in excluded {
                if cursor < range.lowerBound { scan(cursor, range.lowerBound) }
                cursor = max(cursor, range.upperBound)
            }
            scan(cursor, bytes.count)
            guard !found.isEmpty else { return nil }
            var edits: [Edit] = []
            var added: [MarkdownLinkSpan] = []
            var output = value
            if found.contains(where: { $0.replacement != nil }) {
                var buffer: [UInt8] = []
                buffer.reserveCapacity(bytes.count)
                cursor = 0
                for match in found {
                    buffer.append(contentsOf: bytes[cursor..<match.range.lowerBound])
                    let start = buffer.count
                    if let label = match.replacement {
                        buffer.append(contentsOf: label.utf8)
                        edits.append(Edit(old: match.range, new: start..<buffer.count))
                    } else {
                        buffer.append(contentsOf: bytes[match.range])
                    }
                    added.append(.init(start: start, end: buffer.count, url: match.target))
                    cursor = match.range.upperBound
                }
                buffer.append(contentsOf: bytes[cursor...])
                output.text = String(decoding: buffer, as: UTF8.self)
                output.spans = value.spans.compactMap { span in
                    guard let r = Self.remap(span.start..<span.end, edits) else { return nil }
                    return .init(start: r.lowerBound, end: r.upperBound, style: span.style)
                }
                output.links = value.links.compactMap { link in
                    guard let r = Self.remap(link.start..<link.end, edits) else { return nil }
                    return .init(start: r.lowerBound, end: r.upperBound, url: link.url)
                }
                output.imageRanges = value.imageRanges.compactMap { Self.remap($0, edits) }
            } else {
                added = found.map { .init(start: $0.range.lowerBound, end: $0.range.upperBound, url: $0.target) }
            }
            output.links.append(contentsOf: added)
            output.links.sort { ($0.start, $0.end) < ($1.start, $1.end) }
            for link in added {
                output.spans.append(.init(start: link.start, end: link.end, style: .link))
            }
            // The renderer consumes link spans and destinations in the same
            // order. Keep non-link style order intact for nested emphasis.
            var index = 0
            for i in output.spans.indices where output.spans[i].style == .link && index < output.links.count {
                let link = output.links[index]
                output.spans[i] = .init(start: link.start, end: link.end, style: .link)
                index += 1
            }
            return Linked(inline: output, edits: edits)
        }
    }

    private static func remap(_ range: Range<Int>, _ edits: [Edit]) -> Range<Int>? {
        func project(_ position: Int, end: Bool) -> Int {
            var lo = 0
            var hi = edits.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                let bound = edits[mid].old.upperBound
                if bound < position || (!end && bound == position) { lo = mid + 1 }
                else { hi = mid }
            }
            if lo < edits.count, position > edits[lo].old.lowerBound {
                let edit = edits[lo]
                return !end || position == edit.old.upperBound ? edit.new.upperBound : edit.new.lowerBound
            }
            return position + (lo > 0 ? edits[lo - 1].delta : 0)
        }
        let start = project(range.lowerBound, end: false)
        let end = project(range.upperBound, end: true)
        return start < end ? start..<end : nil
    }

    /// A replacement can cross several authored emphasis spans. Each part
    /// must continue to select the entire replacement, even after a cache hit
    /// for the same text at a different position in the source.
    static func remap(_ map: MarkdownSpanMap, _ edits: [Edit]) -> MarkdownSpanMap {
        guard !edits.isEmpty, !map.segments.isEmpty else { return map }
        var result = MarkdownSpanMap()
        var next = 0
        var delta = 0
        for segment in map.segments {
            let src = segment.src
            let out = segment.out
            guard !out.isEmpty else { continue }
            func authored(_ range: Range<Int>) -> Range<Int> {
                if range == out { return src }
                let left = UInt64(range.lowerBound - out.lowerBound)
                let right = UInt64(range.upperBound - out.lowerBound)
                let count = UInt64(src.count)
                let length = UInt64(out.count)
                let s = src.lowerBound + Int(left * count / length)
                let e = src.lowerBound + Int((right * count + length - 1) / length)
                return s..<e
            }
            while next < edits.count && edits[next].old.upperBound <= out.lowerBound {
                delta = edits[next].delta
                next += 1
            }
            var i = next
            var at = out.lowerBound
            var shift = delta
            while at < out.upperBound {
                let bound = i < edits.count ? min(edits[i].old.lowerBound, out.upperBound) : out.upperBound
                if at < bound {
                    result.push(src: authored(at..<bound), out: (at + shift)..<(bound + shift))
                    at = bound
                }
                guard at < out.upperBound, i < edits.count else { break }
                let edit = edits[i]
                let end = min(out.upperBound, edit.old.upperBound)
                if at < end {
                    result.push(src: authored(at..<end), out: edit.new)
                    at = end
                }
                shift = edit.delta
                i += 1
            }
        }
        return result
    }
}
