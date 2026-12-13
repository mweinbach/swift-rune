// The headless document is a wire format. Use the same externally tagged
// variants, byte ranges, nullable fields and task tuple as Rust's serde model.
private enum MarkdownNodeTag: String, CodingKey {
    case text = "Text", code = "Code", emphasis = "Emphasis", strong = "Strong"
    case strikethrough = "Strikethrough", link = "Link", image = "Image", inlineMath = "InlineMath"
    case heading = "Heading", paragraph = "Paragraph", codeBlock = "CodeBlock", diagramBlock = "DiagramBlock"
    case mathBlock = "MathBlock", blockQuote = "BlockQuote", list = "List", table = "Table", thematicBreak = "ThematicBreak"
}

private enum MarkdownField: String, CodingKey {
    case text, url, title, children, source, alt, tex, level, inlines, id, language, code, kind
    case blocks, items, alignments, head, rows, task, start, end
    case orderedStart = "ordered_start"
}

private struct MarkdownByteRange: Codable {
    let value: Range<Int>
    init(_ range: Range<Int>) { value = range }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: MarkdownField.self)
        let start = try container.decode(Int.self, forKey: .start)
        let end = try container.decode(Int.self, forKey: .end)
        guard start >= 0, start <= end else {
            throw DecodingError.dataCorruptedError(forKey: .start, in: container, debugDescription: "Invalid UTF-8 source range")
        }
        value = start..<end
    }

    func encode(to encoder: Encoder) throws {
        guard value.lowerBound >= 0 else {
            throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath, debugDescription: "Negative source offset"))
        }
        var fields = encoder.container(keyedBy: MarkdownField.self)
        try fields.encode(value.lowerBound, forKey: .start)
        try fields.encode(value.upperBound, forKey: .end)
    }
}

private func markdownTag(_ container: KeyedDecodingContainer<MarkdownNodeTag>) throws -> MarkdownNodeTag {
    guard container.allKeys.count == 1, let tag = container.allKeys.first else {
        throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "Expected one Markdown node tag"))
    }
    return tag
}

extension MarkdownTaskBoxState: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        switch try container.decode(String.self) {
        case "Open": self = .open
        case "Active": self = .active
        case "Done": self = .done
        default: throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown Markdown task state")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .open: try container.encode("Open")
        case .active: try container.encode("Active")
        case .done: try container.encode("Done")
        }
    }
}

extension Headless.MarkdownInline: Codable {
    public init(from decoder: Decoder) throws {
        if let word = try? decoder.singleValueContainer().decode(String.self) {
            switch word {
            case "SoftBreak": self = .softBreak
            case "HardBreak": self = .hardBreak
            default:
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown Markdown break"))
            }
            return
        }
        let node = try decoder.container(keyedBy: MarkdownNodeTag.self)
        let tag = try markdownTag(node)
        switch tag {
        case .emphasis: self = .emphasis(try node.decode([Self].self, forKey: tag))
        case .strong: self = .strong(try node.decode([Self].self, forKey: tag))
        case .strikethrough: self = .strikethrough(try node.decode([Self].self, forKey: tag))
        default:
            let f = try node.nestedContainer(keyedBy: MarkdownField.self, forKey: tag)
            let source = try f.decode(MarkdownByteRange.self, forKey: .source).value
            switch tag {
            case .text: self = .text(text: try f.decode(String.self, forKey: .text), source: source)
            case .code: self = .code(text: try f.decode(String.self, forKey: .text), source: source)
            case .link:
                self = .link(url: try f.decode(String.self, forKey: .url), title: try f.decodeIfPresent(String.self, forKey: .title),
                             children: try f.decode([Self].self, forKey: .children), source: source)
            case .image:
                self = .image(url: try f.decode(String.self, forKey: .url), alt: try f.decode(String.self, forKey: .alt),
                              title: try f.decodeIfPresent(String.self, forKey: .title), source: source)
            case .inlineMath: self = .inlineMath(tex: try f.decode(String.self, forKey: .tex), source: source)
            default: throw DecodingError.dataCorruptedError(forKey: tag, in: node, debugDescription: "Expected inline content")
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        if self == .softBreak || self == .hardBreak {
            var container = encoder.singleValueContainer()
            try container.encode(self == .softBreak ? "SoftBreak" : "HardBreak")
            return
        }
        var node = encoder.container(keyedBy: MarkdownNodeTag.self)
        func fields(_ tag: MarkdownNodeTag, _ source: Range<Int>) throws -> KeyedEncodingContainer<MarkdownField> {
            var f = node.nestedContainer(keyedBy: MarkdownField.self, forKey: tag)
            try f.encode(MarkdownByteRange(source), forKey: .source)
            return f
        }
        switch self {
        case let .text(text, source):
            var f = try fields(.text, source)
            try f.encode(text, forKey: .text)
        case let .code(text, source):
            var f = try fields(.code, source)
            try f.encode(text, forKey: .text)
        case let .emphasis(children): try node.encode(children, forKey: .emphasis)
        case let .strong(children): try node.encode(children, forKey: .strong)
        case let .strikethrough(children): try node.encode(children, forKey: .strikethrough)
        case let .link(url, title, children, source):
            var f = try fields(.link, source)
            try f.encode(url, forKey: .url)
            try f.encode(title, forKey: .title)
            try f.encode(children, forKey: .children)
        case let .image(url, alt, title, source):
            var f = try fields(.image, source)
            try f.encode(url, forKey: .url)
            try f.encode(alt, forKey: .alt)
            try f.encode(title, forKey: .title)
        case let .inlineMath(tex, source):
            var f = try fields(.inlineMath, source)
            try f.encode(tex, forKey: .tex)
        case .softBreak, .hardBreak: break
        }
    }
}

extension Headless.MarkdownListItem: Codable {
    public init(from decoder: Decoder) throws {
        let f = try decoder.container(keyedBy: MarkdownField.self)
        blocks = try f.decode([Headless.MarkdownBlock].self, forKey: .blocks)
        source = try f.decode(MarkdownByteRange.self, forKey: .source).value
        if f.contains(.task), try !f.decodeNil(forKey: .task) {
            var tuple = try f.nestedUnkeyedContainer(forKey: .task)
            let state = try tuple.decode(Headless.MarkdownTaskState.self)
            let offset = try tuple.decode(Int.self)
            guard tuple.isAtEnd, offset >= 0 else {
                throw DecodingError.dataCorruptedError(forKey: .task, in: f, debugDescription: "Invalid Markdown task tuple")
            }
            task = (state, offset)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var f = encoder.container(keyedBy: MarkdownField.self)
        if let task {
            guard task.byteOffset >= 0 else {
                throw EncodingError.invalidValue(task.byteOffset, .init(codingPath: encoder.codingPath, debugDescription: "Negative task offset"))
            }
            var tuple = f.nestedUnkeyedContainer(forKey: .task)
            try tuple.encode(task.state)
            try tuple.encode(task.byteOffset)
        } else {
            try f.encodeNil(forKey: .task)
        }
        try f.encode(blocks, forKey: .blocks)
        try f.encode(MarkdownByteRange(source), forKey: .source)
    }
}

extension Headless.MarkdownBlock: Codable {
    public init(from decoder: Decoder) throws {
        let node = try decoder.container(keyedBy: MarkdownNodeTag.self)
        let tag = try markdownTag(node)
        let f = try node.nestedContainer(keyedBy: MarkdownField.self, forKey: tag)
        let source = try f.decode(MarkdownByteRange.self, forKey: .source).value
        typealias Inlines = [Headless.MarkdownInline]
        switch tag {
        case .heading:
            self = .heading(level: Int(try f.decode(UInt8.self, forKey: .level)),
                            inlines: try f.decode(Inlines.self, forKey: .inlines),
                            id: try f.decodeIfPresent(String.self, forKey: .id), source: source)
        case .paragraph:
            self = .paragraph(inlines: try f.decode(Inlines.self, forKey: .inlines), source: source)
        case .codeBlock:
            self = .codeBlock(language: try f.decodeIfPresent(String.self, forKey: .language),
                              code: try f.decode(String.self, forKey: .code), source: source)
        case .diagramBlock:
            self = .diagramBlock(kind: try f.decode(String.self, forKey: .kind),
                                 code: try f.decode(String.self, forKey: .code), source: source)
        case .mathBlock:
            self = .mathBlock(tex: try f.decode(String.self, forKey: .tex), source: source)
        case .blockQuote:
            self = .blockQuote(blocks: try f.decode([Self].self, forKey: .blocks), source: source)
        case .list:
            self = .list(orderedStart: try f.decodeIfPresent(UInt64.self, forKey: .orderedStart),
                         items: try f.decode([Headless.MarkdownListItem].self, forKey: .items), source: source)
        case .table:
            self = .table(alignments: try f.decode([Headless.MarkdownAlignment].self, forKey: .alignments),
                          head: try f.decode([Inlines].self, forKey: .head),
                          rows: try f.decode([[Inlines]].self, forKey: .rows), source: source)
        case .thematicBreak: self = .thematicBreak(source: source)
        default: throw DecodingError.dataCorruptedError(forKey: tag, in: node, debugDescription: "Expected a Markdown block")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var node = encoder.container(keyedBy: MarkdownNodeTag.self)
        let tag: MarkdownNodeTag = switch self {
        case .heading: .heading
        case .paragraph: .paragraph
        case .codeBlock: .codeBlock
        case .diagramBlock: .diagramBlock
        case .mathBlock: .mathBlock
        case .blockQuote: .blockQuote
        case .list: .list
        case .table: .table
        case .thematicBreak: .thematicBreak
        }
        var f = node.nestedContainer(keyedBy: MarkdownField.self, forKey: tag)
        try f.encode(MarkdownByteRange(source), forKey: .source)
        switch self {
        case let .heading(level, inlines, id, _):
            guard let level = UInt8(exactly: level) else {
                throw EncodingError.invalidValue(level, .init(codingPath: encoder.codingPath, debugDescription: "Invalid heading level"))
            }
            try f.encode(level, forKey: .level)
            try f.encode(inlines, forKey: .inlines)
            try f.encode(id, forKey: .id)
        case let .paragraph(inlines, _): try f.encode(inlines, forKey: .inlines)
        case let .codeBlock(language, code, _):
            try f.encode(language, forKey: .language)
            try f.encode(code, forKey: .code)
        case let .diagramBlock(kind, code, _):
            try f.encode(kind, forKey: .kind)
            try f.encode(code, forKey: .code)
        case let .mathBlock(tex, _): try f.encode(tex, forKey: .tex)
        case let .blockQuote(blocks, _): try f.encode(blocks, forKey: .blocks)
        case let .list(start, items, _):
            try f.encode(start, forKey: .orderedStart)
            try f.encode(items, forKey: .items)
        case let .table(alignments, head, rows, _):
            try f.encode(alignments, forKey: .alignments)
            try f.encode(head, forKey: .head)
            try f.encode(rows, forKey: .rows)
        case .thematicBreak: break
        }
    }
}
