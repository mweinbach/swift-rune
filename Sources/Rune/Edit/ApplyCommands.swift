/// Platform commands bypass app-level key remapping, while still using the
/// editor's normal grapheme, rich-text, undo, and user input rules.
public extension TextEdit {
    @discardableResult
    mutating func applyCommands(
        _ commands: [EditCmd], layout: ShapedText? = nil, readOnly: Bool = false,
        killBuffer: inout String, pageLines: Int = 10, platform: KeyPlatform = .current,
        textSystem: TextSystem? = nil, pixelScale: Float = 1
    ) -> EditOutcome {
        var result: EditOutcome = .ignored
        var currentLayout = layout
        for command in commands {
            let outcome = applyCommand(command, layout: currentLayout, readOnly: readOnly,
                                       killBuffer: &killBuffer, pageLines: pageLines, platform: platform,
                                       textSystem: textSystem, pixelScale: pixelScale)
            switch outcome {
            case .submit: result = .submit
            case .modified:
                // Glyphs and line numbers refer to the previous document.
                currentLayout = nil
                if result != .submit { result = .modified }
            case .navigation:
                if result == .ignored { result = .navigation }
            case .ignored: break
            case .copy: result = outcome
            }
        }
        return result
    }

    @discardableResult
    mutating func applyCommands(
        _ commands: [EditCmd], layout: ShapedText? = nil, readOnly: Bool = false,
        pageLines: Int = 10, platform: KeyPlatform = .current
    ) -> EditOutcome {
        var local = ""
        return applyCommands(commands, layout: layout, readOnly: readOnly, killBuffer: &local,
                             pageLines: pageLines, platform: platform)
    }

    @discardableResult
    mutating func applyCommand(
        _ command: EditCmd, layout: ShapedText? = nil, readOnly: Bool = false,
        pageLines: Int = 10, platform: KeyPlatform = .current
    ) -> EditOutcome {
        var local = ""
        return applyCommand(command, layout: layout, readOnly: readOnly, killBuffer: &local,
                            pageLines: pageLines, platform: platform)
    }

    @discardableResult
    mutating func applyCommand(
        _ command: EditCmd, layout: ShapedText? = nil, readOnly: Bool = false,
        killBuffer: inout String, pageLines: Int = 10, platform: KeyPlatform = .current,
        textSystem: TextSystem? = nil, pixelScale: Float = 1
    ) -> EditOutcome {
        guard !readOnly || command.isReadOnlySafe else { return .ignored }
        syncRichInvariants()
        if command.isReadOnlySafe { breakHistoryGroup() }
        if !command.preservesColumn { caretColumn = .free }
        if command.isMultiCaretMove, !secondaryCaretsStorage.isEmpty {
            var secondary = secondaryCaretsStorage
            secondaryCaretsStorage.removeAll()
            _ = applyCommand(command, layout: layout, readOnly: true, killBuffer: &killBuffer,
                             pageLines: pageLines, platform: platform, textSystem: textSystem, pixelScale: pixelScale)
            let primary = SecondaryCaret(anchor: anchor, focus: cursor, column: caretColumn, affinity: caretAffinity)
            for i in secondary.indices {
                setSelectionRaw(anchor: secondary[i].anchor, cursor: secondary[i].focus)
                caretColumn = secondary[i].column
                caretAffinity = secondary[i].affinity
                _ = applyCommand(command, layout: layout, readOnly: true, killBuffer: &killBuffer,
                                 pageLines: pageLines, platform: platform, textSystem: textSystem, pixelScale: pixelScale)
                secondary[i] = SecondaryCaret(anchor: anchor, focus: cursor, column: caretColumn, affinity: caretAffinity)
            }
            setSelectionRaw(anchor: primary.anchor, cursor: primary.focus)
            caretColumn = primary.column
            caretAffinity = primary.affinity
            secondaryCaretsStorage = secondary
            normalizeCarets()
            return .navigation
        }
        let extend = command.moveExtend == true
        if isHiddenMultiline, command.isReadOnlySafe, command != .selectAll {
            let select = extend || command.moveExtend == nil
            setSelectionRaw(anchor: select ? 0 : text.utf8.count, cursor: text.utf8.count)
            return .navigation
        }
        let shift = Mods(shift: extend)
        let word = Mods(shift: extend, alt: true)
        let key: KeyEvent
        switch command {
        case .moveLeft: key = KeyEvent(key: .arrowLeft, mods: shift)
        case .moveRight: key = KeyEvent(key: .arrowRight, mods: shift)
        case .moveWordLeft: key = KeyEvent(key: .arrowLeft, mods: word)
        case .moveWordRight: key = KeyEvent(key: .arrowRight, mods: word)
        case .moveUp: key = KeyEvent(key: .arrowUp, mods: shift)
        case .moveDown: key = KeyEvent(key: .arrowDown, mods: shift)
        case .deleteBackward: key = KeyEvent(key: .backspace)
        case .deleteForward: key = KeyEvent(key: .delete)
        case .insertTab: key = KeyEvent(key: .tab)
        case .insertBacktab: key = KeyEvent(key: .tab, mods: Mods(shift: true))
        case .insertNewline: key = KeyEvent(key: .enter)
        case .moveForward, .moveBackward, .moveWordForward, .moveWordBackward:
            let forward = command == .moveForward(extend: extend) || command == .moveWordForward(extend: extend)
            if !extend && hasSelection {
                collapseHorizontalSelection(right: forward, layout: layout, textSystem: textSystem, pixelScale: pixelScale)
            } else {
                let target: Int
                switch command {
                case .moveForward: target = pillAfter(cursor) ?? nextVisibleChar(cursor)
                case .moveBackward: target = pillBefore(cursor) ?? prevVisibleChar(cursor)
                case .moveWordForward: target = nextWord(cursor, platform: platform)
                default: target = prevWord(cursor, platform: platform)
                }
                setCursor(utf8Offset: target, extendSelection: extend)
            }
            return .navigation
        case .moveToBeginningOfLine, .moveToLeftEndOfLine, .moveToEndOfLine, .moveToRightEndOfLine:
            let end = command == .moveToEndOfLine(extend: extend) || command == .moveToRightEndOfLine(extend: extend)
            moveToLineEdge(end: end, extend: extend, layout: layout, textSystem: textSystem)
            return .navigation
        case .moveToBeginningOfDocument, .moveToEndOfDocument:
            let end = command == .moveToEndOfDocument(extend: extend)
            setCursor(utf8Offset: end ? text.utf8.count : 0, extendSelection: extend)
            return .navigation
        case .moveToBeginningOfParagraph, .moveParagraphBackward:
            var target = paragraphStart(cursor)
            if case .moveParagraphBackward = command, target == cursor, target > 0 {
                target = paragraphStart(target - 1)
            }
            setCursor(utf8Offset: target, extendSelection: extend)
            return .navigation
        case .moveToEndOfParagraph, .moveParagraphForward:
            var target = paragraphEnd(cursor)
            if case .moveParagraphForward = command, target == cursor, target < text.utf8.count {
                target = paragraphEnd(target + 1)
            }
            setCursor(utf8Offset: target, extendSelection: extend)
            return .navigation
        case .pageUp, .pageDown:
            movePage(down: command == .pageDown(extend: extend), pageLines: pageLines, extend: extend,
                     layout: layout, textSystem: textSystem, pixelScale: pixelScale)
            return .navigation
        case .deleteWordBackward, .deleteWordForward, .deleteToBeginningOfLine, .deleteToEndOfLine,
             .deleteToBeginningOfParagraph, .deleteToEndOfParagraph:
            return deleteCommand(command, layout: layout, textSystem: textSystem, platform: platform, killBuffer: &killBuffer)
        case .transpose:
            return transposeAtCaret()
        case .yank:
            let clean = sanitizeInput(killBuffer)
            guard !clean.isEmpty else { return .ignored }
            breakHistoryGroup()
            let before = text
            insert(clean, kind: .other)
            return HistoryText.sameBytes(text, before) ? .ignored : .modified
        case .selectAll:
            selectAll()
            return .navigation
        case .selectLine:
            let start = commandLineEdge(at: cursor, end: false, layout: layout, textSystem: textSystem)
            let end = commandLineEdge(at: cursor, end: true, layout: layout, textSystem: textSystem)
            setSelection(anchor: start, focus: end)
            return .navigation
        case .selectParagraph:
            setSelection(anchor: paragraphStart(cursor), focus: paragraphEnd(cursor))
            return .navigation
        case .selectWord:
            let range = wordAt(cursor)
            setSelection(anchor: range.lowerBound, focus: range.upperBound)
            return .navigation
        case .insertNewlineIgnoringFieldEditor, .insertLineBreak:
            guard preedit == nil, multiline else { return .ignored }
            let before = text
            if !secondaryCaretsStorage.isEmpty || isSecure {
                insert("\n", kind: .lineBreak)
            } else {
                let soft = command == .insertLineBreak
                insertNewline(blockForNewLine: soft ? activeBlock : .paragraph, soft: soft)
            }
            return HistoryText.sameBytes(text, before) ? .ignored : .modified
        }
        return handleKeyInner(key, layout: layout, textSystem: textSystem, pixelScale: pixelScale,
                              readOnly: readOnly, platform: platform)
    }
}

extension TextEdit {
    func paragraphStart(_ offset: Int) -> Int {
        isSecure && !isRevealed ? 0 : lineStart(for: offset)
    }

    func paragraphEnd(_ offset: Int) -> Int {
        isSecure && !isRevealed ? text.utf8.count : lineEnd(for: offset)
    }

    /// Select the previous word at its whitespace boundary. Pills are atomic
    /// even if the platform word iterator would split their punctuation.
    func wordAt(_ offset: Int) -> Range<Int> {
        let count = text.utf8.count
        if isSecure && !isRevealed { return 0..<count }
        let at = max(0, min(count, offset))
        let pills = richMarks.filter { $0.mark.isPill }
        if let pill = pills.first(where: {
            $0.start <= at && (at < $0.end || (at == count && $0.end == count))
        }) { return pill.range }
        var (lo, hi) = SelectionMath.unitRange(in: text, at: at, unit: .word)
        if lo == at && lo > 0 && HistoryText.slice(text, lo, hi).allSatisfy(\.isWhitespace) {
            let previous = prevGraphemeUTF8(from: lo)
            if !HistoryText.slice(text, previous, lo).allSatisfy(\.isWhitespace) {
                (lo, hi) = SelectionMath.unitRange(in: text, at: previous, unit: .word)
            }
        }
        for pill in pills where pill.start < hi && pill.end > lo {
            if pill.end <= at { lo = max(lo, pill.end) }
            else if pill.start >= at { hi = min(hi, pill.start) }
            else { return pill.range }
        }
        return lo..<max(lo, hi)
    }

    private func commandLineEdge(at byte: Int, end: Bool, layout: ShapedText?, textSystem: TextSystem?) -> Int {
        if isSecure && !isRevealed { return end ? text.utf8.count : 0 }
        if let layout, layout.cursorLineCount > 0 {
            let index = hasDisplayTransforms ? displayIndex(forUTF8Offset: byte) : byte
            let edge = (textSystem ?? TextSystem()).lineEdge(in: layout, utf8Offset: index, toEnd: end,
                                                             affinity: caretAffinity).utf8Offset
            return hasDisplayTransforms ? modelIndex(edge) : edge
        }
        if hasDisplayTransforms && byte == cursor { return displayLineEdge(end: end) }
        return end ? paragraphEnd(byte) : paragraphStart(byte)
    }

    private mutating func deleteCommand(
        _ command: EditCmd, layout: ShapedText?, textSystem: TextSystem?, platform: KeyPlatform,
        killBuffer: inout String
    ) -> EditOutcome {
        let byWord = command == .deleteWordForward || command == .deleteWordBackward
        if !byWord { breakHistoryGroup() }
        func collapsed(_ edit: TextEdit, _ at: Int) -> (Int, Int) {
            switch command {
            case .deleteWordBackward: return (edit.prevWord(at, platform: platform), at)
            case .deleteWordForward: return (at, edit.nextWord(at, platform: platform))
            case .deleteToBeginningOfParagraph: return (edit.paragraphStart(at), at)
            case .deleteToBeginningOfLine:
                return (edit.commandLineEdge(at: at, end: false, layout: layout, textSystem: textSystem), at)
            default:
                let paragraph = command == .deleteToEndOfParagraph
                var end = paragraph ? edit.paragraphEnd(at) :
                    edit.commandLineEdge(at: at, end: true, layout: layout, textSystem: textSystem)
                if end <= at && at < edit.text.utf8.count {
                    let bytes = edit.text.utf8
                    if paragraph || bytes[bytes.index(bytes.startIndex, offsetBy: at)] == 10 {
                        end = edit.nextGraphemeUTF8(from: at)
                    }
                }
                return (at, max(at, end))
            }
        }
        let before = text
        if !secondaryCaretsStorage.isEmpty {
            multiErase(kind: .deleteRun, collapsed: collapsed)
        } else if isHiddenMultiline && isPristine {
            insert("", kind: .deleteRun)
        } else {
            let range = selectedUTF8Range
            let (a, b) = range.isEmpty ? collapsed(self, cursor) : (range.lowerBound, range.upperBound)
            guard a < b else { return .ignored }
            if !isSecure { killBuffer = HistoryText.slice(text, a, b) }
            replaceCommandRange(a..<b, with: "", kind: byWord && !range.isEmpty ? .delete : .deleteRun)
        }
        return HistoryText.sameBytes(text, before) ? .ignored : .modified
    }

    private mutating func replaceCommandRange(_ bytes: Range<Int>, with replacement: String, kind: EditKind) {
        let (a, b) = coverPills(bytes.lowerBound, bytes.upperBound)
        let range = a..<b
        let before = captureUndoBaseline()
        let styles = replacement.isEmpty ? [] : replacementMarks(for: range)
        applyRichReplace(range: range, replacement: replacement, insertedMarks: styles,
                         newLineBlock: nil, markNewLinesSoft: false)
        adjustMarks(replacedRange: range, newLength: replacement.utf8.count)
        let end = a + replacement.utf8.count
        setSelectionRaw(anchor: end, cursor: end)
        caretColumn = .free
        caretAffinity = .downstream
        markEdited()
        recordUndoChange(before: before, kind: kind)
    }

    private mutating func transposeAtCaret() -> EditOutcome {
        guard !isSecure || isRevealed, !hasDisplayTransforms, secondaryCaretsStorage.isEmpty,
              !hasSelection, cursor > 0 else { return .ignored }
        let bytes = text.utf8
        let lineEnd = cursor == bytes.count || bytes[bytes.index(bytes.startIndex, offsetBy: cursor)] == 10
        let middle = lineEnd ? prevGraphemeUTF8(from: cursor) : cursor
        guard middle > 0 else { return .ignored }
        let lo = prevGraphemeUTF8(from: middle), hi = lineEnd ? cursor : nextGraphemeUTF8(from: middle)
        guard !HistoryText.slice(text, lo, hi).contains("\n"),
              !richMarks.contains(where: { $0.mark.isPill && $0.start < hi && $0.end > lo }) else { return .ignored }
        let swapped = HistoryText.slice(text, middle, hi) + HistoryText.slice(text, lo, middle)
        breakHistoryGroup()
        replaceCommandRange(lo..<hi, with: swapped, kind: .other)
        return .modified
    }

    private mutating func movePage(
        down: Bool, pageLines: Int, extend: Bool, layout: ShapedText?, textSystem: TextSystem?, pixelScale: Float
    ) {
        let steps = max(1, pageLines)
        let edge = down ? text.utf8.count : 0
        if isSecure && !isRevealed {
            setCursor(utf8Offset: edge, extendSelection: extend)
        } else if let layout {
            let system = textSystem ?? TextSystem()
            for _ in 0..<steps {
                let old = cursor
                moveLine(delta: down ? 1 : -1, in: layout, textSystem: system, pixelScale: pixelScale, extend: extend)
                if cursor == old {
                    setCursor(utf8Offset: edge, extendSelection: extend)
                    break
                }
            }
        } else {
            let line = paragraphStart(cursor)
            let col = HistoryText.slice(text, line, cursor).unicodeScalars.count
            var start = line
            for _ in 0..<steps {
                if down {
                    let end = paragraphEnd(start)
                    if end >= text.utf8.count { start = edge; break }
                    start = end + 1
                } else {
                    if start == 0 { setCursor(utf8Offset: 0, extendSelection: extend); return }
                    start = paragraphStart(start - 1)
                }
            }
            let row = HistoryText.slice(text, start, paragraphEnd(start))
            let prefix = row.unicodeScalars.prefix(col)
            let byte = start + prefix.reduce(0) { $0 + $1.utf8.count }
            setCursor(utf8Offset: byte, extendSelection: extend)
        }
    }
}
