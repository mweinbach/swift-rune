import Rune

public enum DescriptionListLayout: Sendable, Hashable { case horizontal, stacked }

private struct DescriptionMetrics {
    let labelWidth: Float
    let columnGap: Float
    let rowGap: Float
    let stackedGap: Float
    let dividerPadding: Float
    let label: TextStyle
    let value: TextStyle
    let mono: TextStyle

    init(_ k: Kit, _ size: ControlSize) {
        let box: (width: Float, column: Float, row: Float, stack: Float, divider: Float)
        switch size {
        case .mini:
            box = (88, 8, 4, 1, 3)
            label = k.ty.small.lh(k.textSize(16))
            value = label
        case .small, .sm:
            box = (100, 10, 6, 1, 4)
            label = k.caption()
            value = k.ty.textXsmall.lh(k.textSize(16))
        case .regular, .md:
            box = (112, 12, 8, 2, 6)
            label = k.caption()
            value = k.ty.ui
        case .large, .lg:
            box = (132, 14, 10, 2, 8)
            label = k.ty.textXsmall
            value = k.ty.body
        case .extraLarge:
            box = (152, 16, 12, 3, 10)
            label = k.ty.ui
            value = k.ty.body
        }
        labelWidth = k.textSize(box.width)
        columnGap = box.column
        rowGap = box.row
        stackedGap = box.stack
        dividerPadding = box.divider
        var mono = k.ty.mono
        mono.weight = value.weight
        mono.lineHeight = value.lineHeight
        mono.size = max(value.size - k.textSize(1), k.textSize(10))
        self.mono = mono
    }
}

/// A semantic description list. Text values share a selection group by default.
/// A custom value keeps its own selection and interaction behavior.
public struct DescriptionList<State> {
    private enum Value { case text(String), mono(String), custom(El<State>) }
    private var entries: [(String, Value)] = []
    private var keyValue: String?
    private var accessibleLabel: String?
    private var size: ControlSize = .regular
    private var orientation: DescriptionListLayout = .horizontal
    private var labelWidthValue: Float?
    private var alignment: TextAlign = .leading
    private var columnGapValue: Float?
    private var rowGapValue: Float?
    private var showsDividers = false
    private var isSelectable = true
    private var labelsSelectable = false

    public init() {}
    public func key(_ key: String) -> Self { var c = self; c.keyValue = kitNonblank(key); return c }
    public func label(_ label: String) -> Self { var c = self; c.accessibleLabel = kitNonblank(label); return c }
    public func item(_ label: String, _ value: String) -> Self {
        var c = self
        c.entries.append((label, .text(value)))
        return c
    }
    public func itemMono(_ label: String, _ value: String) -> Self {
        var c = self
        c.entries.append((label, .mono(value)))
        return c
    }
    public func itemEl(_ label: String, _ value: El<State>) -> Self {
        var c = self
        c.entries.append((label, .custom(value)))
        return c
    }
    public func items(_ items: some Sequence<(String, String)>) -> Self {
        var c = self
        let estimate = items.underestimatedCount
        if estimate > 0 { c.entries.reserveCapacity(c.entries.count + estimate) }
        for (label, value) in items { c.entries.append((label, .text(value))) }
        return c
    }
    public func controlSize(_ size: ControlSize) -> Self { var c = self; c.size = size; return c }
    public func layout(_ layout: DescriptionListLayout) -> Self { var c = self; c.orientation = layout; return c }
    public func labelWidth(_ value: Float) -> Self { var c = self; c.labelWidthValue = kitNonNeg(value); return c }
    public func labelAlign(_ value: TextAlign) -> Self { var c = self; c.alignment = value; return c }
    public func columnGap(_ value: Float) -> Self { var c = self; c.columnGapValue = kitNonNeg(value); return c }
    public func rowGap(_ value: Float) -> Self { var c = self; c.rowGapValue = kitNonNeg(value); return c }
    public func dividers(_ on: Bool = true) -> Self { var c = self; c.showsDividers = on; return c }
    public func selectable(_ on: Bool = true) -> Self { var c = self; c.isSelectable = on; return c }
    public func selectableLabels(_ on: Bool = true) -> Self { var c = self; c.labelsSelectable = on; return c }

    public func build(_ k: Kit) -> El<State> {
        let m = DescriptionMetrics(k, size)
        let padding = showsDividers ? rowGapValue.map { $0 * 0.5 } ?? m.dividerPadding : 0
        let inset = max(0, (m.value.resolvedLineHeight - m.label.resolvedLineHeight) * 0.5)
        var root: El<State> = col().role(.descriptionList).wFull().itemsStretch().selectionGroup(isSelectable)
        if !showsDividers { root = root.gap(rowGapValue ?? m.rowGap) }
        if let keyValue { root = root.key(keyValue) }
        if let accessibleLabel { root = root.label(accessibleLabel) }
        for (index, entry) in entries.enumerated() {
            if showsDividers && index > 0 {
                root = root.child(el().key("divider-\(index)").role(.separator).wFull()
                    .h(k.dividerThickness()).bg(k.c.borderMuted).a11yHidden())
            }
            let caption: El<State> = text(entry.0).key("text").font(m.label).color(k.c.textMuted)
                .textAlign(alignment).wrap(.wrap).wFull().selectable(isSelectable && labelsSelectable)
            var term: El<State> = el().key("term").role(.term).child(caption)
            let value: El<State>
            switch entry.1 {
            case .text(let string):
                value = text(string).key("text").font(m.value).color(k.c.textBase).wrap(.wrap).wFull().selectable(isSelectable)
            case .mono(let string):
                value = text(string).key("text").font(m.mono).color(k.c.textBase).wrap(.wrap).wFull().selectable(isSelectable)
            case .custom(let custom):
                value = custom
            }
            var definition: El<State> = col().key("definition").role(.definition).itemsStart().child(value)
            let item: El<State>
            switch orientation {
            case .horizontal:
                term = term.w(labelWidthValue ?? m.labelWidth).shrink(0)
                if inset > 0 { term = term.pt(inset) }
                definition = definition.grow(1).shrink(1).minW(0)
                item = row().gap(columnGapValue ?? m.columnGap)
            case .stacked:
                term = term.wFull()
                definition = definition.wFull()
                item = col().gap(m.stackedGap)
            }
            root = root.child(item.key("item-\(index)").role(.presentation).wFull().itemsStart()
                .py(padding).child(term).child(definition))
        }
        return root
    }
}
