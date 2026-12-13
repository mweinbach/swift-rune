/// A platform edit command such as a standard AppKit text responder action.
/// Logical commands always follow the string. Visual commands use the layout.
public enum EditCmd: Equatable, Hashable, Sendable {
    case moveForward(extend: Bool)
    case moveBackward(extend: Bool)
    case moveLeft(extend: Bool)
    case moveRight(extend: Bool)
    case moveUp(extend: Bool)
    case moveDown(extend: Bool)
    case moveWordForward(extend: Bool)
    case moveWordBackward(extend: Bool)
    case moveWordLeft(extend: Bool)
    case moveWordRight(extend: Bool)
    case moveToBeginningOfLine(extend: Bool)
    case moveToEndOfLine(extend: Bool)
    case moveToLeftEndOfLine(extend: Bool)
    case moveToRightEndOfLine(extend: Bool)
    case moveToBeginningOfParagraph(extend: Bool)
    case moveToEndOfParagraph(extend: Bool)
    case moveToBeginningOfDocument(extend: Bool)
    case moveToEndOfDocument(extend: Bool)
    case pageUp(extend: Bool)
    case pageDown(extend: Bool)
    case moveParagraphForward(extend: Bool)
    case moveParagraphBackward(extend: Bool)
    case deleteBackward
    case deleteForward
    case deleteWordBackward
    case deleteWordForward
    case deleteToBeginningOfLine
    case deleteToEndOfLine
    case deleteToBeginningOfParagraph
    case deleteToEndOfParagraph
    case transpose
    case yank
    case selectAll
    case selectLine
    case selectParagraph
    case selectWord
    case insertNewline
    case insertNewlineIgnoringFieldEditor
    case insertLineBreak
    case insertTab
    case insertBacktab

    /// Resolve exactly one AppKit selector. Viewport scrolling and cancellation
    /// are deliberately left to the host's ordinary input dispatch.
    public static func fromMacosSelector(_ selector: String) -> EditCmd? {
        guard selector.last == ":" else { return nil }
        var name = selector.dropLast()
        let suffix = "AndModifySelection"
        let extend = name.hasSuffix(suffix)
        if extend { name = name.dropLast(suffix.count) }
        switch name {
        case "moveForward": return .moveForward(extend: extend)
        case "moveBackward": return .moveBackward(extend: extend)
        case "moveLeft": return .moveLeft(extend: extend)
        case "moveRight": return .moveRight(extend: extend)
        case "moveUp": return .moveUp(extend: extend)
        case "moveDown": return .moveDown(extend: extend)
        case "moveWordForward": return .moveWordForward(extend: extend)
        case "moveWordBackward": return .moveWordBackward(extend: extend)
        case "moveWordLeft": return .moveWordLeft(extend: extend)
        case "moveWordRight": return .moveWordRight(extend: extend)
        case "moveToBeginningOfLine": return .moveToBeginningOfLine(extend: extend)
        case "moveToEndOfLine": return .moveToEndOfLine(extend: extend)
        case "moveToLeftEndOfLine": return .moveToLeftEndOfLine(extend: extend)
        case "moveToRightEndOfLine": return .moveToRightEndOfLine(extend: extend)
        case "moveToBeginningOfParagraph": return .moveToBeginningOfParagraph(extend: extend)
        case "moveToEndOfParagraph": return .moveToEndOfParagraph(extend: extend)
        case "moveToBeginningOfDocument": return .moveToBeginningOfDocument(extend: extend)
        case "moveToEndOfDocument": return .moveToEndOfDocument(extend: extend)
        case "pageUp": return .pageUp(extend: extend)
        case "pageDown": return .pageDown(extend: extend)
        case "moveParagraphForward" where extend: return .moveParagraphForward(extend: extend)
        case "moveParagraphBackward" where extend: return .moveParagraphBackward(extend: extend)
        default: break
        }
        guard !extend else { return nil }
        switch name {
        case "deleteBackward", "deleteBackwardByDecomposingPreviousCharacter": return .deleteBackward
        case "deleteForward": return .deleteForward
        case "deleteWordBackward": return .deleteWordBackward
        case "deleteWordForward": return .deleteWordForward
        case "deleteToBeginningOfLine": return .deleteToBeginningOfLine
        case "deleteToEndOfLine": return .deleteToEndOfLine
        case "deleteToBeginningOfParagraph": return .deleteToBeginningOfParagraph
        case "deleteToEndOfParagraph": return .deleteToEndOfParagraph
        case "transpose": return .transpose
        case "yank": return .yank
        case "selectAll": return .selectAll
        case "selectLine": return .selectLine
        case "selectParagraph": return .selectParagraph
        case "selectWord": return .selectWord
        case "insertNewline", "insertParagraphSeparator": return .insertNewline
        case "insertNewlineIgnoringFieldEditor": return .insertNewlineIgnoringFieldEditor
        case "insertLineBreak": return .insertLineBreak
        case "insertTab", "insertTabIgnoringFieldEditor": return .insertTab
        case "insertBacktab": return .insertBacktab
        default: return nil
        }
    }

    internal var moveExtend: Bool? {
        switch self {
        case .moveForward(let value),
             .moveBackward(let value),
             .moveLeft(let value),
             .moveRight(let value),
             .moveUp(let value),
             .moveDown(let value),
             .moveWordForward(let value),
             .moveWordBackward(let value),
             .moveWordLeft(let value),
             .moveWordRight(let value),
             .moveToBeginningOfLine(let value),
             .moveToEndOfLine(let value),
             .moveToLeftEndOfLine(let value),
             .moveToRightEndOfLine(let value),
             .moveToBeginningOfParagraph(let value),
             .moveToEndOfParagraph(let value),
             .moveToBeginningOfDocument(let value),
             .moveToEndOfDocument(let value),
             .pageUp(let value),
             .pageDown(let value),
             .moveParagraphForward(let value),
             .moveParagraphBackward(let value):
            return value
        default: return nil
        }
    }

    /// True for caret motion and selection commands, including select-all.
    public var isReadOnlySafe: Bool {
        switch self {
        case .selectAll, .selectLine, .selectParagraph, .selectWord: true
        default: moveExtend != nil
        }
    }

    internal var preservesColumn: Bool {
        switch self {
        case .moveUp, .moveDown, .pageUp, .pageDown: true
        default: false
        }
    }

    internal var isMultiCaretMove: Bool {
        switch self {
        case .moveToBeginningOfDocument, .moveToEndOfDocument: false
        default: moveExtend != nil
        }
    }
}

/// All selectors dispatched for a single native key event. An unknown non-noop
/// selector consumes printable fallback text without inventing a command.
public struct KeyCommands: Equatable, Sendable {
    public var cmds: [EditCmd]
    public var fromSelector: Bool

    public init(cmds: [EditCmd] = [], fromSelector: Bool = false) {
        self.cmds = cmds
        self.fromSelector = fromSelector
    }

    public static func fromMacosSelectors(_ selectors: [String]) -> KeyCommands {
        var commands = KeyCommands()
        commands.cmds.reserveCapacity(selectors.count)
        for selector in selectors { commands.appendMacosSelector(selector) }
        return commands
    }

    public mutating func appendMacosSelector(_ selector: String) {
        guard !selector.isEmpty, selector != "noop:" else { return }
        fromSelector = true
        if let command = EditCmd.fromMacosSelector(selector) { cmds.append(command) }
    }

    public var isEmpty: Bool { !fromSelector && cmds.isEmpty }

    public mutating func removeAll(keepingCapacity keep: Bool = false) {
        fromSelector = false
        cmds.removeAll(keepingCapacity: keep)
    }

    internal enum Dispatch { case normalKey, runCommands, suppressText }

    internal func dispatch(for key: Key) -> Dispatch {
        guard fromSelector else { return .normalKey }
        if cmds.isEmpty {
            if case .text = key { return .suppressText }
            return .normalKey
        }
        if cmds.count == 1 {
            switch (key, cmds[0]) {
            case (.enter, .insertNewline), (.enter, .insertNewlineIgnoringFieldEditor), (.enter, .insertLineBreak),
                 (.tab, .insertTab), (.tab, .insertBacktab),
                 (.home, .moveToBeginningOfDocument), (.home, .moveToEndOfDocument),
                 (.end, .moveToBeginningOfDocument), (.end, .moveToEndOfDocument):
                return .normalKey
            default: break
            }
        }
        return .runCommands
    }
}
