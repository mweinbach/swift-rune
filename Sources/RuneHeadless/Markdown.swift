import Rune
import RuneKit

public typealias MarkdownAlignment = Headless.MarkdownAlignment
public typealias MarkdownTaskState = Headless.MarkdownTaskState
public typealias MarkdownInline = Headless.MarkdownInline
public typealias MarkdownListItem = Headless.MarkdownListItem
public typealias MarkdownBlock = Headless.MarkdownBlock
public typealias MarkdownDocument = Headless.MarkdownDocument
public typealias MarkdownHighlight = Headless.MarkdownHighlight
public typealias MarkdownHighlightState = Headless.MarkdownHighlightState
public typealias MarkdownSlots<State> = Headless.MarkdownSlots<State>
public typealias TaskToggleHandler = Headless.TaskToggleHandler
public typealias CodeBlockCtx = Headless.CodeBlockCtx
public typealias DiagramBlockCtx = Headless.DiagramBlockCtx
public typealias MathBlockCtx = Headless.MathBlockCtx
public typealias InlineImageCtx = Headless.InlineImageCtx
public typealias CodeBlockSlot<State> = Headless.CodeBlockSlot<State>
public typealias DiagramSlot<State> = Headless.DiagramSlot<State>
public typealias MathSlot<State> = Headless.MathSlot<State>
public typealias InlineImageSlot<State> = Headless.InlineImageSlot<State>
public typealias ParagraphSlot<State> = Headless.ParagraphSlot<State>
public typealias HeadingSlot<State> = Headless.HeadingSlot<State>
public typealias TaskBoxSlot<State> = Headless.TaskBoxSlot<State>

public func applyTaskToggle(_ source: String, byteOffset: Int, next: MarkdownTaskState) -> String? {
    Headless.applyTaskToggle(source, byteOffset: byteOffset, next: next)
}

public func markdownHighlightKey(_ prefix: String, _ matchIndex: Int) -> String {
    Headless.markdownHighlightKey(prefix, matchIndex)
}

public func findSourceRanges(_ haystack: String, _ query: String, caseSensitive: Bool = false) -> [Range<Int>] {
    Headless.findSourceRanges(haystack, query, caseSensitive: caseSensitive)
}

public func ariaMarkdownDocument<State>(_ el: El<State>, label: String? = nil) -> El<State> {
    Headless.ariaMarkdownDocument(el, label: label)
}

public func ariaMarkdownHeading<State>(_ el: El<State>, level: Int) -> El<State> {
    Headless.ariaMarkdownHeading(el, level: level)
}

public func ariaMarkdownTask<State>(
    _ el: El<State>, state: MarkdownTaskState, label: String, interactive: Bool
) -> El<State> {
    Headless.ariaMarkdownTask(el, state: state, label: label, interactive: interactive)
}
