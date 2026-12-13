import Rune

public extension Headless {
    /// A hunk-relative row index and the preferred side for a split view.
    /// The styled DiffLineRef uses a one-based source line instead.
    struct DiffLineRef: Sendable, Comparable, Hashable, Codable {
        public var file: Int
        public var hunk: Int
        public var line: Int
        public var side: DiffSide

        public init(file: Int, hunk: Int, line: Int, side: DiffSide) {
            self.file = file
            self.hunk = hunk
            self.line = line
            self.side = side
        }

        public static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.file != rhs.file { return lhs.file < rhs.file }
            if lhs.hunk != rhs.hunk { return lhs.hunk < rhs.hunk }
            if lhs.line != rhs.line { return lhs.line < rhs.line }
            return lhs.side != rhs.side && lhs.side == .old
        }
    }

    struct DiffLineRange: Sendable, Hashable, Codable {
        public var anchor: DiffLineRef
        public var focus: DiffLineRef

        public init(anchor: DiffLineRef, focus: DiffLineRef) {
            self.anchor = anchor
            self.focus = focus
        }

        public static func single(_ at: DiffLineRef) -> Self { Self(anchor: at, focus: at) }
        public func ordered() -> (DiffLineRef, DiffLineRef) { anchor <= focus ? (anchor, focus) : (focus, anchor) }
    }

    enum DiffVisibleRow: Sendable, Equatable {
        case fileHeader(file: Int, collapsed: Bool)
        case foldGap(file: Int, gapIndex: Int, oldRange: Range<UInt32>, newRange: Range<UInt32>, hiddenLines: Int)
        case expandedContext(file: Int, oldLine: UInt32, newLine: UInt32, text: String)
        case hunkHeader(file: Int, hunk: Int)
        case unifiedLine(file: Int, hunk: Int, line: Int)
        case splitLine(file: Int, hunk: Int, old: Int?, new: Int?)

        public func elementKey(_ prefix: String) -> String {
            switch self {
            case .fileHeader(let file, _): return "\(prefix)-f\(file)-hdr"
            case .foldGap(let file, let index, _, _, _): return "\(prefix)-f\(file)-gap\(index)"
            case .expandedContext(let file, let old, _, _): return "\(prefix)-f\(file)-ctx\(old)"
            case .hunkHeader(let file, let hunk): return "\(prefix)-f\(file)-h\(hunk)"
            case .unifiedLine(let file, let hunk, let line): return "\(prefix)-f\(file)-h\(hunk)-l\(line)"
            case .splitLine(let file, let hunk, let old, let new):
                let base = "\(prefix)-f\(file)-h\(hunk)-s"
                switch (old, new) {
                case (let old?, let new?): return "\(base)\(old)_\(new)"
                case (let old?, nil): return "\(base)o\(old)"
                case (nil, let new?): return "\(base)n\(new)"
                case (nil, nil): return "\(base)e"
                }
            }
        }
    }

    struct DiffHighlight: Sendable, Equatable, Hashable {
        public var file: Int
        public var side: DiffSide
        public var lineNumber: UInt32
        public var range: Range<Int>
        public var key: String
        public var active: Bool

        public init(file: Int, side: DiffSide, lineNumber: UInt32, range: Range<Int>, key: String, active: Bool) {
            self.file = file
            self.side = side
            self.lineNumber = lineNumber
            self.range = range
            self.key = key
            self.active = active
        }
    }

    enum DiffKeyAction: Sendable, Equatable {
        case ignored
        case handled
        case selectionChanged(DiffLineRange?)
        case copyText(String)
        case comment(DiffLineRange)
        case jumpHunk(file: Int, hunk: Int)
    }

    /// Logical rows and keyboard state independent of styling, pixel geometry
    /// or the mounted window. All indices are zero-based except source numbers.
    struct DiffState: Sendable, Equatable {
        private struct Gap: Sendable, Hashable { let file: Int; let index: Int }
        private var collapsed: Set<Int> = []
        private var expanded: [Gap: Int] = [:]
        private var preferredSide = DiffSide.new
        private var highlights: [DiffHighlight] = []
        private var navigable: [Int] = []
        public private(set) var files: [FileDiff]
        public private(set) var mode = DiffMode.unified
        public private(set) var visibleRows: [DiffVisibleRow] = []
        public private(set) var cursor: DiffLineRef?
        public private(set) var selection: DiffLineRange?

        public init(files: [FileDiff] = []) {
            self.files = files
            rebuildRows()
        }

        public init(_ files: [FileDiff]) { self.init(files: files) }

        public mutating func setFiles(_ files: [FileDiff]) {
            self.files = files
            collapsed.removeAll()
            expanded.removeAll()
            cursor = nil
            selection = nil
            rebuildRows()
        }

        public mutating func setMode(_ mode: DiffMode) {
            guard mode != self.mode else { return }
            self.mode = mode
            rebuildRows()
        }

        public func isFileCollapsed(_ file: Int) -> Bool { collapsed.contains(file) }

        public mutating func setFileCollapsed(_ file: Int, _ value: Bool) {
            guard files.indices.contains(file), collapsed.contains(file) != value else { return }
            if value { collapsed.insert(file) } else { collapsed.remove(file) }
            if value && cursor?.file == file { cursor = nil }
            rebuildRows()
        }

        @discardableResult public mutating func toggleFileCollapsed(_ file: Int) -> Bool {
            setFileCollapsed(file, !isFileCollapsed(file))
            return isFileCollapsed(file)
        }

        public mutating func collapseAll() {
            collapsed = Set(files.indices)
            cursor = nil
            rebuildRows()
        }

        public mutating func expandAll() {
            guard !collapsed.isEmpty else { return }
            collapsed.removeAll()
            rebuildRows()
        }

        @discardableResult public mutating func expandGap(file: Int, gapIndex: Int, step: Int) -> Bool {
            guard step > 0, files.indices.contains(file), files[file].expandable else { return false }
            let gap = Gap(file: file, index: gapIndex)
            guard let bounds = gapBounds(gap) else { return false }
            let current = expanded[gap] ?? 0
            guard current < bounds.count else { return false }
            expanded[gap] = current + min(step, bounds.count - current)
            rebuildRows()
            return true
        }

        public mutating func expandAllContext(_ file: Int) {
            guard files.indices.contains(file), files[file].expandable else { return }
            for index in 0...files[file].hunks.count {
                let gap = Gap(file: file, index: index)
                if let bounds = gapBounds(gap) { expanded[gap] = bounds.count }
            }
            rebuildRows()
        }

        public mutating func resetFolds() {
            guard !expanded.isEmpty else { return }
            expanded.removeAll()
            rebuildRows()
        }

        private func gapBounds(_ gap: Gap) -> (old: Range<UInt32>, new: Range<UInt32>, count: Int)? {
            let file = files[gap.file]
            let hunks = file.hunks
            guard !hunks.isEmpty, (0...hunks.count).contains(gap.index) else { return nil }
            let oldStart: UInt32
            let newStart: UInt32
            if gap.index == 0 {
                oldStart = 1
                newStart = 1
            } else {
                let previous = hunks[gap.index - 1]
                oldStart = UInt32(clamping: previous.endU64(on: .old))
                newStart = UInt32(clamping: previous.endU64(on: .new))
            }
            let oldEnd: UInt32
            let newEnd: UInt32
            if gap.index < hunks.count {
                let next = hunks[gap.index]
                oldEnd = max(oldStart, next.first(on: .old))
                newEnd = max(newStart, next.first(on: .new))
            } else if let old = file.oldLen(), let new = file.newLen() {
                oldEnd = max(oldStart, UInt32(clamping: UInt64(old) + 1))
                newEnd = max(newStart, UInt32(clamping: UInt64(new) + 1))
            } else {
                return nil
            }
            let total = Int(clamping: max(oldEnd - oldStart, newEnd - newStart))
            guard total > 0 else { return nil }
            return (oldStart..<oldEnd, newStart..<newEnd, total)
        }

        private mutating func appendGap(_ gap: Gap) {
            guard let bounds = gapBounds(gap) else { return }
            let amount = min(expanded[gap] ?? 0, bounds.count)
            let file = files[gap.file]
            func advanced(_ line: UInt32, _ offset: Int) -> UInt32 {
                UInt32(clamping: UInt64(line) + UInt64(offset))
            }
            for i in 0..<amount {
                let old = advanced(bounds.old.lowerBound, i)
                let new = advanced(bounds.new.lowerBound, i)
                let text = file.contextLine(old: old, new: new) ?? ""
                visibleRows.append(.expandedContext(file: gap.file, oldLine: old, newLine: new, text: text))
            }
            guard bounds.count > amount else { return }
            func remaining(_ range: Range<UInt32>) -> Range<UInt32> {
                min(advanced(range.lowerBound, amount), range.upperBound)..<range.upperBound
            }
            visibleRows.append(.foldGap(file: gap.file, gapIndex: gap.index, oldRange: remaining(bounds.old),
                                        newRange: remaining(bounds.new), hiddenLines: bounds.count - amount))
        }

        private mutating func rebuildRows() {
            visibleRows.removeAll(keepingCapacity: true)
            navigable.removeAll(keepingCapacity: true)
            for (i, file) in files.enumerated() {
                let hidden = isFileCollapsed(i)
                visibleRows.append(.fileHeader(file: i, collapsed: hidden))
                if hidden { continue }
                for (j, hunk) in file.hunks.enumerated() {
                    appendGap(Gap(file: i, index: j))
                    visibleRows.append(.hunkHeader(file: i, hunk: j))
                    if mode == .unified {
                        for line in hunk.lines.indices {
                            navigable.append(visibleRows.count)
                            visibleRows.append(.unifiedLine(file: i, hunk: j, line: line))
                        }
                    } else {
                        for split in hunk.indexedSplitRows {
                            let old: Int?
                            let new: Int?
                            switch split {
                            case .pair(let del, let add): (old, new) = (del, add)
                            case .line(let line):
                                let kind = hunk.lines[line].kind
                                old = kind == .addition ? nil : line
                                new = kind == .deletion ? nil : line
                            }
                            navigable.append(visibleRows.count)
                            visibleRows.append(.splitLine(file: i, hunk: j, old: old, new: new))
                        }
                    }
                }
                if !file.hunks.isEmpty { appendGap(Gap(file: i, index: file.hunks.count)) }
            }
        }

        public mutating func setCursor(_ next: DiffLineRef?) {
            guard let next, files.indices.contains(next.file), !collapsed.contains(next.file),
                  files[next.file].hunks.indices.contains(next.hunk),
                  files[next.file].hunks[next.hunk].lines.indices.contains(next.line) else {
                cursor = nil
                return
            }
            cursor = next
            preferredSide = next.side
        }

        public mutating func setSelection(_ range: DiffLineRange?) { selection = range }
        public mutating func clearSelection() { selection = nil }

        private var cursorPosition: Int? {
            guard let cursor else { return nil }
            return navigable.firstIndex { index in
                switch visibleRows[index] {
                case .unifiedLine(let f, let h, let line):
                    return f == cursor.file && h == cursor.hunk && line == cursor.line
                case .splitLine(let f, let h, let old, let new):
                    return f == cursor.file && h == cursor.hunk && (cursor.line == old || cursor.line == new)
                default: return false
                }
            }
        }

        public var cursorRowIndex: Int? { cursorPosition.map { navigable[$0] } }

        private func lineRef(at row: Int, preferred: DiffSide) -> DiffLineRef? {
            switch visibleRows[row] {
            case .unifiedLine(let file, let hunk, let line):
                let kind = files[file].hunks[hunk].lines[line].kind
                return .init(file: file, hunk: hunk, line: line, side: kind == .deletion ? .old : .new)
            case .splitLine(let file, let hunk, let old, let new):
                if let old, preferred == .old || new == nil {
                    return .init(file: file, hunk: hunk, line: old, side: .old)
                }
                return new.map { .init(file: file, hunk: hunk, line: $0, side: .new) }
            default: return nil
            }
        }

        @discardableResult private mutating func move(to position: Int, extend: Bool) -> Bool {
            guard !navigable.isEmpty else { return false }
            let row = navigable[min(max(0, position), navigable.count - 1)]
            guard let next = lineRef(at: row, preferred: preferredSide) else { return false }
            let previous = cursor
            cursor = next
            if extend { selection = .init(anchor: selection?.anchor ?? previous ?? next, focus: next) }
            return previous != next || extend
        }

        @discardableResult public mutating func stepLine(_ delta: Int, extendSelection: Bool = false) -> Bool {
            let position: Int
            if let current = cursorPosition {
                let (sum, overflow) = current.addingReportingOverflow(delta)
                position = overflow ? Int.max : sum
            } else {
                position = delta < 0 ? Int.max : 0
            }
            return move(to: position, extend: extendSelection)
        }

        private mutating func jumpHunk(next: Bool) -> (file: Int, hunk: Int)? {
            var found: DiffLineRef?
            for row in navigable {
                guard let candidate = lineRef(at: row, preferred: preferredSide) else { continue }
                let location = (candidate.file, candidate.hunk)
                if let cursor {
                    let origin = (cursor.file, cursor.hunk)
                    if next ? location <= origin : location >= origin { continue }
                }
                if let found, location == (found.file, found.hunk) { continue }
                found = candidate
                if next { break }
            }
            guard let found else { return nil }
            cursor = found
            return (found.file, found.hunk)
        }

        @discardableResult public mutating func nextHunk() -> (file: Int, hunk: Int)? { jumpHunk(next: true) }
        @discardableResult public mutating func prevHunk() -> (file: Int, hunk: Int)? { jumpHunk(next: false) }

        @discardableResult public mutating func switchSplitSide(_ side: DiffSide) -> Bool {
            preferredSide = side
            guard mode == .split, let row = cursorRowIndex, let next = lineRef(at: row, preferred: side) else {
                return false
            }
            let changed = next != cursor
            cursor = next
            return changed
        }

        /// Copy the current selection or cursor in file order, filtering a
        /// split selection to its side only when both endpoints agree.
        public func selectedText() -> String? {
            guard let range = selection ?? cursor.map(DiffLineRange.single) else { return nil }
            let (start, end) = range.ordered()
            let filterSide = mode == .split && start.side == end.side ? start.side : nil
            let low = max(0, start.file)
            let high = min(end.file, files.count - 1)
            guard low <= high else { return nil }
            var lines: [String] = []
            for file in low...high {
                let hunks = files[file].hunks
                let first = file == start.file ? max(0, start.hunk) : 0
                let last = min(file == end.file ? end.hunk : Int.max, hunks.count - 1)
                guard first <= last else { continue }
                for hunk in first...last {
                    let source = hunks[hunk].lines
                    let begin = file == start.file && hunk == start.hunk ? max(0, start.line) : 0
                    let finish = min(file == end.file && hunk == end.hunk ? end.line : Int.max, source.count - 1)
                    guard begin <= finish else { continue }
                    for line in source[begin...finish] {
                        if let filterSide, line.number(filterSide) == nil { continue }
                        lines.append(line.text)
                    }
                }
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }

        public mutating func setHighlights(_ highlights: [DiffHighlight]) { self.highlights = highlights }
        public mutating func clearHighlights() { highlights.removeAll() }
        public func highlightsFor(file: Int, side: DiffSide, lineNumber: UInt32) -> [DiffHighlight] {
            highlights.filter { $0.file == file && $0.side == side && $0.lineNumber == lineNumber }
        }

        @discardableResult public mutating func handleKey(_ event: KeyEvent, pageStep: Int = 20) -> DiffKeyAction {
            let mods = event.mods
            let extend = mods.shift && !mods.cmd && !mods.ctrl && !mods.alt
            let plain = !mods.shift && !mods.cmd && !mods.ctrl && !mods.alt && !mods.logo
            if event.key == .command("c") { return selectedText().map(DiffKeyAction.copyText) ?? .ignored }
            if plain || extend {
                switch event.key {
                case .arrowUp: stepLine(-1, extendSelection: extend)
                case .arrowDown: stepLine(1, extendSelection: extend)
                case .pageUp: stepLine(-max(pageStep, 1), extendSelection: extend)
                case .pageDown: stepLine(max(pageStep, 1), extendSelection: extend)
                case .home: move(to: 0, extend: extend)
                case .end: move(to: Int.max, extend: extend)
                default: return plain ? action(for: event.key) : .ignored
                }
                return extend ? .selectionChanged(selection) : .handled
            }
            return .ignored
        }

        private mutating func action(for key: Key) -> DiffKeyAction {
            switch key {
            case .arrowLeft where mode == .split: switchSplitSide(.old)
            case .arrowRight where mode == .split: switchSplitSide(.new)
            case .text("]"), .text("["):
                if let location = jumpHunk(next: key == .text("]")) {
                    return .jumpHunk(file: location.file, hunk: location.hunk)
                }
            case .space, .text(" "):
                guard let cursor else { return .ignored }
                selection = selection == .single(cursor) ? nil : .single(cursor)
                return .selectionChanged(selection)
            case .enter:
                guard let range = selection ?? cursor.map(DiffLineRange.single) else { return .ignored }
                return .comment(range)
            case .escape:
                guard selection != nil else { return .ignored }
                selection = nil
                return .selectionChanged(nil)
            default: return .ignored
            }
            return .handled
        }
    }
}
