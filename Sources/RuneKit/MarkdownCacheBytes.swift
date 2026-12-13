/// Approximate retained parser storage using the capacities of Swift's actual
/// arrays. Indirect enum boxes and class instances have two-word heap headers.
/// String backing capacity is opaque, so charge the visible UTF-8 length.
internal enum MarkdownCacheBytes {
    static let header = 2 * MemoryLayout<Int>.stride

    static func array<Element>(_ values: [Element]) -> Int {
        values.capacity * MemoryLayout<Element>.stride
    }

    static func inline(_ value: MarkdownInline) -> Int {
        var total = value.text.utf8.count + array(value.spans) + array(value.links)
        total += value.preparedBidiBytes + array(value.imageRanges)
        for link in value.links { total += link.url.utf8.count }
        return total
    }

    static func inlines(_ cells: [MarkdownInline]) -> Int {
        var total = array(cells)
        for cell in cells { total += inline(cell) }
        return total
    }

    static func spans(_ cells: [MarkdownSpanMap]) -> Int {
        var total = array(cells)
        for cell in cells { total += array(cell.segments) }
        return total
    }

    static func block(_ root: MarkdownDocBlock) -> Int {
        var result = 0
        var stack: [MarkdownDocBlock] = [root]
        while let current = stack.popLast() {
            result += header
            switch current {
            case let .para(content): result += MemoryLayout<MarkdownInline>.stride + inline(content)
            case let .heading(_, content):
                result += MemoryLayout<Int>.stride + MemoryLayout<MarkdownInline>.stride + inline(content)
            case let .code(text), let .diff(text), let .mermaid(text):
                result += MemoryLayout<String>.stride + text.utf8.count
            case let .image(src, alt, title):
                result += 3 * MemoryLayout<String>.stride + src.utf8.count + alt.utf8.count + title.utf8.count
            case .rule: break
            case let .quote(children):
                result += MemoryLayout<[MarkdownDocBlock]>.stride + array(children)
                stack.append(contentsOf: children)
            case let .list(_, items):
                result += MemoryLayout<UInt64?>.stride + MemoryLayout<[[MarkdownDocBlock]]>.stride + array(items)
                for children in items {
                    result += array(children)
                    stack.append(contentsOf: children)
                }
            case let .table(table):
                result += MemoryLayout<MarkdownTableAST>.stride + array(table.align) + inlines(table.head) + array(table.rows)
                for row in table.rows { result += inlines(row) }
            }
        }
        return result
    }

    static func map(_ root: MarkdownBlockMap) -> Int {
        var result = 0
        var stack: [MarkdownBlockMap] = [root]
        while let current = stack.popLast() {
            result += header
            switch current {
            case .none: break
            case let .inline(span), let .code(span), let .diff(_, span), let .deepTail(_, span):
                result += MemoryLayout<MarkdownSpanMap>.stride + array(span.segments)
            case let .quote(children):
                result += MemoryLayout<[MarkdownBlockMap]>.stride + array(children)
                stack.append(contentsOf: children)
            case let .list(items):
                result += MemoryLayout<[[MarkdownBlockMap]]>.stride + array(items)
                for children in items {
                    result += array(children)
                    stack.append(contentsOf: children)
                }
            case let .table(head, rows):
                result += MemoryLayout<[[MarkdownSpanMap]]>.stride + MemoryLayout<[MarkdownSpanMap]>.stride
                result += spans(head) + array(rows)
                for row in rows { result += spans(row) }
            }
        }
        return result
    }

    static func tableTail(_ rows: [[MarkdownInline]], _ maps: [[MarkdownSpanMap]], settled: Int) -> Int {
        var bytes = array(rows) + array(maps)
        for row in rows.dropFirst(settled) { bytes += inlines(row) }
        for row in maps.dropFirst(settled) { bytes += spans(row) }
        return bytes
    }

    /// Child buffers of the suffix only. Top-level array capacities are
    /// charged separately so a streaming append need not walk old blocks.
    static func suffix(
        _ doc: MarkdownParsedDoc, _ meta: [MarkdownPreBlock],
        blockIndex: Int, sourceIndex: Int, settledItems: Int? = nil
    ) -> Int {
        if let settledItems,
           case let .list(_, items) = doc.blocks[blockIndex],
           case let .list(maps) = doc.maps[blockIndex] {
            // The same nested arrays and payloads survive on both sides of
            // the splice. Charge just the changed slots and outer capacities.
            var bytes = array(items) + array(maps) + meta[blockIndex].heapBytes()
            for item in items.dropFirst(settledItems) {
                bytes += array(item)
                for child in item { bytes += block(child) }
            }
            for item in maps.dropFirst(settledItems) {
                bytes += array(item)
                for child in item { bytes += map(child) }
            }
            return bytes + suffix(doc, meta, blockIndex: blockIndex + 1, sourceIndex: sourceIndex)
        }
        var result = 0
        for item in doc.blocks.dropFirst(blockIndex) { result += block(item) }
        for item in doc.maps.dropFirst(blockIndex) { result += map(item) }
        for item in doc.sources.dropFirst(sourceIndex) { result += item.language?.utf8.count ?? 0 }
        for item in meta.dropFirst(blockIndex) { result += item.heapBytes() }
        return result
    }

    /// Array slices can keep the original spare capacity. Rebuild only
    /// over-allocated buffers at rest and never touch the element payloads.
    static func trimSlack<T>(_ values: inout [T]) {
        guard values.capacity > values.count + values.count / 4 else { return }
        var tight: [T] = []
        tight.reserveCapacity(values.count)
        tight.append(contentsOf: values)
        if tight.capacity < values.capacity { values = tight }
    }

    static func topLevel(_ doc: MarkdownParsedDoc, _ meta: [MarkdownPreBlock]) -> Int {
        var total = 7 * header
        total += array(doc.blocks) + array(doc.maps) + array(doc.cuts)
        total += array(doc.tasks) + array(doc.sources) + array(doc.blockStarts)
        total += array(meta) + meta.count * MarkdownPreBlock.allocationBytes
        return total
    }
}
