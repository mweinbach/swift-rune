/// Checkpoint for an open GFM table. A complete newline settles a row
/// unless the streaming stabilizer is still repairing one of its cells.
internal struct MarkdownTableTail: Equatable, Sendable {
    let tableStart: Int
    let settledRows: Int
    let tailStart: Int
    let columns: Int

    private static let cellLimit = 1 << 18

    private static func hasBareCR(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        for i in bytes.indices where bytes[i] == 13 {
            if i + 1 < bytes.endIndex && bytes[i + 1] != 10 { return true }
        }
        return false
    }

    /// A partial delimiter is still editable, even if the streaming parser
    /// already has enough information to show the header.
    static func delimiterColumns(_ line: String) -> Int? {
        var bytes = line.utf8[...]
        if bytes.last == 13 { bytes = bytes.dropLast() }
        var indent = 0
        while bytes.first == 32 { bytes = bytes.dropFirst(); indent += 1 }
        guard indent <= 3, bytes.first != 9, bytes.contains(124) else { return nil }
        while bytes.last == 32 || bytes.last == 9 { bytes = bytes.dropLast() }
        if bytes.first == 124 { bytes = bytes.dropFirst() }
        if bytes.last == 124 { bytes = bytes.dropLast() }
        guard !bytes.isEmpty else { return nil }

        var columns = 0
        for cell in bytes.split(separator: 124, omittingEmptySubsequences: false) {
            var body = cell
            while body.first == 32 || body.first == 9 { body = body.dropFirst() }
            while body.last == 32 || body.last == 9 { body = body.dropLast() }
            if body.first == 58 { body = body.dropFirst() }
            if body.last == 58 { body = body.dropLast() }
            guard !body.isEmpty, body.allSatisfy({ $0 == 45 }) else { return nil }
            columns += 1
        }
        return columns
    }

    private static func body(
        _ bytes: Slice<UnsafeBufferPointer<UInt8>>, rows: Int
    ) -> (settled: Int, next: Int)? {
        guard !hasBareCR(bytes) else { return nil }
        var count = 0
        var next = bytes.startIndex
        for i in bytes.indices where bytes[i] == 10 {
            count += 1
            next = i + 1
        }
        if count == 0 { return rows <= 1 ? (0, next) : nil }
        if next == bytes.endIndex { return rows == count ? (count, next) : nil }
        return rows == count || rows == count + 1 ? (count, next) : nil
    }

    static func detect(
        _ source: String, doc: MarkdownParsedDoc, patchStart: Int?, streaming: Bool,
        patched: (String) -> Bool
    ) -> Self? {
        guard case let .table(table) = doc.blocks.last, case let .table(head, rows) = doc.maps.last,
              let start = doc.blockStarts.last, let cut = doc.cuts.last,
              cut.at == start, cut.blocks == doc.blocks.count - 1,
              start < source.utf8.count else { return nil }
        let columns = table.align.count
        guard columns > 0, columns <= MarkdownParser.maxTableColumns, table.head.count == columns,
              head.count == columns, rows.count == table.rows.count else { return nil }
        var text = source
        return text.withUTF8 { bytes in
            guard let header = bytes[start...].firstIndex(of: 10),
                  let delimiter = bytes[(header + 1)...].firstIndex(of: 10),
                  !hasBareCR(bytes[start...delimiter]),
                  delimiterColumns(String(decoding: bytes[(header + 1)..<delimiter], as: UTF8.self)) == columns,
                  let (settled, next) = body(bytes[(delimiter + 1)...], rows: rows.count),
                  patchStart.map({ $0 >= next }) ?? true,
                  settled <= (cellLimit - 1) / columns else { return nil }
            if streaming && next < bytes.count && patched(String(decoding: bytes[start..<next], as: UTF8.self)) {
                return nil
            }
            return Self(tableStart: start, settledRows: settled, tailStart: next, columns: columns)
        }
    }

    func alignment(in doc: MarkdownParsedDoc) -> [MarkdownTableAlign]? {
        guard case let .table(table) = doc.blocks.last else { return nil }
        return table.align
    }

    func canExtend(_ doc: MarkdownParsedDoc, from length: Int) -> Bool {
        guard tailStart <= length, settledRows <= (Self.cellLimit - 1) / columns,
              case let .table(table) = doc.blocks.last,
              case let .table(_, rows) = doc.maps.last,
              let start = doc.blockStarts.last else { return false }
        return table.align.count == columns && table.head.count == columns &&
            rows.count == table.rows.count && settledRows <= rows.count && start == tableStart
    }

    /// Keep the real header and settled rows in the cache. Only their column
    /// count and alignment affect how the unfinished rows parse.
    func miniature(_ source: String, alignment: [MarkdownTableAlign]) -> (text: String, prefix: Int)? {
        var text = source
        return text.withUTF8 { bytes in
            let tail = bytes[tailStart...]
            guard !Self.hasBareCR(tail) else { return nil }
            var input = "|" + String(repeating: "a|", count: columns) + "\n|"
            input.reserveCapacity(columns * 6 + 6 + tail.count)
            for value in alignment {
                switch value {
                case .start: input.append("-|")
                case .center: input.append(":-:|")
                case .end: input.append("-:|")
                }
            }
            input.append("\n")
            let prefix = input.utf8.count
            input.append(String(decoding: tail, as: UTF8.self))
            return (input, prefix)
        }
    }

    func next(
        miniature: String, prefix: Int, addedRows: Int, patchStart: Int?,
        streaming: Bool, patched: (String) -> Bool
    ) -> Self? {
        var text = miniature
        return text.withUTF8 { bytes in
            guard let (settled, end) = Self.body(bytes[prefix...], rows: addedRows) else { return nil }
            if settled == 0 { return self }
            if let patchStart, patchStart < end { return self }
            if streaming && end < bytes.count && patched(String(decoding: bytes[..<end], as: UTF8.self)) {
                return self
            }
            let count = settledRows + settled
            guard count <= (Self.cellLimit - 1) / columns else { return nil }
            return Self(tableStart: tableStart, settledRows: count, tailStart: tailStart + (end - prefix), columns: columns)
        }
    }
}
