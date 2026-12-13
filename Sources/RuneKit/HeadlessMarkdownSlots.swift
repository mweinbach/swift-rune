import Rune

public extension Headless {
    struct CodeBlockCtx: Sendable, Equatable {
        public let language: String?
        public let code: String
        public let source: Range<Int>
        public let highlights: [MarkdownHighlight]
        public init(language: String? = nil, code: String, source: Range<Int>, highlights: [MarkdownHighlight] = []) {
            self.language = language
            self.code = code
            self.source = source
            self.highlights = highlights
        }
    }
    struct DiagramBlockCtx: Sendable, Equatable {
        public let kind: String
        public let code: String
        public let source: Range<Int>
        public init(kind: String, code: String, source: Range<Int>) {
            self.kind = kind
            self.code = code
            self.source = source
        }
    }
    struct MathBlockCtx: Sendable, Equatable {
        public let tex: String
        public let source: Range<Int>
        public init(tex: String, source: Range<Int>) {
            self.tex = tex
            self.source = source
        }
    }
    struct InlineImageCtx: Sendable, Equatable {
        public let url: String
        public let alt: String
        public let title: String?
        public let source: Range<Int>
        public init(url: String, alt: String, title: String? = nil, source: Range<Int>) {
            self.url = url
            self.alt = alt
            self.title = title
            self.source = source
        }
    }

    typealias TaskToggleHandler = PairEventHandler<Int, MarkdownTaskState, Void>
    typealias CodeBlockSlot<State> = (CodeBlockCtx) -> El<State>
    typealias DiagramSlot<State> = (DiagramBlockCtx) -> El<State>
    typealias MathSlot<State> = (MathBlockCtx) -> El<State>
    typealias InlineImageSlot<State> = (InlineImageCtx) -> El<State>
    typealias ParagraphSlot<State> = ([MarkdownInline], [MarkdownHighlight]) -> El<State>
    typealias HeadingSlot<State> = (Int, [MarkdownInline], String?, [MarkdownHighlight]) -> El<State>
    typealias TaskBoxSlot<State> = (MarkdownTaskState, Bool) -> El<State>

    static func ariaMarkdownDocument<State>(_ el: El<State>, label: String? = nil) -> El<State> {
        let document = el.role("document")
        if let label, !label.allSatisfy(\.isWhitespace) { return document.label(label) }
        return document
    }

    static func ariaMarkdownHeading<State>(_ el: El<State>, level: Int) -> El<State> {
        el.role(.heading).level(max(1, min(6, level)))
    }

    static func ariaMarkdownTask<State>(
        _ el: El<State>, state: MarkdownTaskState, label: String, interactive: Bool
    ) -> El<State> {
        let task = el.role(.checkbox).label(label).focusable(interactive)
        let box = state == .active ? task.checkedMixed() : task.checked(state.isDone)
        return interactive ? box : box.ariaDisabled()
    }

    /// Render an authored document using a combination of custom and default
    /// slots. The default tree carries accessibility, focus and source keys.
    struct MarkdownSlots<State> {
        private let key: String
        private var label: String?
        private var prefix: String
        private var highlights: MarkdownHighlightState?
        private var threeStates = false
        private var code: CodeBlockSlot<State>?
        private var diagram: DiagramSlot<State>?
        private var math: MathSlot<State>?
        private var image: InlineImageSlot<State>?
        private var paragraph: ParagraphSlot<State>?
        private var heading: HeadingSlot<State>?
        private var taskBox: TaskBoxSlot<State>?
        public private(set) var linkHandler: LinkHandler?
        public private(set) var linkSecondaryHandler: LinkSecondaryHandler?
        private var toggle: TaskToggleHandler?

        public init(_ key: String = "") {
            self.key = key
            self.prefix = key
        }
        public init(key: String) { self.init(key) }
        public func label(_ label: String) -> Self { var result = self; result.label = label; return result }
        public func highlightPrefix(_ prefix: String) -> Self { var result = self; result.prefix = prefix; return result }
        public func highlights(_ state: MarkdownHighlightState) -> Self { var result = self; result.highlights = state; return result }
        public func threeStateTasks(_ enabled: Bool = true) -> Self { var result = self; result.threeStates = enabled; return result }
        public func codeSlot(_ slot: @escaping CodeBlockSlot<State>) -> Self { var result = self; result.code = slot; return result }
        public func diagramSlot(_ slot: @escaping DiagramSlot<State>) -> Self { var result = self; result.diagram = slot; return result }
        public func mathSlot(_ slot: @escaping MathSlot<State>) -> Self { var result = self; result.math = slot; return result }
        public func imageSlot(_ slot: @escaping InlineImageSlot<State>) -> Self { var result = self; result.image = slot; return result }
        public func paragraphSlot(_ slot: @escaping ParagraphSlot<State>) -> Self { var result = self; result.paragraph = slot; return result }
        public func headingSlot(_ slot: @escaping HeadingSlot<State>) -> Self { var result = self; result.heading = slot; return result }
        public func taskBoxSlot(_ slot: @escaping TaskBoxSlot<State>) -> Self { var result = self; result.taskBox = slot; return result }
        public func onLink(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onLinkHandler(LinkHandler(f))
        }
        public func onLinkHandler(_ handler: LinkHandler) -> Self {
            var result = self
            result.linkHandler = handler
            return result
        }
        public func onLinkSecondary(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Void) -> Self {
            onLinkSecondaryHandler(LinkSecondaryHandler(f))
        }
        public func onLinkSecondaryHandler(_ handler: LinkSecondaryHandler) -> Self {
            var result = self
            result.linkSecondaryHandler = handler
            return result
        }
        public func onTaskToggle(_ f: @escaping (inout State, Int, MarkdownTaskState, inout Tx) -> Void) -> Self {
            onTaskToggleHandler(TaskToggleHandler(f))
        }
        public func onTaskToggleHandler(_ handler: @escaping TaskToggleHandler.Erased) -> Self {
            onTaskToggleHandler(.fromErased(handler))
        }
        public func onTaskToggleHandler(_ handler: TaskToggleHandler) -> Self {
            var result = self
            result.toggle = handler
            return result
        }
        public var tasksInteractive: Bool { toggle != nil }

        public func wireLinks(_ el: El<State>) -> El<State> {
            var node = el
            if let linkHandler { node = node.onLinkHandler(linkHandler) }
            if let linkSecondaryHandler { node = node.onLinkSecondaryHandler(linkSecondaryHandler) }
            return node
        }
        public func renderImage(_ ctx: InlineImageCtx) -> El<State> {
            image?(ctx) ?? el().role(.image).label(ctx.alt)
        }

        private func keyed(_ el: El<State>, _ index: UInt) -> El<State> {
            guard !key.isEmpty, el.keyId == nil else { return el }
            return el.key("\(key)-b-\(index)")
        }

        private func defaultInlines(_ inlines: [MarkdownInline]) -> El<State> {
            if inlines.count == 1, case let .image(url, alt, title, source) = inlines[0] {
                return renderImage(.init(url: url, alt: alt, title: title, source: source))
            }
            return text(MarkdownInline.plainText(inlines))
        }

        private func table(head: [[MarkdownInline]], rows: [[[MarkdownInline]]]) -> El<State> {
            let header = head.isEmpty ? 0 : 1
            var node: El<State> = col().role(.table).rowCount(rows.count + header).columnCount(head.count)
            func cells(_ cells: [[MarkdownInline]], at rowIndex: Int, role: ElementRole) -> El<State> {
                row().role(.row).rowIndex(rowIndex).children(cells.enumerated().map { index, cell in
                    wireLinks(text(MarkdownInline.plainText(cell))).role(role).columnIndex(index + 1)
                })
            }
            if header != 0 { node = node.child(cells(head, at: 1, role: .columnHeader)) }
            for (index, data) in rows.enumerated() {
                node = node.child(cells(data, at: index + 1 + header, role: .cell))
            }
            return node
        }

        private func listItem(_ item: MarkdownListItem, index: Int, total: Int, block: UInt) -> El<State> {
            let node: El<State> = row().key("\(key)-b-\(block)-li-\(index)")
                .role(.listItem).positionInSet(index + 1, size: total)
            guard let (state, offset) = item.task else { return node }
            let summary: String
            switch item.blocks.first {
            case let .paragraph(inlines, _), let .heading(_, inlines, _, _):
                summary = MarkdownInline.plainText(inlines)
            default: summary = ""
            }
            let label = summary.allSatisfy(\.isWhitespace) ? "Task \(index + 1)" : summary
            var box = taskBox?(state, tasksInteractive) ?? text(state.marker)
            if box.keyId == nil { box = box.key("\(key)-task-\(offset)") }
            if let toggle {
                let next = threeStates ? state.cycle() : state.toggle()
                box = box.onPress { state, tx in
                    toggle.call(&state, offset, next, &tx)
                }.onKey { state, event, tx in
                    guard !event.mods.cmd, !event.mods.ctrl, !event.mods.alt else { return false }
                    switch event.key {
                    case .enter, .space, .text(" "):
                        toggle.call(&state, offset, next, &tx)
                        return true
                    default: return false
                    }
                }
            }
            return node.child(Headless.ariaMarkdownTask(box, state: state, label: label, interactive: tasksInteractive))
        }

        private enum Step {
            case block(MarkdownBlock, UInt)
            case item(MarkdownListItem, index: Int, total: Int, block: UInt)
            case finish(El<State>, count: Int, item: Bool)
        }

        /// Use an explicit traversal stack so deeply nested block quotes and
        /// numbered lists cannot exhaust a small event-thread stack.
        public func build(_ document: MarkdownDocument) -> El<State> {
            var root: El<State> = col()
            if !key.isEmpty { root = root.key(key) }
            var pending: [Step] = []
            var rendered: [El<State>] = []
            func schedule(_ blocks: [MarkdownBlock], firstIndex: UInt) {
                for index in blocks.indices.reversed() {
                    pending.append(.block(blocks[index], firstIndex &+ UInt(index)))
                }
            }
            schedule(document.blocks, firstIndex: 0)
            while let step = pending.popLast() {
                switch step {
                case let .item(item, index, total, block):
                    let node = listItem(item, index: index, total: total, block: block)
                    pending.append(.finish(node, count: item.blocks.count, item: true))
                    schedule(item.blocks, firstIndex: (block &+ 1) &* 1024 &+ UInt(index) &* 32)
                case let .finish(node, count, item):
                    let children = rendered.suffix(count)
                    let container = item ? node.child(col().children(children)) : node.children(children)
                    rendered.removeLast(count)
                    rendered.append(container)
                case let .block(block, index):
                    let node: El<State>
                    func matches(_ source: Range<Int>) -> [MarkdownHighlight] {
                        highlights?.blockHighlights(prefix, source) ?? []
                    }
                    switch block {
                    case let .heading(level, inlines, id, source):
                        let inner = heading?(level, inlines, id, matches(source))
                            ?? text(MarkdownInline.plainText(inlines))
                        node = Headless.ariaMarkdownHeading(wireLinks(inner), level: level)
                    case let .paragraph(inlines, source):
                        node = wireLinks(paragraph?(inlines, matches(source)) ?? defaultInlines(inlines))
                    case let .codeBlock(language, content, source):
                        node = code?(.init(language: language, code: content, source: source, highlights: matches(source)))
                            ?? text(content).role(.code)
                    case let .diagramBlock(kind, content, source):
                        node = diagram?(.init(kind: kind, code: content, source: source))
                            ?? el().role(.figure).label("\(kind) diagram")
                    case let .mathBlock(tex, source):
                        node = math?(.init(tex: tex, source: source))
                            ?? text(tex).role(.figure).label("Math expression")
                    case let .blockQuote(blocks, _):
                        pending.append(.finish(keyed(col().role(.blockquote), index), count: blocks.count, item: false))
                        schedule(blocks, firstIndex: index &* 1024 &+ 1)
                        continue
                    case let .list(_, items, _):
                        pending.append(.finish(keyed(col().role(.list), index), count: items.count, item: false))
                        for i in items.indices.reversed() {
                            pending.append(.item(items[i], index: i, total: items.count, block: index))
                        }
                        continue
                    case let .table(_, head, rows, _):
                        node = table(head: head, rows: rows)
                    case .thematicBreak:
                        node = el().role(.separator)
                    }
                    rendered.append(keyed(node, index))
                }
            }
            return Headless.ariaMarkdownDocument(root, label: label).children(rendered)
        }
    }
}
