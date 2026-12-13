import Foundation
#if canImport(simd)
import simd
#endif

// MARK: - Rich Text Model (crates/rune/src/edit/model.rs)

/// Inline formatting mark stored alongside `TextEdit` (`rune::Mark`).
public enum RichMark: Sendable, Hashable {
    case bold
    case italic
    case underline
    case strike
    case code
    case link(String)
    /// Atomic inline pill (`@file`, `@agent`, attachment) carrying an app id; its text is its label.
    case pill(String)
    /// Inline text colour stored as lowercase `#rrggbb` (sRGB hex) (`Mark::Color`).
    case color(String)

    public struct AllowMask: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let bold      = AllowMask(rawValue: 1 << 0)
        public static let italic    = AllowMask(rawValue: 1 << 1)
        public static let underline = AllowMask(rawValue: 1 << 2)
        public static let strike    = AllowMask(rawValue: 1 << 3)
        public static let code      = AllowMask(rawValue: 1 << 4)
        public static let link      = AllowMask(rawValue: 1 << 5)
        public static let pill      = AllowMask(rawValue: 1 << 6)
        public static let color     = AllowMask(rawValue: 1 << 7)
        /// Default allowed marks (all except `.color`, matching `TextEdit::DEFAULT_ALLOWED_MARKS`).
        public static let `default` = AllowMask(rawValue: 0x7F)
        public static let all       = AllowMask(rawValue: 0xFF)
    }

    public func sameKind(_ other: RichMark) -> Bool {
        switch (self, other) {
        case (.bold, .bold), (.italic, .italic), (.underline, .underline),
             (.strike, .strike), (.code, .code), (.link, .link), (.pill, .pill),
             (.color, .color):
            return true
        default:
            return false
        }
    }

    public var linkURL: String? {
        if case let .link(url) = self { return url }
        return nil
    }

    public var pillID: String? {
        if case let .pill(id) = self { return id }
        return nil
    }

    /// Normalized lowercase `#rrggbb` hex colour when `self` is `.color` (`Mark::color_hex`).
    public var colorHex: String? {
        if case let .color(hex) = self { return hex }
        return nil
    }

    public var isPill: Bool {
        if case .pill = self { return true }
        return false
    }

    public var kindOrder: UInt8 {
        switch self {
        case .bold: return 0
        case .italic: return 1
        case .underline: return 2
        case .strike: return 3
        case .code: return 4
        case .link: return 5
        case .pill: return 6
        case .color: return 7
        }
    }

    internal var allowBit: AllowMask {
        AllowMask(rawValue: 1 << kindOrder)
    }
}

/// Non-empty UTF-8 byte range `[start, end)` in `TextEdit.text` carrying an inline `RichMark` (`rune::MarkRange`).
public struct RichMarkRange: Sendable, Hashable {
    public var start: Int
    public var end: Int
    public var mark: RichMark

    public init(start: Int, end: Int, mark: RichMark) {
        self.start = start
        self.end = end
        self.mark = mark
    }

    public init(_ range: Range<Int>, _ mark: RichMark) {
        self.start = range.lowerBound
        self.end = range.upperBound
        self.mark = mark
    }

    public var range: Range<Int> { start..<end }
}

/// Paragraph-level block attribute for a `\n`-delimited line in `TextEdit` (`rune::Block`).
public enum Block: Sendable, Hashable {
    case paragraph
    case bullet(UInt8)
    case numbered(UInt8)
    case quote
    case code
    /// Heading paragraph at level `1...maxHeadingLevel` (HTML `<h1>`–`<h6>`) (`Block::Heading`).
    case heading(UInt8)
    /// Non-editable horizontal rule divider line (HTML `<hr>`) (`Block::Rule`).
    case rule

    public static let maxListLevel: UInt8 = 3
    /// Maximum heading level (`1...maxHeadingLevel`) for `Block.heading` (`MAX_HEADING_LEVEL`).
    public static let maxHeadingLevel: UInt8 = 6

    /// Block kinds a field keeps (`Block::kind_bit`): heading levels are gated individually.
    public struct AllowMask: OptionSet, Sendable, Hashable {
        public let rawValue: UInt16
        public init(rawValue: UInt16) { self.rawValue = rawValue }

        public static let paragraph = AllowMask(rawValue: 1 << 0)
        public static let bullet    = AllowMask(rawValue: 1 << 1)
        public static let numbered  = AllowMask(rawValue: 1 << 2)
        public static let quote     = AllowMask(rawValue: 1 << 3)
        public static let code      = AllowMask(rawValue: 1 << 4)
        public static let heading1  = AllowMask(rawValue: 1 << 5)
        public static let heading2  = AllowMask(rawValue: 1 << 6)
        public static let heading3  = AllowMask(rawValue: 1 << 7)
        public static let heading4  = AllowMask(rawValue: 1 << 8)
        public static let heading5  = AllowMask(rawValue: 1 << 9)
        public static let heading6  = AllowMask(rawValue: 1 << 10)
        /// Every heading level `1...6`.
        public static let headings  = AllowMask(rawValue: 0x3F << 5)
        public static let rule      = AllowMask(rawValue: 1 << 11)
        public static let all       = AllowMask(rawValue: 0xFFF)

        /// The mask allowing exactly `blocks` (plus `.paragraph`), as `TextEdit::allow_blocks` folds them.
        public init(blocks: [Block]) {
            self = blocks.reduce(AllowMask.paragraph) { $0.union($1.allowBit) }
        }
    }

    public var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }

    /// Heading level (`1...maxHeadingLevel`) when `self` is `.heading` (`Block::heading_level`).
    public var headingLevel: UInt8? {
        if case let .heading(l) = self { return min(max(l, 1), Self.maxHeadingLevel) }
        return nil
    }

    public var isRule: Bool { self == .rule }

    /// Clamps list nesting levels (`0...maxListLevel`) and heading levels (`1...maxHeadingLevel`)
    /// (`Block::normalize`).
    public func normalized() -> Block {
        switch self {
        case let .bullet(l): return .bullet(min(l, Self.maxListLevel))
        case let .numbered(l): return .numbered(min(l, Self.maxListLevel))
        case let .heading(l): return .heading(min(max(l, 1), Self.maxHeadingLevel))
        default: return self
        }
    }

    /// Default heading font size in points derived from a field's body `baseSize`
    /// (`Block::heading_size`).
    public func headingSize(baseSize: Float) -> Float? {
        guard let level = headingLevel else { return nil }
        let scale: Float
        switch level {
        case 1: scale = 1.5
        case 2: scale = 1.3
        case 3: scale = 1.15
        case 4: scale = 1.05
        case 5: scale = 1.0
        default: scale = 0.92
        }
        return max(1, (baseSize * scale).rounded())
    }

    public var isList: Bool {
        switch self {
        case .bullet, .numbered: return true
        default: return false
        }
    }

    public var listLevel: UInt8? {
        switch self {
        case let .bullet(l), let .numbered(l): return l
        default: return nil
        }
    }

    public func withLevel(_ level: UInt8) -> Block {
        let clamped = min(level, Self.maxListLevel)
        switch self {
        case .bullet: return .bullet(clamped)
        case .numbered: return .numbered(clamped)
        default: return self
        }
    }

    public func sameKind(_ other: Block) -> Bool {
        switch (self, other) {
        case (.paragraph, .paragraph), (.bullet, .bullet),
             (.numbered, .numbered), (.quote, .quote), (.code, .code), (.rule, .rule):
            return true
        case (.heading, .heading):
            // Distinct heading levels differ, so toggling H2 on an H1 switches levels.
            return headingLevel == other.headingLevel
        default:
            return false
        }
    }

    internal var kindOrder: UInt8 {
        switch self {
        case .paragraph: return 0
        case .bullet: return 1
        case .numbered: return 2
        case .quote: return 3
        case .code: return 4
        case .heading: return 5 + (headingLevel ?? 1) - 1
        case .rule: return 11
        }
    }

    internal var allowBit: AllowMask {
        AllowMask(rawValue: 1 << kindOrder)
    }

    /// Left indentation in logical points before pixel scaling (`Block::indent_pt`).
    public func indentPt(fontSize: Float) -> Float {
        let unit = max(18.0, (fontSize * 1.45).rounded())
        switch self {
        case .paragraph, .heading, .rule:
            return 0.0
        case let .bullet(l), let .numbered(l):
            return unit * Float(min(l, Self.maxListLevel) + 1)
        case .quote:
            return max(14.0, (fontSize * 1.1).rounded())
        case .code:
            return max(10.0, (fontSize * 0.75).rounded())
        }
    }
}

/// Paragraph slice of a `TextEdit` (`rune::ParagraphInfo`).
public struct ParagraphInfo: Sendable, Equatable {
    public var index: Int
    public var range: Range<Int>
    public var block: Block
    public var softBreak: Bool

    public init(index: Int, range: Range<Int>, block: Block, softBreak: Bool) {
        self.index = index
        self.range = range
        self.block = block
        self.softBreak = softBreak
    }
}

/// Visual palette for rich marks and block attributes inside a rich field (`rune::RichStyle`).
public struct RichStyle: Sendable, Equatable {
    public var codeFg: Color?
    public var codeBg: Color
    public var codeBlockBg: Color
    public var link: Color
    public var quoteBar: Color
    public var marker: Color?

    public init(
        codeFg: Color? = nil,
        codeBg: Color = oklcha(0.55, 0.02, 260.0, 0.16),
        codeBlockBg: Color = oklcha(0.5, 0.02, 260.0, 0.12),
        link: Color = oklch(0.68, 0.16, 250.0),
        quoteBar: Color = oklcha(0.6, 0.04, 255.0, 0.45),
        marker: Color? = nil
    ) {
        self.codeFg = codeFg
        self.codeBg = codeBg
        self.codeBlockBg = codeBlockBg
        self.link = link
        self.quoteBar = quoteBar
        self.marker = marker
    }
}

// MARK: - Pending Typing Style & Visual Caret Motion State

/// Pending inline marks armed at a specific `(anchor, cursor)` (`crates/rune/src/edit/typing.rs`).
internal enum TypingStyle: Sendable, Equatable {
    case inherited
    case armed(anchor: Int, focus: Int, marks: [RichMark])

    func at(anchor: Int, cursor: Int) -> [RichMark]? {
        if case let .armed(a, f, marks) = self, a == anchor && f == cursor {
            return marks
        }
        return nil
    }

    mutating func takeAt(anchor: Int, cursor: Int) -> [RichMark]? {
        let cur = self
        self = .inherited
        if case let .armed(a, f, marks) = cur, a == anchor && f == cursor {
            return marks
        }
        return nil
    }
}

/// Kept horizontal goal for consecutive vertical caret motion (`crates/rune/src/edit/caret_motion.rs`).
public enum CaretColumn: Sendable, Equatable {
    case free
    case kept(Float)

    public var goal: Float? {
        if case let .kept(x) = self { return x }
        return nil
    }
}

/// Downstream/upstream affinity at a soft-wrapped visual line boundary (`parley::Affinity`).
public enum TextAffinity: Sendable, Hashable {
    case downstream
    case upstream
}

// MARK: - Rich Text Editing API on TextEdit

extension TextEdit {
    /// Constructs a `TextEdit` from raw parts (syncing blocks, pills, and marks invariants).
    /// Passing any `RichMark.color` enables text colours on the returned field.
    public static func fromRichParts(
        text: String,
        richMarks: [RichMarkRange] = [],
        blocks: [Block] = [],
        softBreaks: [Int] = [],
        multiline: Bool = true
    ) -> TextEdit {
        var edit = TextEdit(text, multiline: multiline)
        edit.isRichEnabled = true
        if richMarks.contains(where: { $0.mark.colorHex != nil }) {
            edit.allowColor = true
            edit.allowedRichMarks = .all
        }
        edit.richMarks = richMarks
        edit.blocks = blocks
        edit.softBreaks = softBreaks
        edit.syncRichInvariants()
        let end = edit.text.utf8.count
        edit.setSelectionRaw(anchor: end, cursor: end)
        edit.snapOffRules(forward: false)
        return edit
    }

    internal static func fromParsedHTML(
        text: String,
        richMarks: [RichMarkRange],
        blocks: [Block],
        softBreaks: [Int]
    ) -> TextEdit {
        var edit = TextEdit(text, multiline: true)
        edit.isRichEnabled = true
        edit.allowColor = true
        edit.allowedRichMarks = .all
        edit.richMarks = richMarks
        edit.blocks = blocks
        edit.softBreaks = softBreaks
        edit.syncRichInvariants()
        let end = edit.text.utf8.count
        edit.setSelectionRaw(anchor: end, cursor: end)
        edit.snapOffRules(forward: false)
        return edit
    }

    internal var effectiveAllowedRichMarks: RichMark.AllowMask {
        if let mask = allowedRichMarks {
            return mask.union(.pill)
        }
        return allowColor ? .all : .default
    }

    /// Replaces inline rich marks without adding an undo step. The editor
    /// normalizes UTF-8 boundaries, pills, and the active formatting policy.
    public mutating func setMarks(_ marks: [RichMarkRange]) {
        richMarks = marks
        syncRichInvariants()
    }

    /// Replaces per-paragraph attributes without adding an undo step.
    /// Missing rows use the paragraph style. Excess rows are discarded.
    public mutating func setBlocks(_ blocks: [Block]) {
        self.blocks = blocks
        syncRichInvariants()
    }

    /// Resume inheriting the surrounding marks for newly inserted text.
    public mutating func clearTypingStyle() {
        typingStyle = .inherited
    }

    /// Replaces the soft-break paragraph flags without recording an undo step (`edit/rich.rs`, `set_soft_breaks`).
    public mutating func setSoftBreaks(_ breaks: [Int]) {
        softBreaks = breaks
        syncRichInvariants()
    }

    /// Builder variant of `setSoftBreaks(_:)` (`edit/rich.rs`, `with_soft_breaks`).
    public func withSoftBreaks(_ breaks: [Int]) -> TextEdit {
        var copy = self
        copy.setSoftBreaks(breaks)
        return copy
    }

    /// Enables rich formatting marks/blocks fluently.
    public func rich(_ enabled: Bool = true) -> TextEdit {
        var copy = self
        copy.isRichEnabled = enabled
        copy.syncRichInvariants()
        return copy
    }

    /// Limits which inline `RichMark` kinds may be stored or toggled (`.pill` is always allowed).
    public func allowRichMarks(_ mask: RichMark.AllowMask) -> TextEdit {
        var copy = self
        let withPill = mask.union(.pill)
        copy.allowedRichMarks = withPill
        copy.allowColor = withPill.contains(.color)
        copy.syncRichInvariants()
        return copy
    }

    /// Opt into or out of `RichMark.color` inline text colours (`TextEdit::allow_color`).
    public func allowColor(_ on: Bool) -> TextEdit {
        var copy = self
        var mask = copy.allowedRichMarks ?? .default
        if on {
            mask.insert(.color)
        } else {
            mask.remove(.color)
        }
        copy.allowedRichMarks = mask
        copy.allowColor = on
        copy.syncRichInvariants()
        return copy
    }

    /// Limits which `Block` kinds may be applied.
    public func allowBlocks(_ mask: Block.AllowMask) -> TextEdit {
        var copy = self
        copy.allowedBlocks = mask
        copy.syncRichInvariants()
        return copy
    }

    public func allowsRichMark(_ mark: RichMark) -> Bool {
        guard isRichEnabled else { return false }
        return effectiveAllowedRichMarks.contains(mark.allowBit)
    }

    public func allowsBlock(_ block: Block) -> Bool {
        guard isRichEnabled else { return false }
        guard let allowedBlocks else { return true }
        return allowedBlocks.contains(block.allowBit)
    }

    /// Ordered pill byte ranges and IDs currently in `text`.
    public var pills: [(range: Range<Int>, id: String)] {
        let len = text.utf8.count
        return richMarks.compactMap { m in
            guard let id = m.mark.pillID else { return nil }
            guard m.start >= 0 && m.start < m.end && m.end <= len else { return nil }
            let lo = stringIndex(forUTF8Offset: m.start)
            let hi = stringIndex(forUTF8Offset: m.end)
            guard !text[lo..<hi].contains("\n") else { return nil }
            return (m.start..<m.end, id)
        }
    }

    internal func clampScalarBoundary(_ utf8Offset: Int) -> Int {
        var clamped = min(max(0, utf8Offset), textByteCount)
        guard clamped > 0, clamped < textByteCount else { return clamped }
        return withUTF8 { bytes in
            while clamped > 0 && bytes[clamped] & 0xc0 == 0x80 { clamped -= 1 }
            return clamped
        }
    }

    internal func pillBefore(_ utf8Offset: Int) -> Int? {
        richMarks.first { $0.mark.isPill && $0.start < utf8Offset && utf8Offset <= $0.end }?.start
    }

    internal func pillAfter(_ utf8Offset: Int) -> Int? {
        richMarks.first { $0.mark.isPill && $0.start <= utf8Offset && utf8Offset < $0.end }?.end
    }

    internal func pillAround(_ utf8Offset: Int) -> (Int, Int)? {
        if let hit = richMarks.first(where: { $0.mark.isPill && $0.start < utf8Offset && utf8Offset < $0.end }) {
            return (hit.start, hit.end)
        }
        return nil
    }

    internal func outOfPill(_ utf8Offset: Int, forward: Bool) -> Int {
        if let (s, e) = pillAround(utf8Offset) {
            return forward ? e : s
        }
        return utf8Offset
    }

    internal func coverPills(_ a: Int, _ b: Int) -> (Int, Int) {
        if a == b {
            let p = outOfPill(a, forward: true)
            return (p, p)
        }
        let lo = min(a, b)
        let hi = max(a, b)
        return (outOfPill(lo, forward: false), outOfPill(hi, forward: true))
    }

    internal mutating func snapToPills() {
        snapToDisplayTransforms()
        guard richMarks.contains(where: { $0.mark.isPill }) else { return }
        if anchor == cursor {
            if let (s, e) = pillAround(cursor) {
                let to = (cursor - s < e - cursor) ? s : e
                setSelectionRaw(anchor: to, cursor: to)
            }
        } else {
            let forward = cursor > anchor
            let nextA = outOfPill(anchor, forward: !forward)
            let nextC = outOfPill(cursor, forward: forward)
            setSelectionRaw(anchor: nextA, cursor: nextC)
        }
    }

    /// Synchronizes `blocks`, `softBreaks`, `richMarks`, `typingStyle`, and pill clamping.
    public mutating func syncRichInvariants() {
        let clampedA = clampScalarBoundary(anchor)
        let clampedC = clampScalarBoundary(cursor)
        if clampedA != anchor || clampedC != cursor {
            setSelectionRaw(anchor: clampedA, cursor: clampedC)
        }
        if isSecure {
            secondaryCaretsStorage.removeAll()
            richMarks.removeAll()
            blockStorage = SparseBlocks(count: 0)
            softBreaks.removeAll()
            typingStyle = .inherited
            syncDisplayTransforms()
            return
        }
        syncDisplayTransforms()
        let lineCount = 1 + text.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        blockStorage.sync(lines: lineCount, allowed: allowedBlocks, text: text)
        if !softBreaks.isEmpty {
            let next = Array(Set(softBreaks.filter {
                $0 > 0 && $0 < lineCount && blockStorage[$0] != .rule && blockStorage[$0 - 1] != .rule
            })).sorted()
            if softBreaks != next { softBreaks = next }
        }
        normalizeRichMarks()
        normalizeCarets()

        let anchorLine = lineIndexOfUTF8(anchor)
        let anchorBlk = anchorLine < blockStorage.count ? blockStorage[anchorLine] : .paragraph
        if typingStyle.at(anchor: anchor, cursor: cursor) == nil || anchorBlk == .code || anchorBlk == .rule {
            typingStyle = .inherited
        } else if case let .armed(a, f, ms) = typingStyle {
            let allowed = effectiveAllowedRichMarks
            typingStyle = .armed(anchor: a, focus: f, marks: ms.filter {
                allowed.contains($0.allowBit) && !(anchorBlk.isHeading && $0 == .bold)
            })
        }
    }

    internal mutating func normalizeRichMarks() {
        guard !richMarks.isEmpty else { return }
        let original = richMarks
        var richMarks = original
        defer {
            // Retain the existing buffer if normalizing a valid edit changed nothing.
            if richMarks != original { self.richMarks = richMarks }
        }
        let allowed = effectiveAllowedRichMarks
        richMarks.removeAll { !allowed.contains($0.mark.allowBit) }
        guard !richMarks.isEmpty else { return }

        let len = text.utf8.count
        for i in richMarks.indices {
            richMarks[i].start = clampScalarBoundary(richMarks[i].start)
            richMarks[i].end = clampScalarBoundary(richMarks[i].end)
        }
        richMarks.removeAll { $0.start >= $0.end || $0.end > len }

        // Strip all inline marks from `Block.code` and `Block.rule` lines, and redundant
        // `RichMark.bold` from `Block.heading` lines (headings are inherently bold).
        if blockStorage.hasOverride(where: { $0 == .code || $0 == .rule || $0.isHeading }) {
            var stripAll: [Range<Int>] = []
            var stripBold: [Range<Int>] = []
            func pushLine(_ blk: Block, _ range: Range<Int>) {
                if blk == .code || blk == .rule {
                    stripAll.append(range)
                    stripBold.append(range)
                } else if blk.isHeading {
                    stripBold.append(range)
                }
            }
            var lineStart = 0
            var idx = 0
            for (i, b) in text.utf8.enumerated() {
                if b == 0x0A {
                    pushLine(idx < blockStorage.count ? blockStorage[idx] : .paragraph, lineStart..<(i + 1))
                    lineStart = i + 1
                    idx += 1
                }
            }
            pushLine(idx < blockStorage.count ? blockStorage[idx] : .paragraph, lineStart..<len)
            if !stripBold.isEmpty {
                var cut: [RichMarkRange] = []
                cut.reserveCapacity(richMarks.count)
                for m in richMarks {
                    let excluded = m.mark == .bold ? stripBold : stripAll
                    var start = m.start
                    for cr in excluded {
                        if cr.upperBound <= start { continue }
                        if cr.lowerBound >= m.end { break }
                        if start < cr.lowerBound {
                            cut.append(RichMarkRange(start: start, end: cr.lowerBound, mark: m.mark))
                        }
                        start = max(start, cr.upperBound)
                    }
                    if start < m.end {
                        cut.append(RichMarkRange(start: start, end: m.end, mark: m.mark))
                    }
                }
                richMarks = cut
            }
        }

        // Partition by mark kind order `0...7`.
        var byKind: [[RichMarkRange]] = Array(repeating: [], count: 8)
        for var m in richMarks where m.start < m.end {
            if case let .color(raw) = m.mark {
                guard let norm = HTMLColor.normalizeHex(raw) else { continue }
                m.mark = .color(norm)
            }
            byKind[Int(m.mark.kindOrder)].append(m)
        }

        var merged: [RichMarkRange] = []
        for (kindIdx, var list) in byKind.enumerated() where !list.isEmpty {
            if kindIdx == 6 {
                // Pills never span newlines and never overlap/merge.
                list.sort { ($0.start, $0.end) < ($1.start, $1.end) }
                var end = 0
                for m in list {
                    if m.start >= end {
                        let lo = stringIndex(forUTF8Offset: m.start)
                        let hi = stringIndex(forUTF8Offset: m.end)
                        if !text[lo..<hi].contains("\n") {
                            end = m.end
                            merged.append(m)
                        }
                    }
                }
            } else if kindIdx == 5 || kindIdx == 7 {
                // Links / Colors: later entry overwrites overlapping slice of earlier entries, adjacent equal values merge.
                var resolved: [RichMarkRange] = []
                var scratch: [RichMarkRange] = []
                for entry in list {
                    scratch.removeAll(keepingCapacity: true)
                    scratch.reserveCapacity(resolved.count + 1)
                    for old in resolved {
                        if old.end <= entry.start || old.start >= entry.end {
                            scratch.append(old)
                        } else {
                            if old.start < entry.start {
                                scratch.append(RichMarkRange(start: old.start, end: entry.start, mark: old.mark))
                            }
                            if old.end > entry.end {
                                scratch.append(RichMarkRange(start: entry.end, end: old.end, mark: old.mark))
                            }
                        }
                    }
                    scratch.append(entry)
                    swap(&resolved, &scratch)
                }
                resolved.sort { ($0.start, $0.end) < ($1.start, $1.end) }
                if var cur = resolved.first {
                    for m in resolved.dropFirst() {
                        if m.mark == cur.mark && m.start <= cur.end {
                            cur.end = max(cur.end, m.end)
                        } else {
                            merged.append(cur)
                            cur = m
                        }
                    }
                    merged.append(cur)
                }
            } else {
                list.sort { ($0.start, $0.end) < ($1.start, $1.end) }
                if var cur = list.first {
                    for m in list.dropFirst() {
                        if m.start <= cur.end {
                            cur.end = max(cur.end, m.end)
                        } else {
                            merged.append(cur)
                            cur = m
                        }
                    }
                    merged.append(cur)
                }
            }
        }

        merged.sort { ($0.start, $0.end, $0.mark.kindOrder) < ($1.start, $1.end, $1.mark.kindOrder) }
        richMarks = merged
    }

    internal func inheritedRichMarks(at pos: Int) -> [RichMark] {
        guard !richMarks.isEmpty else { return [] }
        let lineIdx = lineIndexOfUTF8(pos)
        if lineIdx < blockStorage.count && (blockStorage[lineIdx] == .code || blockStorage[lineIdx] == .rule) {
            return []
        }
        let lineStart = lineRangeUTF8(of: lineIdx).lowerBound
        guard pos > lineStart else { return [] }
        var out: [RichMark] = []
        for m in richMarks {
            if m.start < pos && pos <= m.end && !m.mark.isPill && !out.contains(where: { $0.sameKind(m.mark) }) {
                out.append(m.mark)
            }
        }
        return out
    }

    internal func replacementMarks(for range: Range<Int>) -> [RichMark] {
        let a = range.lowerBound
        let b = range.upperBound
        if a < b {
            let lineIdx = lineIndexOfUTF8(a)
            if lineIdx < blockStorage.count && (blockStorage[lineIdx] == .code || blockStorage[lineIdx] == .rule) {
                return []
            }
            return richMarks.filter { $0.start <= a && a < $0.end }.map(\.mark)
        }
        return inheritedRichMarks(at: a)
    }

    private static func markMatches(_ present: RichMark, query: RichMark) -> Bool {
        switch (present, query) {
        case (.link, .link(let u)) where u.isEmpty:
            return true
        case (.color, .color(let c)) where c.isEmpty:
            return true
        case (.color(let a), .color(let b)):
            return a == b || HTMLColor.normalizeHex(b) == a
        default:
            return present == query
        }
    }

    private func rangeHasRichMark(_ start: Int, _ end: Int, _ mark: RichMark) -> Bool {
        guard start < end else { return false }
        if mark == .bold && blockStorage.hasOverride(where: \.isHeading) {
            // Headings are inherently bold, so `start..<end` counts as bold when every non-heading
            // line slice within it is covered by `RichMark.bold`.
            let first = lineIndexOfUTF8(start)
            let last = lineIndexOfUTF8(max(0, end - 1))
            for idx in first...max(first, last) {
                if (idx < blockStorage.count ? blockStorage[idx] : .paragraph).isHeading { continue }
                let lr = lineRangeUTF8(of: idx)
                let subS = max(lr.lowerBound, start)
                let subE = min(lr.upperBound, end)
                if subS < subE && !richMarks.contains(where: { $0.mark == .bold && $0.start <= subS && subE <= $0.end }) {
                    return false
                }
            }
            return allowsRichMark(.bold)
        }
        return richMarks.contains { m in
            Self.markMatches(m.mark, query: mark) && m.start <= start && end <= m.end
        }
    }

    /// Active inline marks at the caret (including pending typing style) or covering the whole selection.
    /// `Block.heading` lines report `RichMark.bold` as active (when the field allows bold).
    public func activeRichMarks() -> [RichMark] {
        let range = selectedUTF8Range
        if range.isEmpty {
            let lineIdx = lineIndexOfUTF8(range.lowerBound)
            let blk = lineIdx < blockStorage.count ? blockStorage[lineIdx] : .paragraph
            if blk == .code || blk == .rule {
                return []
            }
            var out = typingStyle.at(anchor: anchor, cursor: cursor) ?? inheritedRichMarks(at: range.lowerBound)
            if blk.isHeading && allowsRichMark(.bold) && !out.contains(.bold) {
                out.insert(.bold, at: 0)
            }
            return out
        }
        var out: [RichMark] = []
        for m in richMarks {
            if m.start <= range.lowerBound && range.upperBound <= m.end && !out.contains(m.mark) {
                out.append(m.mark)
            }
        }
        if allowsRichMark(.bold) && !out.contains(.bold) && blockStorage.hasOverride(where: \.isHeading)
            && rangeHasRichMark(range.lowerBound, range.upperBound, .bold) {
            out.insert(.bold, at: 0)
        }
        return out
    }

    /// Whether `mark` is active at caret or covers whole selection
    /// (`RichMark.link("")` checks any link; `RichMark.color("")` checks any colour).
    public func hasRichMark(_ mark: RichMark) -> Bool {
        activeRichMarks().contains { Self.markMatches($0, query: mark) }
    }

    /// Active `RichMark.link` URL at caret or covering whole selection.
    public var activeLink: String? {
        let range = selectedUTF8Range
        if range.isEmpty {
            if let armed = typingStyle.at(anchor: anchor, cursor: cursor) {
                return armed.compactMap(\.linkURL).first
            }
            let lineIdx = lineIndexOfUTF8(range.lowerBound)
            if (lineIdx < blockStorage.count && (blockStorage[lineIdx] == .code || blockStorage[lineIdx] == .rule)) || range.lowerBound <= lineRangeUTF8(of: lineIdx).lowerBound {
                return nil
            }
            return richMarks.first(where: { $0.start < range.lowerBound && range.lowerBound <= $0.end && $0.mark.linkURL != nil })?.mark.linkURL
        }
        return richMarks.first(where: { $0.start <= range.lowerBound && range.upperBound <= $0.end && $0.mark.linkURL != nil })?.mark.linkURL
    }

    /// Normalized lowercase `#rrggbb` hex colour of the active `RichMark.color` at the caret
    /// (including pending typing style) or covering the whole selection, if any (`TextEdit::active_color`).
    public var activeColor: String? {
        let range = selectedUTF8Range
        if range.isEmpty {
            let lineIdx = lineIndexOfUTF8(range.lowerBound)
            if lineIdx < blockStorage.count && (blockStorage[lineIdx] == .code || blockStorage[lineIdx] == .rule) {
                return nil
            }
            if let armed = typingStyle.at(anchor: anchor, cursor: cursor) {
                return armed.compactMap(\.colorHex).first
            }
            if range.lowerBound <= lineRangeUTF8(of: lineIdx).lowerBound {
                return nil
            }
            return richMarks.first(where: { $0.start < range.lowerBound && range.lowerBound <= $0.end && $0.mark.colorHex != nil })?.mark.colorHex
        }
        return richMarks.first(where: { $0.start <= range.lowerBound && range.upperBound <= $0.end && $0.mark.colorHex != nil })?.mark.colorHex
    }

    private mutating func editTypingStyle(at pos: Int, _ body: (inout [RichMark]) -> Void) {
        let lineIdx = lineIndexOfUTF8(pos)
        let blk = lineIdx < blockStorage.count ? blockStorage[lineIdx] : .paragraph
        if blk == .code || blk == .rule { return }
        var active = activeRichMarks()
        body(&active)
        if blk.isHeading { active.removeAll { $0 == .bold } }
        typingStyle = .armed(anchor: anchor, focus: cursor, marks: active)
    }

    public mutating func toggleMark(_ rawMark: RichMark) {
        guard !isSecure && allowsRichMark(rawMark) else { return }
        let mark: RichMark
        switch rawMark {
        case .color(let raw) where raw.isEmpty:
            mark = rawMark
        case .color(let raw):
            guard let norm = HTMLColor.normalizeHex(raw) else { return }
            mark = .color(norm)
        default:
            mark = rawMark
        }
        let emptyColor = (mark == .color(""))
        syncRichInvariants()
        if mark == .bold && selectionAllHeadings() { return }
        let r = selectedUTF8Range
        if r.isEmpty {
            if !mark.isPill {
                editTypingStyle(at: r.lowerBound) { active in
                    if let idx = active.firstIndex(where: { $0.sameKind(mark) }) {
                        if active[idx] == mark || mark == .link("") || emptyColor {
                            active.remove(at: idx)
                        } else {
                            active[idx] = mark
                        }
                    } else if !emptyColor {
                        active.append(mark)
                    }
                }
            }
            return
        }
        if rangeHasRichMark(r.lowerBound, r.upperBound, mark) {
            removeMark(mark)
        } else if !emptyColor {
            setMark(mark)
        }
    }

    public mutating func setMark(_ rawMark: RichMark) {
        guard !isSecure && allowsRichMark(rawMark) else { return }
        let mark: RichMark
        if case let .color(raw) = rawMark {
            guard let norm = HTMLColor.normalizeHex(raw) else { return }
            mark = .color(norm)
        } else {
            mark = rawMark
        }
        syncRichInvariants()
        if mark == .bold && selectionAllHeadings() { return }
        let r = selectedUTF8Range
        if r.isEmpty {
            if !mark.isPill {
                editTypingStyle(at: r.lowerBound) { active in
                    if let idx = active.firstIndex(where: { $0.sameKind(mark) }) {
                        active[idx] = mark
                    } else {
                        active.append(mark)
                    }
                }
            }
            return
        }
        let before = captureUndoBaseline()
        if mark.isPill {
            richMarks.removeAll { $0.mark.isPill && $0.end > r.lowerBound && $0.start < r.upperBound }
        }
        richMarks.append(RichMarkRange(start: r.lowerBound, end: r.upperBound, mark: mark))
        typingStyle = .inherited
        normalizeRichMarks()
        recordUndoChange(before: before, kind: .other)
    }

    public mutating func removeMark(_ mark: RichMark) {
        guard !isSecure && isRichEnabled else { return }
        syncRichInvariants()
        if mark == .bold && selectionAllHeadings() { return }
        let r = selectedUTF8Range
        if r.isEmpty {
            editTypingStyle(at: r.lowerBound) { active in active.removeAll { $0.sameKind(mark) } }
            return
        }
        let before = captureUndoBaseline()
        var next: [RichMarkRange] = []
        next.reserveCapacity(richMarks.count)
        for m in richMarks {
            if !m.mark.sameKind(mark) || m.end <= r.lowerBound || m.start >= r.upperBound {
                next.append(m)
            } else if m.mark.isPill {
                // Pill drops whole; label text remains.
            } else {
                if m.start < r.lowerBound {
                    next.append(RichMarkRange(start: m.start, end: r.lowerBound, mark: m.mark))
                }
                if m.end > r.upperBound {
                    next.append(RichMarkRange(start: r.upperBound, end: m.end, mark: m.mark))
                }
            }
        }
        richMarks = next
        typingStyle = .inherited
        normalizeRichMarks()
        recordUndoChange(before: before, kind: .other)
    }

    public mutating func setLink(_ url: String?) {
        let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = trimmed, !u.isEmpty {
            setMark(.link(u))
        } else {
            removeMark(.link(""))
        }
    }

    /// Apply or remove a `RichMark.color` on the selection (or pending typing style when empty)
    /// (`TextEdit::set_color`). Accepts `#rgb` or `#rrggbb` in either case; `nil` or `""` removes colour.
    public mutating func setColor(_ color: String?) {
        let trimmed = color?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw = trimmed, !raw.isEmpty {
            if let hex = HTMLColor.normalizeHex(raw) {
                setMark(.color(hex))
            }
        } else {
            removeMark(.color(""))
        }
    }

    /// Return the current selection as plain text, replacing each wholly contained `RichMark.pill`
    /// with `pillText(id)` when it returns non-nil, and keeping the pill's label otherwise
    /// (`TextEdit::selected_with_pills`).
    public func selectedWithPills(_ pillText: (String) -> String?) -> String {
        let r = selectedUTF8Range
        let a = r.lowerBound
        let b = r.upperBound
        guard a < b && !isSecure else { return "" }
        var out = ""
        out.reserveCapacity(b - a)
        var at = a
        for pill in pills {
            if pill.range.upperBound <= a { continue }
            if pill.range.lowerBound >= b { break }
            if pill.range.lowerBound < at || pill.range.upperBound > b { continue }
            if at < pill.range.lowerBound {
                let sIdx = stringIndex(forUTF8Offset: at)
                let eIdx = stringIndex(forUTF8Offset: pill.range.lowerBound)
                out.append(contentsOf: text[sIdx..<eIdx])
            }
            if let replacement = pillText(pill.id) {
                out.append(replacement)
            } else {
                let sIdx = stringIndex(forUTF8Offset: pill.range.lowerBound)
                let eIdx = stringIndex(forUTF8Offset: pill.range.upperBound)
                out.append(contentsOf: text[sIdx..<eIdx])
            }
            at = pill.range.upperBound
        }
        if at < b {
            let sIdx = stringIndex(forUTF8Offset: at)
            let eIdx = stringIndex(forUTF8Offset: b)
            out.append(contentsOf: text[sIdx..<eIdx])
        }
        return out
    }

    /// Inserts an atomic `RichMark.pill(id)` replacing the selection, collapsing caret after it.
    public mutating func insertPill(id: String, label: String) {
        replaceWithPill(range: selectedUTF8Range, id: id, label: label)
    }

    /// Replaces `range` with `label` marked as `RichMark.pill(id)`.
    public mutating func replaceWithPill(range: Range<Int>, id: String, label: String) {
        guard !isSecure && !label.isEmpty else { return }
        // Flatten each Unicode control scalar separately, including CRLF and C1.
        var cleanLabel = ""
        cleanLabel.reserveCapacity(label.utf8.count)
        for scalar in label.unicodeScalars {
            let flat = scalar.properties.generalCategory == .control || scalar == "\u{2028}" || scalar == "\u{2029}"
            cleanLabel.unicodeScalars.append(flat ? " " : scalar)
        }
        syncRichInvariants()
        // The pill replaces one range: extra carets would be left pointing into it (`46dfcd834`).
        _ = clearExtraCarets()
        breakHistoryGroup()
        let before = captureUndoBaseline()
        let lo = clampScalarBoundary(min(range.lowerBound, range.upperBound))
        let hi = clampScalarBoundary(max(range.lowerBound, range.upperBound))
        let covered = coverPills(lo, hi)
        typingStyle = .inherited
        applyRichReplace(
            range: covered.0..<covered.1,
            replacement: cleanLabel,
            insertedMarks: [],
            newLineBlock: nil,
            markNewLinesSoft: false
        )
        let pillEnd = covered.0 + cleanLabel.utf8.count
        richMarks.append(RichMarkRange(start: covered.0, end: pillEnd, mark: .pill(id)))
        normalizeRichMarks()
        setSelectionRaw(anchor: pillEnd, cursor: pillEnd)
        recordUndoChange(before: before, kind: .other)
    }

    // MARK: - Rich Replace Engine (text + richMarks + blocks + softBreaks)

    internal mutating func applyRichReplace(
        range: Range<Int>,
        replacement s: String,
        insertedMarks: [RichMark],
        newLineBlock: Block?,
        markNewLinesSoft: Bool
    ) {
        let a = range.lowerBound
        let b = range.upperBound
        let delLen = b - a
        let insLen = s.utf8.count

        if richMarks.isEmpty && insertedMarks.isEmpty && softBreaks.isEmpty && !markNewLinesSoft
            && (newLineBlock == nil || newLineBlock == .paragraph)
            && blockStorage.isPlain {
            let removed = text.utf8[text.utf8.index(text.utf8.startIndex, offsetBy: a)..<text.utf8.index(text.utf8.startIndex, offsetBy: b)]
                .reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            let added = s.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            var nextText = text
            let sIdx = nextText.utf8.index(nextText.utf8.startIndex, offsetBy: a)
            let eIdx = nextText.utf8.index(nextText.utf8.startIndex, offsetBy: b)
            nextText.replaceSubrange(sIdx..<eIdx, with: s)
            setTextStorageRaw(nextText)
            noteTextReplace(a, b, insLen)
            let nextLines = max(1, blockStorage.count + added - removed)
            blockStorage = SparseBlocks(count: isSecure ? 0 : nextLines)
            setSelectionRaw(anchor: a + insLen, cursor: a + insLen)
            return
        }

        let lineA = lineIndexOfUTF8(a)
        let lineB = lineIndexOfUTF8(b)
        let lineARange = lineRangeUTF8(of: lineA)
        let lineBRange = lineRangeUTF8(of: lineB)

        let mergeTakeB = lineA < lineB && lineARange.isEmpty && a == lineARange.lowerBound && b == lineBRange.lowerBound
        let mergedBlock = mergeTakeB
            ? (lineB < blockStorage.count ? blockStorage[lineB] : .paragraph)
            : (lineA < blockStorage.count ? blockStorage[lineA] : .paragraph)
        let mergedSoft = mergeTakeB
            ? (softBreaks.contains(lineB) && lineA > 0)
            : softBreaks.contains(lineA)

        let removedLines = lineB - lineA
        let addedLines = s.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        let nextLineBlk = newLineBlock ?? (mergedBlock == .code ? Block.code : Block.paragraph)

        blockStorage.spliceLines(
            lineA...lineB, merged: mergedBlock, inserted: addedLines, continuation: nextLineBlk
        )

        var nextSoft: [Int] = []
        for sb in softBreaks {
            if sb < lineA {
                nextSoft.append(sb)
            } else if sb > lineB {
                let shifted = sb - removedLines + addedLines
                if shifted > 0 { nextSoft.append(shifted) }
            }
        }
        if mergedSoft && lineA > 0 {
            nextSoft.append(lineA)
        }
        if markNewLinesSoft && addedLines > 0 {
            for k in 1...addedLines {
                nextSoft.append(lineA + k)
            }
        }
        if softBreaks != nextSoft { softBreaks = nextSoft }

        var updatedMarks: [RichMarkRange] = []
        updatedMarks.reserveCapacity(richMarks.count + insertedMarks.count)
        for m in richMarks {
            if m.end <= a {
                updatedMarks.append(m)
            } else if m.start >= b {
                updatedMarks.append(RichMarkRange(start: m.start - delLen + insLen, end: m.end - delLen + insLen, mark: m.mark))
            } else if m.mark.isPill {
                // Cutting into a pill drops the pill mark.
            } else {
                if m.start < a {
                    updatedMarks.append(RichMarkRange(start: m.start, end: a, mark: m.mark))
                }
                if m.end > b {
                    updatedMarks.append(RichMarkRange(start: a + insLen, end: m.end - delLen + insLen, mark: m.mark))
                }
            }
        }
        if insLen > 0 {
            for im in insertedMarks where !im.isPill {
                if s == "\n" {
                    let wasInside = updatedMarks.contains { $0.mark == im && $0.start >= a + insLen }
                    if !wasInside { continue }
                }
                updatedMarks.append(RichMarkRange(start: a, end: a + insLen, mark: im))
            }
        }
        if richMarks != updatedMarks { richMarks = updatedMarks }

        var nextText = text
        let sIdx = nextText.utf8.index(nextText.utf8.startIndex, offsetBy: a)
        let eIdx = nextText.utf8.index(nextText.utf8.startIndex, offsetBy: b)
        nextText.replaceSubrange(sIdx..<eIdx, with: s)
        setTextStorageRaw(nextText)
        noteTextReplace(a, b, insLen)
        setSelectionRaw(anchor: a + insLen, cursor: a + insLen)
        syncRichInvariants()
    }

    /// Inserts a soft break (`Shift+Return`, `<br>`) inheriting the current block.
    public mutating func insertSoftBreak() {
        guard !isSecure && multiline else { return }
        syncRichInvariants()
        let covered = coverPills(selectedUTF8Range.lowerBound, selectedUTF8Range.upperBound)
        let range = covered.0..<covered.1
        let lineBlk = blockStorage[min(lineIndexOfUTF8(range.lowerBound), max(0, blockStorage.count - 1))]
        let insertedMarks = typingStyle.takeAt(anchor: anchor, cursor: cursor) ?? inheritedRichMarks(at: range.lowerBound)
        let before = captureUndoBaseline()
        applyRichReplace(
            range: range,
            replacement: "\n",
            insertedMarks: insertedMarks,
            newLineBlock: lineBlk,
            markNewLinesSoft: true
        )
        adjustMarks(replacedRange: range, newLength: 1)
        let newCursor = range.lowerBound + 1
        setSelectionRaw(anchor: newCursor, cursor: newCursor)
        caretColumn = .free
        caretAffinity = .downstream
        recordUndoChange(before: before, kind: .lineBreak)
    }

    // MARK: - Paragraphs & Block Operations

    internal func selectedLineRange() -> ClosedRange<Int> {
        let r = selectedUTF8Range
        let first = lineIndexOfUTF8(r.lowerBound)
        let last: Int
        if r.upperBound > r.lowerBound {
            let prevIdx = text.utf8.index(text.utf8.startIndex, offsetBy: r.upperBound - 1)
            if text.utf8[prevIdx] == 0x0A {
                last = lineIndexOfUTF8(r.upperBound - 1)
            } else {
                last = lineIndexOfUTF8(r.upperBound)
            }
        } else {
            last = lineIndexOfUTF8(r.upperBound)
        }
        return first...max(first, last)
    }

    public var activeBlock: Block {
        let first = selectedLineRange().lowerBound
        return first < blockStorage.count ? blockStorage[first] : .paragraph
    }

    /// Block style at the start of the selection, or at the caret.
    public var currentBlock: Block { activeBlock }

    public var selectionInList: Bool {
        !blockStorage.all(in: selectedLineRange()) { !$0.isList }
    }

    public mutating func setBlock(_ block: Block) {
        guard !isSecure && multiline && allowsBlock(block) else { return }
        let normalized = block.normalized()
        syncRichInvariants()
        if normalized == .rule {
            let lines = selectedLineRange()
            if lines.lowerBound == lines.upperBound && lineRangeUTF8(of: lines.lowerBound).isEmpty {
                breakHistoryGroup()
                let before = captureUndoBaseline()
                if lines.lowerBound < blockStorage.count { blockStorage[lines.lowerBound] = .rule }
                typingStyle = .inherited
                syncRichInvariants()
                snapOffRules(forward: true)
                recordUndoChange(before: before, kind: .other)
            } else {
                insertRule()
            }
            return
        }
        breakHistoryGroup()
        let before = captureUndoBaseline()
        blockStorage.update(selectedLineRange()) { _ in normalized }
        if normalized == .code { typingStyle = .inherited }
        syncRichInvariants()
        recordUndoChange(before: before, kind: .other)
    }

    /// Toggles `block` on all selected paragraphs: when every one already has `block`'s kind they
    /// reset to `.paragraph`; otherwise `block` is set (keeping list levels between bullet and
    /// numbered lists, switching heading levels, or inserting a horizontal rule for `.rule`).
    public mutating func toggleBlock(_ rawBlock: Block) {
        guard !isSecure && multiline && allowsBlock(rawBlock) else { return }
        let block = rawBlock.normalized()
        syncRichInvariants()
        let lines = selectedLineRange()
        let allMatch = blockStorage.all(in: lines) { $0.sameKind(block) }
        if allMatch {
            setBlock(.paragraph)
        } else if block == .rule {
            insertRule()
        } else {
            breakHistoryGroup()
            let before = captureUndoBaseline()
            blockStorage.update(lines) { current in
                switch (current.listLevel, block) {
                case let (lvl?, .bullet(0)): return .bullet(lvl)
                case let (lvl?, .numbered(0)): return .numbered(lvl)
                default: return block
                }
            }
            if block == .code { typingStyle = .inherited }
            syncRichInvariants()
            recordUndoChange(before: before, kind: .other)
        }
    }

    @discardableResult
    public mutating func indentList() -> Bool {
        guard !isSecure && multiline else { return false }
        syncRichInvariants()
        guard selectionInList else { return false }
        let before = captureUndoBaseline()
        blockStorage.update(selectedLineRange()) { current in
            guard let level = current.listLevel else { return current }
            return current.withLevel(min(level + 1, Block.maxListLevel))
        }
        recordUndoChange(before: before, kind: .other)
        return true
    }

    @discardableResult
    public mutating func outdentList() -> Bool {
        guard !isSecure && multiline else { return false }
        syncRichInvariants()
        guard selectionInList else { return false }
        let before = captureUndoBaseline()
        blockStorage.update(selectedLineRange()) { current in
            guard let level = current.listLevel else { return current }
            return current.withLevel(level > 0 ? level - 1 : 0)
        }
        recordUndoChange(before: before, kind: .other)
        return true
    }

    /// Paragraph breakdown for rendering, numbering, and HTML export.
    public func paragraphs() -> [ParagraphInfo] {
        var out: [ParagraphInfo] = []
        var idx = 0
        var start = 0
        for (i, b) in text.utf8.enumerated() {
            if b == 0x0A {
                let blk = idx < blockStorage.count ? blockStorage[idx] : .paragraph
                out.append(ParagraphInfo(
                    index: idx,
                    range: start..<i,
                    block: blk,
                    softBreak: softBreaks.contains(idx)
                ))
                start = i + 1
                idx += 1
            }
        }
        let blk = idx < blockStorage.count ? blockStorage[idx] : .paragraph
        out.append(ParagraphInfo(
            index: idx,
            range: start..<text.utf8.count,
            block: blk,
            softBreak: softBreaks.contains(idx)
        ))
        return out
    }
}

// MARK: - Rich Display Mapping (crates/rune/src/edit/display.rs)

extension TextEdit {
    public struct RichDisplaySpecs: Sendable {
        public var displayText: String
        public var preeditRange: Range<Int>?
        public var spans: [RichSpan]
        public var links: [TextLink]
        public var blocks: [Block]
        public var pills: [(range: Range<Int>, id: String)]
    }

    /// Splices `preedit` into `text` at the current selection (or returns masked string if hidden secret).
    public func displayWithRichPreedit() -> (text: String, preeditRange: Range<Int>?) {
        if isSecure && !isRevealed {
            return (displayString, nil)
        }
        if hasDisplayTransforms {
            let d = display()
            return (d.text, d.preedit)
        }
        guard let pre = preedit else {
            return (text, nil)
        }
        let r = selectedUTF8Range
        let sIdx = stringIndex(forUTF8Offset: r.lowerBound)
        let eIdx = stringIndex(forUTF8Offset: r.upperBound)
        var out = text
        out.replaceSubrange(sIdx..<eIdx, with: pre.text)
        let start = r.lowerBound
        return (out, start..<(start + pre.text.utf8.count))
    }

    /// Maps model range `start..<end` into display coordinates, shifting or splitting around `preedit`.
    public func mapRangeToDisplay(_ start: Int, _ end: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        forEachDisplayRange(in: displayMapCow(), start, end) { result.append($0..<$1) }
        return result
    }

    /// Project model bytes through an already captured display map. A single
    /// range can split around the preedit, or disappear in concealed text.
    public func forEachDisplayRange(
        in map: DisplayMap, _ start: Int, _ end: Int, _ emit: (Int, Int) -> Void
    ) {
        guard !(isSecure && !isRevealed), start < end else { return }
        let s = clampScalarBoundary(start), e = clampScalarBoundary(end)
        guard s < e else { return }
        if map.isIdentity { emit(s, e) }
        else { map.forEachMappedRange(s, e, emit) }
    }

    public func richDisplaySpecs(
        baseStyle: TextStyle = TextStyle(),
        style: RichStyle = RichStyle()
    ) -> RichDisplaySpecs {
        richDisplaySpecs(baseStyle: baseStyle, style: style, includePlainBlocks: true)
    }

    internal func richDisplaySpecs(
        baseStyle: TextStyle, style: RichStyle, includePlainBlocks: Bool
    ) -> RichDisplaySpecs {
        let (disp, preRange) = displayWithRichPreedit()
        if isSecure {
            return RichDisplaySpecs(displayText: disp, preeditRange: nil, spans: [], links: [], blocks: [], pills: [])
        }
        var spans: [RichSpan] = []
        var links: [TextLink] = []

        func appendMark(_ r: Range<Int>, _ mark: RichMark) {
            guard !r.isEmpty else { return }
            switch mark {
            case .bold:
                spans.append(RichSpan(r).weight(min(900, max(600, baseStyle.weight + 250))))
            case .italic:
                spans.append(RichSpan(r).italic())
            case .underline:
                spans.append(RichSpan(r).underline())
            case .strike:
                spans.append(RichSpan(r).strikethrough())
            case .code:
                var sp = RichSpan(r).mono().bg(style.codeBg).pad(2)
                if let fg = style.codeFg { sp = sp.color(fg) }
                spans.append(sp)
            case let .color(hex):
                if let c = Color.hex(hex) {
                    spans.append(RichSpan(r).color(c))
                }
            case let .link(url):
                spans.append(RichSpan(r).color(style.link).underline())
                links.append(TextLink(r, id: url))
            case .pill:
                break
            }
        }

        // Emit block-level spans (`Block.heading` size/bold and `Block.code` mono) per `\n`-separated
        // display line BEFORE inline marks so inline marks layer cleanly on top.
        let map = displayMapCow()
        let displayBlocks = !includePlainBlocks && blockStorage.isPlain ? [] : self.displayBlocks(for: disp, map: map)
        let boldWeight = min(900, max(600, baseStyle.weight + 250))
        func appendBlockSpan(_ lineIdx: Int, _ start: Int, _ end: Int) {
            guard start < end else { return }
            let blk = lineIdx < displayBlocks.count ? displayBlocks[lineIdx] : .paragraph
            if blk == .code {
                var sp = RichSpan(start..<end).mono()
                if let fg = style.codeFg { sp = sp.color(fg) }
                spans.append(sp)
            } else if let size = blk.headingSize(baseSize: baseStyle.size) {
                spans.append(RichSpan(start..<end).weight(boldWeight).size(size))
            }
        }
        if blockStorage.hasOverride(where: { $0 == .code || $0.isHeading }) {
            var lineStart = 0
            var lineIdx = 0
            for (i, b) in disp.utf8.enumerated() where b == 0x0A {
                appendBlockSpan(lineIdx, lineStart, i)
                lineStart = i + 1
                lineIdx += 1
            }
            appendBlockSpan(lineIdx, lineStart, disp.utf8.count)
        }

        // Emit non-link marks (including `.color`) before `.link` so link colour & underline win.
        for m in richMarks where m.mark.linkURL == nil {
            forEachDisplayRange(in: map, m.start, m.end) { appendMark($0..<$1, m.mark) }
        }
        for m in richMarks where m.mark.linkURL != nil {
            forEachDisplayRange(in: map, m.start, m.end) { appendMark($0..<$1, m.mark) }
        }

        if let preRange, !preRange.isEmpty {
            let active = activeRichMarks()
            for m in active where !m.isPill && m.linkURL == nil {
                appendMark(preRange, m)
            }
            for m in active where m.linkURL != nil {
                appendMark(preRange, m)
            }
        }

        return RichDisplaySpecs(
            displayText: disp,
            preeditRange: preRange,
            spans: spans,
            links: links,
            blocks: displayBlocks,
            pills: displayPills(in: map)
        )
    }

    public func displayPills() -> [(range: Range<Int>, id: String)] {
        displayPills(in: displayMapCow())
    }

    private func displayPills(in map: DisplayMap) -> [(range: Range<Int>, id: String)] {
        guard !isSecure else { return [] }
        if map.isIdentity {
            return pills
        }
        return richMarks.compactMap { m in
            guard let id = m.mark.pillID else { return nil }
            var first: Range<Int>?
            var split = false
            forEachDisplayRange(in: map, m.start, m.end) { start, end in
                if first != nil { split = true }
                first = start..<end
            }
            guard !split, let first, first.count == m.end - m.start else { return nil }
            return (first, id)
        }
    }

    internal func displayBlocks(for dispText: String, map captured: DisplayMap? = nil) -> [Block] {
        let lineCount = 1 + dispText.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        guard blockStorage.count > 0 else { return Array(repeating: .paragraph, count: lineCount) }
        if hasDisplayTransforms {
            // Each display line takes the block of the model line its first byte maps to
            // (`display_blocks`, upstream 226090a5e).
            let map = captured ?? displayMapCow()
            return withUTF8 { model in
                var byte = 0, line = 0
                var out: [Block] = []
                out.reserveCapacity(lineCount)
                func appendBlock(at displayStart: Int) {
                    let target = min(model.count, map.displayToModel(displayStart))
                    if target < byte { byte = 0; line = 0 }
                    while byte < target {
                        if model[byte] == 0x0A { line += 1 }
                        byte += 1
                    }
                    out.append(blockStorage[line])
                }
                appendBlock(at: 0)
                for (i, b) in dispText.utf8.enumerated() where b == 0x0A {
                    appendBlock(at: i + 1)
                }
                return out
            }
        }
        if preedit == nil {
            var out = blocks
            if out.count < lineCount {
                out.append(contentsOf: repeatElement(.paragraph, count: lineCount - out.count))
            } else if out.count > lineCount {
                out.removeLast(out.count - lineCount)
            }
            return out
        }
        let sel = selectedUTF8Range
        let lineA = lineIndexOfUTF8(sel.lowerBound)
        let lineB = lineIndexOfUTF8(sel.upperBound)
        var out = blocks
        if lineB > lineA && lineB < out.count {
            out.removeSubrange((lineA + 1)...lineB)
        }
        let fill = lineA < out.count ? out[lineA] : .paragraph
        while out.count < lineCount { out.append(fill) }
        if out.count > lineCount { out.removeLast(out.count - lineCount) }
        return out
    }
}

// MARK: - Soft-Wrap Visual Line & Line-Edge Motion (crates/rune/src/edit/caret_motion.rs)

extension TextEdit {
    /// Moves vertically across soft-wrapped visual lines of `shaped`, keeping `caretColumn` (`Column::Kept`).
    public mutating func moveLine(
        delta: Int,
        in shaped: ShapedText,
        textSystem: TextSystem = TextSystem(),
        pixelScale: Float = 1.0,
        extend: Bool = false
    ) {
        guard shaped.cursorLineCount > 0 else {
            setCursor(utf8Offset: delta < 0 ? 0 : text.utf8.count, extendSelection: extend)
            return
        }
        let curDisp = hasDisplayTransforms ? displayIndex(forUTF8Offset: cursor) : cursor
        let goalX = caretColumn.goal ?? textSystem.caretRect(
            in: shaped, utf8Offset: curDisp, affinity: caretAffinity, pixelScale: pixelScale
        ).x
        let landing = textSystem.moveLine(
            in: shaped, utf8Offset: curDisp, delta: delta, goalX: goalX,
            affinity: caretAffinity, pixelScale: pixelScale
        )
        let rawByte = landing?.utf8Offset ?? text.utf8.count
        let byte = hasDisplayTransforms && landing != nil ? modelIndexNearest(rawByte) : rawByte
        let pillSafe = outOfPill(snapToGraphemeBoundary(byte), forward: delta > 0)
        let finalOffset = extend ? extendOutOfRule(pillSafe, forward: delta > 0) : outOfRule(pillSafe, forward: delta > 0)
        setSelectionRaw(anchor: extend ? anchor : finalOffset, cursor: finalOffset)
        caretColumn = .kept(goalX)
        caretAffinity = landing?.affinity ?? .downstream
        typingStyle = .inherited
    }

    /// Moves to the visual start (`end == false`) or end (`end == true`) of the current soft-wrapped line.
    public mutating func lineEdge(
        end toEnd: Bool,
        in shaped: ShapedText,
        textSystem: TextSystem = TextSystem(),
        extend: Bool = false
    ) {
        guard shaped.cursorLineCount > 0 else {
            let pos = toEnd ? text.utf8.count : 0
            setCursor(utf8Offset: pos, extendSelection: extend)
            return
        }
        let landing = textSystem.lineEdge(in: shaped, utf8Offset: hasDisplayTransforms ? displayIndex(forUTF8Offset: cursor) : cursor, toEnd: toEnd, affinity: caretAffinity)
        let target = snapToGraphemeBoundary(hasDisplayTransforms ? modelIndex(landing.utf8Offset) : landing.utf8Offset)
        setSelectionRaw(anchor: extend ? anchor : target, cursor: target)
        snapToPills()
        caretColumn = .free
        caretAffinity = landing.affinity
        typingStyle = .inherited
    }
}

// MARK: - Safe HTML Import & Export (crates/rune/src/edit/html.rs)

extension TextEdit {
    private enum HTMLListKind { case bullet, numbered }

    private struct HTMLActiveMark {
        var mark: RichMark
        var start: Int
    }

    private struct HTMLTagFrame {
        var tag: String
        var addedMarks: [RichMark] = []
        var suppressedMarks: [RichMark] = []
    }

    /// Checks whether an href URL uses a safe scheme (`http`, `https`, `mailto`, `tel`, or scheme-less).
    internal static func isSafeHref(_ url: String) -> Bool {
        var cleaned = ""
        for scalar in url.unicodeScalars {
            let isCtrl = scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value)
            let isWS = scalar.properties.isWhitespace
            if !isCtrl && !isWS {
                cleaned.append(String(scalar).lowercased())
                if cleaned.count >= 64 { break }
            }
        }
        guard !cleaned.isEmpty else { return false }
        var schemeEnd = cleaned.startIndex
        while schemeEnd < cleaned.endIndex {
            let c = cleaned[schemeEnd]
            if c.isASCII && (c.isLetter || c.isNumber || c == "+" || c == "-" || c == ".") {
                schemeEnd = cleaned.index(after: schemeEnd)
            } else {
                break
            }
        }
        if schemeEnd == cleaned.endIndex || cleaned[schemeEnd] != ":" {
            return true // Relative path or fragment
        }
        let scheme = String(cleaned[..<schemeEnd])
        return scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel"
    }

    internal static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var out = ""
        out.reserveCapacity(input.count)
        var rest = input[...]
        while let amp = rest.firstIndex(of: "&") {
            out.append(contentsOf: rest[..<amp])
            let afterAmp = rest.index(after: amp)
            let scanEnd = rest.index(afterAmp, offsetBy: min(33, rest.distance(from: afterAmp, to: rest.endIndex)))
            guard let semi = rest[afterAmp..<scanEnd].firstIndex(of: ";") else {
                out.append("&")
                rest = rest[afterAmp...]
                continue
            }
            let entity = String(rest[afterAmp..<semi])
            if entity.isEmpty || entity.contains(where: \.isWhitespace) {
                out.append("&")
                rest = rest[afterAmp...]
                continue
            }
            var decoded: UnicodeScalar? = nil
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                if let code = UInt32(entity.dropFirst(2), radix: 16), let sc = UnicodeScalar(code), code != 0 {
                    decoded = sc
                }
            } else if entity.hasPrefix("#") {
                if let code = UInt32(entity.dropFirst(), radix: 10), let sc = UnicodeScalar(code), code != 0 {
                    decoded = sc
                }
            } else {
                switch entity {
                case "amp", "AMP": decoded = "&"
                case "lt", "LT": decoded = "<"
                case "gt", "GT": decoded = ">"
                case "quot", "QUOT": decoded = "\""
                case "apos", "#39": decoded = "'"
                case "nbsp", "NBSP": decoded = "\u{00A0}"
                case "copy": decoded = "©"
                case "mdash": decoded = "—"
                case "ndash": decoded = "–"
                case "hellip": decoded = "…"
                case "lsquo": decoded = "‘"
                case "rsquo": decoded = "’"
                case "ldquo": decoded = "“"
                case "rdquo": decoded = "”"
                case "bull": decoded = "•"
                case "colon": decoded = ":"
                case "Tab": decoded = "\t"
                case "NewLine": decoded = "\n"
                default: break
                }
            }
            if let decoded {
                out.unicodeScalars.append(decoded)
                rest = rest[rest.index(after: semi)...]
            } else {
                out.append("&")
                rest = rest[afterAmp...]
            }
        }
        out.append(contentsOf: rest)
        return out
    }

    private static func escapeHTML(_ s: String, into out: inout String) {
        for ch in s {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            default: out.append(ch)
            }
        }
    }

    private static func extractHTMLAttr(_ attrs: String, name: String) -> String? {
        let bytes = Array(attrs.utf8)
        var i = 0
        while i < bytes.count {
            while i < bytes.count && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) {
                i += 1
            }
            let keyStart = i
            while i < bytes.count && ((bytes[i] >= 0x61 && bytes[i] <= 0x7A)
                || (bytes[i] >= 0x41 && bytes[i] <= 0x5A)
                || (bytes[i] >= 0x30 && bytes[i] <= 0x39)
                || bytes[i] == 0x2D || bytes[i] == 0x5F || bytes[i] == 0x3A) {
                i += 1
            }
            if i == keyStart { i += 1; continue }
            let key = String(decoding: bytes[keyStart..<i], as: UTF8.self)
            while i < bytes.count && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) {
                i += 1
            }
            guard i < bytes.count && bytes[i] == 0x3D else { continue } // '='
            i += 1
            while i < bytes.count && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) {
                i += 1
            }
            guard i < bytes.count else { break }
            let valBytes: ArraySlice<UInt8>
            if bytes[i] == 0x22 || bytes[i] == 0x27 {
                let q = bytes[i]
                i += 1
                let vs = i
                while i < bytes.count && bytes[i] != q { i += 1 }
                valBytes = bytes[vs..<i]
                if i < bytes.count { i += 1 }
            } else {
                let vs = i
                while i < bytes.count && bytes[i] != 0x20 && bytes[i] != 0x09 && bytes[i] != 0x0A && bytes[i] != 0x0D && bytes[i] != 0x3E && bytes[i] != 0x2F {
                    i += 1
                }
                valBytes = bytes[vs..<i]
            }
            if key.caseInsensitiveCompare(name) == .orderedSame {
                return decodeHTMLEntities(String(decoding: valBytes, as: UTF8.self))
            }
        }
        return nil
    }

    private static func parseCSSStyleMarks(_ style: String, add: inout [RichMark], remove: inout [RichMark]) {
        for decl in style.split(separator: ";") {
            guard let colon = decl.firstIndex(of: ":") else { continue }
            let prop = decl[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = decl[decl.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if prop == "font-weight" {
                let v = val.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
                let weight = Float(v)
                if v == "bold" || v == "bolder" || weight.map({ $0 >= 600 }) == true {
                    add.append(.bold)
                } else if v == "normal" || v == "lighter" || weight.map({ $0 < 600 }) == true {
                    remove.append(.bold)
                }
            } else if prop == "font-style" {
                let v = val.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
                if v == "italic" || v == "oblique" {
                    add.append(.italic)
                } else if v == "normal" {
                    remove.append(.italic)
                }
            } else if prop == "text-decoration" || prop == "text-decoration-line" {
                for tok in val.split(whereSeparator: \.isWhitespace).map({ $0.lowercased() }) {
                    if tok == "underline" { add.append(.underline) }
                    else if tok == "line-through" { add.append(.strike) }
                    else if tok == "none" {
                        remove.append(.underline)
                        remove.append(.strike)
                    }
                }
            } else if prop == "color", let hex = HTMLColor.parseCSSColor(String(val)) {
                add.append(.color(hex))
            }
        }
    }

    /// Parses safe rich HTML (`<b>`, `<i>`, `<u>`, `<s>`, `<code>`, `<a href>`, `<span data-pill>`,
    /// `<p>`, `<ul>`, `<ol>`, `<li>`, `<blockquote>`, `<pre>`, `<br>`) into a `TextEdit`.
    /// Text colours (`style="color:..."`, `<font color>`) are stripped by default; use
    /// `fromHTMLWithColor(_:)` to load saved coloured HTML (`TextEdit::from_html`).
    public static func fromHTML(_ html: String) -> TextEdit {
        var edit = parseHTMLInternal(html)
        edit.allowColor = false
        edit.allowedRichMarks = nil
        edit.syncRichInvariants()
        return edit
    }

    /// Like `fromHTML(_:)`, but opts the returned field into `RichMark.color` (`allowColor(true)`)
    /// and keeps CSS `style="color:..."` and `<font color>` text colours (`TextEdit::from_html_with_color`).
    public static func fromHTMLWithColor(_ html: String) -> TextEdit {
        parseHTMLInternal(html).allowColor(true)
    }

    /// Alias of `fromHTMLWithColor(_:)` matching upstream camelCase spelling.
    public static func fromHtmlWithColor(_ html: String) -> TextEdit {
        fromHTMLWithColor(html)
    }

    internal static func parseHTMLInternal(_ html: String) -> TextEdit {
        let maxDepth = 512
        var text = ""
        var marks: [RichMarkRange] = []
        var blocks: [Block] = [.paragraph]
        var softBreaks: [Int] = []

        var stack: [HTMLTagFrame] = []
        var openTags: [String: Int] = [:]
        var activeMarks: [HTMLActiveMark] = []
        var listStack: [HTMLListKind] = []
        var inPre = 0
        var inQuote = 0
        var inLi = 0
        var lineHasBlock = false
        var lineOpen = false
        var lineHasContent = false
        var deferredBr: (textLen: Int, blockCount: Int)? = nil

        func currentDefaultBlock() -> Block {
            if inPre > 0 { return .code }
            if inLi > 0, let kind = listStack.last {
                let lvl = UInt8(min(listStack.count - 1, Int(Block.maxListLevel)))
                return kind == .bullet ? .bullet(lvl) : .numbered(lvl)
            }
            if inQuote > 0 { return .quote }
            return .paragraph
        }

        func flushActiveMarks(at pos: Int) {
            for idx in activeMarks.indices {
                if inPre == 0 && activeMarks[idx].start < pos {
                    marks.append(RichMarkRange(start: activeMarks[idx].start, end: pos, mark: activeMarks[idx].mark))
                }
                activeMarks[idx].start = pos
            }
        }

        func startNewParagraph(_ block: Block) {
            if (!lineHasBlock || lineOpen) && !lineHasContent {
                if !blocks.isEmpty { blocks[blocks.count - 1] = block }
                lineHasBlock = true
                lineOpen = true
                return
            }
            flushActiveMarks(at: text.utf8.count)
            text.append("\n")
            blocks.append(block)
            let newPos = text.utf8.count
            for idx in activeMarks.indices { activeMarks[idx].start = newPos }
            lineHasBlock = true
            lineOpen = true
            lineHasContent = false
        }

        func pushBr() {
            flushActiveMarks(at: text.utf8.count)
            let blk = blocks.last ?? .paragraph
            text.append("\n")
            blocks.append(blk)
            if inPre == 0 {
                softBreaks.append(blocks.count - 1)
            }
            let newPos = text.utf8.count
            for idx in activeMarks.indices { activeMarks[idx].start = newPos }
        }

        let voidTags: Set<String> = ["area", "base", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
        let blockTags: Set<String> = ["p", "div", "ul", "ol", "li", "blockquote", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "hr"]
        var cursorIdx = html.startIndex

        while cursorIdx < html.endIndex {
            if html[cursorIdx] == "<" {
                if html[cursorIdx...].hasPrefix("<!--") {
                    let afterStart = html.index(cursorIdx, offsetBy: 4)
                    if let r = html[afterStart...].range(of: "-->") {
                        cursorIdx = r.upperBound
                    } else {
                        break
                    }
                    continue
                }
                if html[cursorIdx...].hasPrefix("<!") || html[cursorIdx...].hasPrefix("<?") {
                    let afterStart = html.index(cursorIdx, offsetBy: 2)
                    if let gt = html[afterStart...].firstIndex(of: ">") {
                        cursorIdx = html.index(after: gt)
                    } else {
                        break
                    }
                    continue
                }
                let afterLt = html.index(after: cursorIdx)
                guard let gt = html[afterLt...].firstIndex(of: ">") else {
                    text.append(decodeHTMLEntities(String(html[cursorIdx...])))
                    break
                }
                let rawTag = html[afterLt..<gt].trimmingCharacters(in: .whitespacesAndNewlines)
                cursorIdx = html.index(after: gt)
                guard !rawTag.isEmpty else { continue }

                let isClosing = rawTag.hasPrefix("/")
                var body = rawTag[...]
                if isClosing { body = body.dropFirst() }
                if body.hasSuffix("/") { body = body.dropLast() }
                let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
                let tagEnd = trimmedBody.firstIndex(where: { $0.isWhitespace || $0 == "/" }) ?? trimmedBody.endIndex
                let tag = trimmedBody[..<tagEnd].lowercased()
                let attrs = String(trimmedBody[tagEnd...])
                let selfClosing = rawTag.hasSuffix("/") || voidTags.contains(tag)

                if !isClosing && (tag == "script" || tag == "style" || tag == "head") {
                    if !selfClosing {
                        let pat = "</\(tag)"
                        if let closeRange = html[cursorIdx...].range(of: pat, options: [.caseInsensitive]),
                           let closeGt = html[closeRange.upperBound...].firstIndex(of: ">") {
                            cursorIdx = html.index(after: closeGt)
                        } else {
                            cursorIdx = html.endIndex
                        }
                    }
                    continue
                }

                if !isClosing && tag == "br" {
                    if let def = deferredBr, def.textLen == text.utf8.count && def.blockCount == blocks.count {
                        pushBr()
                        lineHasBlock = true
                        lineOpen = true
                    }
                    deferredBr = nil
                    if inPre > 0 {
                        pushBr()
                        lineHasContent = false
                    } else {
                        deferredBr = (text.utf8.count, blocks.count)
                        lineHasBlock = true
                        lineOpen = true
                        lineHasContent = true
                    }
                    continue
                }

                if !isClosing && !selfClosing && stack.count >= maxDepth {
                    continue
                }

                if !isClosing {
                    switch tag {
                    case "ul":
                        listStack.append(.bullet)
                        if lineHasContent { lineOpen = false }
                    case "ol":
                        listStack.append(.numbered)
                        if lineHasContent { lineOpen = false }
                    case "li":
                        inLi += 1
                        startNewParagraph(currentDefaultBlock())
                    case "blockquote":
                        inQuote += 1
                        startNewParagraph(currentDefaultBlock())
                    case "pre":
                        inPre += 1
                        startNewParagraph(.code)
                    case "p", "div":
                        startNewParagraph(currentDefaultBlock())
                    case "h1", "h2", "h3", "h4", "h5", "h6":
                        let level = UInt8(tag.unicodeScalars.last!.value - 0x30)
                        startNewParagraph(inPre > 0 ? .code : .heading(level))
                    case "hr" where inPre == 0:
                        deferredBr = nil
                        startNewParagraph(.rule)
                        lineHasBlock = true
                        lineOpen = false
                        lineHasContent = true
                    default:
                        break
                    }

                    var toAdd: [RichMark] = []
                    var toSuppress: [RichMark] = []
                    switch tag {
                    case "b", "strong":
                        toAdd.append(.bold)
                    case "i", "em":
                        toAdd.append(.italic)
                    case "u", "ins":
                        toAdd.append(.underline)
                    case "s", "del", "strike":
                        toAdd.append(.strike)
                    case "code" where inPre == 0:
                        toAdd.append(.code)
                    case "a":
                        if let href = extractHTMLAttr(attrs, name: "href"), isSafeHref(href) {
                            toAdd.append(.link(href.trimmingCharacters(in: .whitespacesAndNewlines)))
                        }
                    case "span":
                        if let id = extractHTMLAttr(attrs, name: "data-pill") {
                            toAdd.append(.pill(id))
                        }
                    case "font":
                        if let c = extractHTMLAttr(attrs, name: "color").flatMap(HTMLColor.parseFontColor) {
                            toAdd.append(.color(c))
                        }
                    default:
                        break
                    }
                    if let styleAttr = extractHTMLAttr(attrs, name: "style") {
                        parseCSSStyleMarks(styleAttr, add: &toAdd, remove: &toSuppress)
                        toAdd.removeAll { candidate in toSuppress.contains { $0.sameKind(candidate) } }
                    }
                    // Keep only the last declaration of each mark kind on the same element
                    // (`<font color="red" style="color:blue">` or `style="color:red; color:blue"`).
                    var dedupIdx = 0
                    while dedupIdx < toAdd.count {
                        let cur = toAdd[dedupIdx]
                        if toAdd[(dedupIdx + 1)...].contains(where: { $0.sameKind(cur) }) {
                            toAdd.remove(at: dedupIdx)
                        } else {
                            dedupIdx += 1
                        }
                    }

                    let pos = text.utf8.count
                    var frame = HTMLTagFrame(tag: tag)
                    for rem in toSuppress {
                        if let idx = activeMarks.firstIndex(where: { $0.mark.sameKind(rem) }) {
                            let popped = activeMarks.remove(at: idx)
                            if inPre == 0 && popped.start < pos {
                                marks.append(RichMarkRange(start: popped.start, end: pos, mark: popped.mark))
                            }
                            frame.suppressedMarks.append(popped.mark)
                        }
                    }
                    for m in toAdd {
                        if let idx = activeMarks.firstIndex(where: { $0.mark.sameKind(m) }) {
                            if activeMarks[idx].mark != m {
                                let old = activeMarks.remove(at: idx)
                                if inPre == 0 && old.start < pos {
                                    marks.append(RichMarkRange(start: old.start, end: pos, mark: old.mark))
                                }
                                frame.suppressedMarks.append(old.mark)
                                activeMarks.append(HTMLActiveMark(mark: m, start: pos))
                                frame.addedMarks.append(m)
                            }
                        } else {
                            activeMarks.append(HTMLActiveMark(mark: m, start: pos))
                            frame.addedMarks.append(m)
                        }
                    }
                    if !selfClosing {
                        openTags[tag, default: 0] += 1
                        stack.append(frame)
                    }
                } else {
                    let pos = text.utf8.count
                    if openTags[tag, default: 0] > 0, let frameIdx = stack.lastIndex(where: { $0.tag == tag }) {
                        while stack.count > frameIdx {
                            let frame = stack.removeLast()
                            openTags[frame.tag] = max(0, (openTags[frame.tag] ?? 1) - 1)
                            for m in frame.addedMarks.reversed() {
                                if let idx = activeMarks.lastIndex(where: { $0.mark == m }) {
                                    let ended = activeMarks.remove(at: idx)
                                    if inPre == 0 && ended.start < pos {
                                        marks.append(RichMarkRange(start: ended.start, end: pos, mark: ended.mark))
                                    }
                                }
                            }
                            for sup in frame.suppressedMarks {
                                if !activeMarks.contains(where: { $0.mark.sameKind(sup) }) {
                                    activeMarks.append(HTMLActiveMark(mark: sup, start: pos))
                                }
                            }
                            switch frame.tag {
                            case "ul", "ol":
                                _ = listStack.popLast()
                                lineOpen = false
                            case "li":
                                inLi = max(0, inLi - 1)
                                lineOpen = false
                            case "blockquote":
                                inQuote = max(0, inQuote - 1)
                                lineOpen = false
                            case "pre":
                                inPre = max(0, inPre - 1)
                                lineOpen = false
                            case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6":
                                lineOpen = false
                            default:
                                break
                            }
                        }
                    }
                }
            } else {
                let nextLt = html[cursorIdx...].firstIndex(of: "<") ?? html.endIndex
                let rawSlice = String(html[cursorIdx..<nextLt])
                cursorIdx = nextLt
                let decoded = decodeHTMLEntities(rawSlice)
                if inPre > 0 {
                    let scalars = Array(decoded.unicodeScalars)
                    var si = 0
                    while si < scalars.count {
                        let sc = scalars[si]
                        if sc == "\r" {
                            if si + 1 < scalars.count && scalars[si + 1] == "\n" { si += 1 }
                            text.append("\n")
                            blocks.append(.code)
                            lineHasBlock = true
                            lineOpen = false
                            lineHasContent = false
                        } else if sc == "\n" {
                            if lineOpen && !lineHasContent {
                                lineOpen = false
                            } else {
                                text.append("\n")
                                blocks.append(.code)
                                lineHasBlock = true
                                lineOpen = false
                                lineHasContent = false
                            }
                        } else if sc == "\t" || !(sc.value < 0x20 || sc.value == 0x7F) {
                            text.unicodeScalars.append(sc)
                            lineHasBlock = true
                            lineOpen = false
                            lineHasContent = true
                        }
                        si += 1
                    }
                } else {
                    let allWS = decoded.allSatisfy(\.isWhitespace)
                    if !lineOpen && allWS && (!lineHasBlock || lineHasContent) {
                        continue
                    }
                    if lineOpen && !lineHasContent && allWS && cursorIdx < html.endIndex && html[cursorIdx] == "<" {
                        let restAfterLt = html[html.index(after: cursorIdx)...].drop(while: \.isWhitespace).lowercased()
                        let nextIsBlock = blockTags.contains { b in
                            restAfterLt.hasPrefix(b) && (restAfterLt.dropFirst(b.count).first.map { $0.isWhitespace || $0 == ">" || $0 == "/" } ?? false)
                        }
                        if nextIsBlock { continue }
                    }
                    if !lineOpen && !decoded.isEmpty && (!lineHasBlock || lineHasContent) {
                        let blk = currentDefaultBlock()
                        if !lineHasBlock {
                            if !blocks.isEmpty { blocks[blocks.count - 1] = blk }
                            lineHasBlock = true
                            lineOpen = true
                        } else if !allWS {
                            startNewParagraph(blk)
                        }
                    }
                    if allWS {
                        if let def = deferredBr, def.textLen == text.utf8.count && def.blockCount == blocks.count {
                            continue
                        }
                    } else {
                        if let def = deferredBr, def.textLen == text.utf8.count && def.blockCount == blocks.count {
                            pushBr()
                        }
                        deferredBr = nil
                    }
                    var prevSpace = text.isEmpty || text.hasSuffix("\n") || text.hasSuffix(" ")
                    for sc in decoded.unicodeScalars {
                        if sc == "\u{00A0}" {
                            text.unicodeScalars.append(sc)
                            prevSpace = false
                            lineHasBlock = true
                            lineOpen = true
                            lineHasContent = true
                        } else if Character(sc).isWhitespace {
                            if !prevSpace {
                                text.append(" ")
                                prevSpace = true
                                lineHasBlock = true
                                lineOpen = true
                                lineHasContent = true
                            }
                        } else if !(sc.value < 0x20 || sc.value == 0x7F) {
                            text.unicodeScalars.append(sc)
                            prevSpace = false
                            lineHasBlock = true
                            lineOpen = true
                            lineHasContent = true
                        }
                    }
                }
            }
        }

        flushActiveMarks(at: text.utf8.count)
        if blocks.count > 1 && blocks.last == .code && text.hasSuffix("\n") && !softBreaks.contains(blocks.count - 1) {
            text.removeLast()
            blocks.removeLast()
        }

        return TextEdit.fromParsedHTML(text: text, richMarks: marks, blocks: blocks, softBreaks: softBreaks)
    }

    /// Pastes rich HTML with plain-text fallback at the selection (`edit/input.rs:433`), dropping pill marks.
    public mutating func pasteHTML(_ html: String, plain: String) {
        pasteRich(html: html, plain: plain, keepPills: false)
    }

    /// Pastes rich HTML with plain-text fallback, preserving `RichMark.pill` marks (`edit/input.rs:438`).
    public mutating func pasteHTMLWithPills(_ html: String, plain: String) {
        pasteRich(html: html, plain: plain, keepPills: true)
    }

    private mutating func pasteRich(html: String, plain: String, keepPills: Bool) {
        // A field with a limit takes the plain text, cut to fit (`input.rs`, upstream `ff7554370`).
        if isSecure || html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || maxLen != nil {
            paste(plain)
            return
        }
        if !isRichEnabled {
            let textOnly = plain.isEmpty ? Self.fromHTML(html).text : plain
            paste(textOnly)
            return
        }
        var frag = Self.parseHTMLInternal(html)
        if !keepPills {
            frag.richMarks.removeAll { $0.mark.isPill }
        }
        let allowed = effectiveAllowedRichMarks
        frag.richMarks.removeAll { !allowed.contains($0.mark.allowBit) }
        if let allowedBlocks {
            frag.blockStorage.sync(lines: frag.blockStorage.count, allowed: allowedBlocks, text: frag.text)
        }
        let hasRule = frag.blockStorage.hasOverride(where: { $0 == .rule })
        let unformatted = frag.richMarks.isEmpty && frag.blockStorage.isPlain
        if !plain.isEmpty && ((frag.text.isEmpty && !hasRule) || unformatted) {
            paste(plain)
            return
        }
        if !isRichEnabled {
            paste(plain.isEmpty ? frag.text : plain)
            return
        }
        syncRichInvariants()
        if multiline {
            let lineIdx = lineIndexOfUTF8(selectedUTF8Range.lowerBound)
            if lineIdx < blockStorage.count && blockStorage[lineIdx] == .code {
                paste(plain.isEmpty ? frag.text : plain)
                return
            }
        }

        // The paste replaces one range at the primary caret: extra carets would be left
        // pointing at text it never went into (`46dfcd834`).
        _ = clearExtraCarets()
        breakHistoryGroup()
        let before = captureUndoBaseline()
        let covered = coverPills(selectedUTF8Range.lowerBound, selectedUTF8Range.upperBound)
        let a = covered.0
        let b = covered.1

        if !multiline {
            let flat = FlattenedRichLine(frag.text)
            let clean = flat.text
            applyRichReplace(range: a..<b, replacement: clean, insertedMarks: [], newLineBlock: nil, markNewLinesSoft: false)
            adjustMarks(replacedRange: a..<b, newLength: clean.utf8.count)
            for m in frag.richMarks {
                let sIdx = a + flat.offset(m.start)
                let eIdx = a + flat.offset(m.end)
                if sIdx < eIdx {
                    richMarks.append(RichMarkRange(start: sIdx, end: eIdx, mark: m.mark))
                }
            }
            typingStyle = .inherited
            normalizeRichMarks()
            recordUndoChange(before: before, kind: .other)
            return
        }

        if a < b {
            applyRichReplace(range: a..<b, replacement: "", insertedMarks: [], newLineBlock: nil, markNewLinesSoft: false)
            adjustMarks(replacedRange: a..<b, newLength: 0)
        }
        let insAt = a
        let lineIdx = lineIndexOfUTF8(insAt)
        let lineRange = lineRangeUTF8(of: lineIdx)
        let lineWasEmpty = lineRange.isEmpty
        let origBlock = lineIdx < blockStorage.count ? blockStorage[lineIdx] : .paragraph

        applyRichReplace(range: insAt..<insAt, replacement: frag.text, insertedMarks: [], newLineBlock: nil, markNewLinesSoft: false)
        adjustMarks(replacedRange: insAt..<insAt, newLength: frag.text.utf8.count)

        let fragLines = frag.blockStorage.count
        if fragLines == 1 {
            if frag.blockStorage[0] == .rule && !lineWasEmpty {
                if insAt == lineRange.lowerBound {
                    applyRichReplace(range: insAt..<insAt, replacement: "\n", insertedMarks: [], newLineBlock: origBlock, markNewLinesSoft: false)
                    adjustMarks(replacedRange: insAt..<insAt, newLength: 1)
                    if lineIdx < blockStorage.count { blockStorage[lineIdx] = .rule }
                } else {
                    applyRichReplace(range: insAt..<insAt, replacement: "\n\n", insertedMarks: [], newLineBlock: .paragraph, markNewLinesSoft: false)
                    adjustMarks(replacedRange: insAt..<insAt, newLength: 2)
                    if lineIdx + 1 < blockStorage.count { blockStorage[lineIdx + 1] = .rule }
                }
            } else if lineWasEmpty && origBlock == .paragraph && frag.blockStorage[0] != .paragraph && lineIdx < blockStorage.count {
                blockStorage[lineIdx] = frag.blockStorage[0]
            }
        } else if fragLines > 1 {
            if (lineWasEmpty || insAt == lineRange.lowerBound) && origBlock == .paragraph && lineIdx < blockStorage.count {
                blockStorage[lineIdx] = frag.blockStorage[0]
            }
            blockStorage.overlay(frag.blockStorage, 1..<fragLines, at: lineIdx + 1)
            for sb in frag.softBreaks {
                let target = lineIdx + sb
                if target > 0 { softBreaks.append(target) }
            }
        }

        for m in frag.richMarks {
            richMarks.append(RichMarkRange(start: insAt + m.start, end: insAt + m.end, mark: m.mark))
        }
        typingStyle = .inherited
        syncRichInvariants()
        recordUndoChange(before: before, kind: .other)
    }

    /// Serialize just the selection. A collapsed caret and a secure editor
    /// both export an empty string, even on an explicitly styled block.
    public func selectedHTML() -> String {
        guard hasSelection, !isSecure else { return "" }
        return toHTML(range: selectedUTF8Range)
    }

    /// Exports `range` (or whole editor if `nil`) to semantic HTML.
    public func toHTML(range: Range<Int>? = nil) -> String {
        guard !isSecure else { return "" }
        let len = text.utf8.count
        let r = range ?? (0..<len)
        let start = min(r.lowerBound, len)
        let end = max(start, min(r.upperBound, len))
        if start == end && blockStorage.isPlain {
            return ""
        }

        var paras: [(index: Int, range: Range<Int>, block: Block, softBreak: Bool)] = []
        for p in paragraphs() {
            let pEndWithNL = p.range.upperBound < len ? p.range.upperBound + 1 : p.range.upperBound
            if p.range.lowerBound <= end && pEndWithNL >= start {
                let subStart = max(p.range.lowerBound, start)
                let subEnd = min(p.range.upperBound, end)
                if subStart <= subEnd && (subStart < subEnd || start == end || (p.range.lowerBound >= start && p.range.upperBound <= end)) {
                    paras.append((p.index, subStart..<subEnd, p.block, p.softBreak && p.range.lowerBound > start))
                }
            }
        }

        let blockDirs = computeHTMLBlockDirs(paras: paras)
        var out = ""
        var idx = 0
        while idx < paras.count {
            let blk = paras[idx].block
            let dirAttr = blockDirs[idx]
            switch blk {
            case .code:
                out.append("<pre><code>")
                var first = true
                while idx < paras.count && paras[idx].block == .code {
                    if !first { out.append("\n") }
                    first = false
                    let sr = paras[idx].range
                    let sIdx = stringIndex(forUTF8Offset: sr.lowerBound)
                    let eIdx = stringIndex(forUTF8Offset: sr.upperBound)
                    Self.escapeHTML(String(text[sIdx..<eIdx]), into: &out)
                    idx += 1
                }
                out.append("</code></pre>")
            case .bullet, .numbered:
                var openLists: [HTMLListKind] = []
                while idx < paras.count && paras[idx].block.isList {
                    let curBlk = paras[idx].block
                    let itemDirAttr = blockDirs[idx]
                    let (kind, level): (HTMLListKind, Int) = {
                        switch curBlk {
                        case let .bullet(l): return (.bullet, Int(l))
                        case let .numbered(l): return (.numbered, Int(l))
                        default: return (.bullet, 0)
                        }
                    }()
                    let targetDepth = level + 1
                    while openLists.count > targetDepth {
                        let popped = openLists.removeLast()
                        out.append(popped == .bullet ? "</ul>" : "</ol>")
                    }
                    if openLists.count == targetDepth && openLists.last != kind {
                        let popped = openLists.removeLast()
                        out.append(popped == .bullet ? "</ul>" : "</ol>")
                    }
                    while openLists.count < targetDepth {
                        let k = (openLists.count + 1 == targetDepth) ? kind : (openLists.last ?? kind)
                        out.append(k == .bullet ? "<ul>" : "<ol>")
                        openLists.append(k)
                    }
                    out.append("<li\(itemDirAttr)>")
                    serializeInlineHTML(paras[idx].range, into: &out)
                    idx += 1
                    while idx < paras.count && paras[idx].softBreak && paras[idx].block == curBlk {
                        out.append("<br>")
                        serializeInlineHTML(paras[idx].range, into: &out)
                        idx += 1
                    }
                    out.append("</li>")
                }
                while let popped = openLists.popLast() {
                    out.append(popped == .bullet ? "</ul>" : "</ol>")
                }
            case .quote:
                out.append("<blockquote\(dirAttr)>")
                serializeInlineHTML(paras[idx].range, into: &out)
                idx += 1
                while idx < paras.count && paras[idx].softBreak && paras[idx].block == .quote {
                    out.append("<br>")
                    serializeInlineHTML(paras[idx].range, into: &out)
                    idx += 1
                }
                out.append("</blockquote>")
            case .heading:
                let level = blk.headingLevel ?? 1
                out.append("<h\(level)\(dirAttr)>")
                serializeInlineHTML(paras[idx].range, into: &out)
                idx += 1
                while idx < paras.count && paras[idx].softBreak && paras[idx].block == blk {
                    out.append("<br>")
                    serializeInlineHTML(paras[idx].range, into: &out)
                    idx += 1
                }
                out.append("</h\(level)>")
            case .rule:
                out.append("<hr>")
                idx += 1
            case .paragraph:
                out.append("<p\(dirAttr)>")
                serializeInlineHTML(paras[idx].range, into: &out)
                idx += 1
                while idx < paras.count && paras[idx].softBreak && paras[idx].block == .paragraph {
                    out.append("<br>")
                    serializeInlineHTML(paras[idx].range, into: &out)
                    idx += 1
                }
                out.append("</p>")
            }
        }
        return out
    }

    private func computeHTMLBlockDirs(paras: [(index: Int, range: Range<Int>, block: Block, softBreak: Bool)]) -> [String] {
        var last: TextFlow? = nil
        var shownByParaIndex: [Int: TextFlow] = [:]
        for p in paragraphs() {
            let subStart = stringIndex(forUTF8Offset: p.range.lowerBound)
            let subEnd = stringIndex(forUTF8Offset: p.range.upperBound)
            let slice = String(text[subStart..<subEnd])
            let strong: TextFlow? = {
                for sc in slice.unicodeScalars {
                    let v = sc.value
                    if (0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v) {
                        return .rtl
                    }
                    if (0x0041...0x024F).contains(v) || (0x0370...0x052F).contains(v) {
                        return .ltr
                    }
                }
                return nil
            }()
            last = forcedDir ?? strong ?? last
            if let last {
                shownByParaIndex[p.index] = last
            }
        }
        let hasRTL = paras.contains { $0.block != .code && shownByParaIndex[$0.index] == .rtl }
        guard hasRTL else { return Array(repeating: "", count: paras.count) }
        return paras.map { p in
            switch (p.block, shownByParaIndex[p.index]) {
            case (.code, _), (_, .ltr?):
                return " dir=\"ltr\""
            case (_, .rtl?):
                return " dir=\"rtl\""
            default:
                return ""
            }
        }
    }

    private func serializeInlineHTML(_ range: Range<Int>, into out: inout String) {
        var at = range.lowerBound
        for m in richMarks where range.lowerBound <= m.start && m.end <= range.upperBound {
            guard let id = m.mark.pillID else { continue }
            serializeMarksHTML(at..<m.start, into: &out)
            out.append("<span data-pill=\"")
            Self.escapeHTML(id, into: &out)
            out.append("\">")
            serializeMarksHTML(m.range, into: &out)
            out.append("</span>")
            at = m.end
        }
        serializeMarksHTML(at..<range.upperBound, into: &out)
    }

    private func serializeMarksHTML(_ range: Range<Int>, into out: inout String) {
        guard !range.isEmpty else { return }
        let overlapping = richMarks.filter { $0.start < range.upperBound && $0.end > range.lowerBound && !$0.mark.isPill }
        if overlapping.isEmpty {
            let sIdx = stringIndex(forUTF8Offset: range.lowerBound)
            let eIdx = stringIndex(forUTF8Offset: range.upperBound)
            Self.escapeHTML(String(text[sIdx..<eIdx]), into: &out)
            return
        }
        var bounds = [range.lowerBound, range.upperBound]
        for m in overlapping {
            bounds.append(m.start.clamped(to: range.lowerBound...range.upperBound))
            bounds.append(m.end.clamped(to: range.lowerBound...range.upperBound))
        }
        let sortedBounds = Array(Set(bounds)).sorted()
        func canonicalOrder(_ m: RichMark) -> UInt8 {
            switch m {
            case .link: return 0
            case .color: return 1
            case .bold: return 2
            case .italic: return 3
            case .underline: return 4
            case .strike: return 5
            case .code: return 6
            case .pill: return 7
            }
        }
        for i in 0..<(sortedBounds.count - 1) {
            let a = sortedBounds[i]
            let b = sortedBounds[i + 1]
            guard a < b else { continue }
            let active = overlapping.filter { $0.start <= a && $0.end >= b }
                .map(\.mark)
                .sorted { canonicalOrder($0) < canonicalOrder($1) }
            for m in active {
                switch m {
                case .bold: out.append("<strong>")
                case .italic: out.append("<em>")
                case .underline: out.append("<u>")
                case .strike: out.append("<s>")
                case .code: out.append("<code>")
                case let .color(hex):
                    out.append("<span style=\"color:")
                    Self.escapeHTML(hex, into: &out)
                    out.append("\">")
                case let .link(url):
                    out.append("<a href=\"")
                    Self.escapeHTML(url, into: &out)
                    out.append("\">")
                case .pill: break
                }
            }
            let sIdx = stringIndex(forUTF8Offset: a)
            let eIdx = stringIndex(forUTF8Offset: b)
            Self.escapeHTML(String(text[sIdx..<eIdx]), into: &out)
            for m in active.reversed() {
                switch m {
                case .bold: out.append("</strong>")
                case .italic: out.append("</em>")
                case .underline: out.append("</u>")
                case .strike: out.append("</s>")
                case .code: out.append("</code>")
                case .color: out.append("</span>")
                case .link: out.append("</a>")
                case .pill: break
                }
            }
        }
    }
}
