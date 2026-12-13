import Foundation
import RuneMotion

public extension Runtime {
    /// Current DOM accessibility items in paint order (`Runtime::a11y_json`). Each
    /// `a` refers to an earlier container in the array. The snapshot uses absolute
    /// CSS coordinates and does not advance the web host's incremental patch state.
    /// In automation mode the focused editor remains mounted as a form control.
    func a11yJSON() -> String {
        a11yJSON(automation: webAutomation)
    }

    /// Override the host automation mode for this read only.
    func a11yJSON(automation: Bool) -> String {
        let items = WebAccessibilitySnapshot(self, automation: automation).items()
        let fields = items.map(WebA11yPatchState.serialize)
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Font metrics for a text or heading item in the browser accessibility mirror.
public struct WebA11yMirrorFont: Sendable, Equatable {
    public var family: String
    public var weight: Float
    public var lineHeight: Float
    public var tracking: Float
    public var italic: Bool
    public var align: String
    public var textTransform: TextCase?

    public init(family: String, weight: Float, lineHeight: Float, tracking: Float,
                italic: Bool, align: String, textTransform: TextCase? = nil) {
        self.family = family
        self.weight = weight
        self.lineHeight = lineHeight
        self.tracking = tracking
        self.italic = italic
        self.align = align
        self.textTransform = textTransform
    }

    var fields: [Any] {
        var values: [Any] = [family, weight, lineHeight, tracking, italic, align]
        if let textTransform { values.append(textTransform.rawValue) }
        return values
    }

    fileprivate static func familyName(_ family: FontFamily) -> String {
        switch family {
        case .systemUI: return "sans"
        case .monospace, .systemMono: return "mono"
        case .custom(let name):
            let clean = name.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0) && !"\"'\\;{}<>".unicodeScalars.contains($0)
            }
            let trimmed = String(clean).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "sans" : trimmed
        }
    }
}

private func roundCSS(_ value: Float) -> Float {
    let scaled = (value * 10).rounded() / 10
    return scaled.isFinite && scaled != 0 ? scaled : 0
}

private struct WebMirrorContext {
    var parent: Int?
    var flow: Flow
    var scroll = SIMD2<Double>.zero
    var inControl = false
    var selects = true
}

/// Use the native projection for names, edit snapshots, virtual positions, and
/// relationships. Walk the physical edges to retain unlabelled test selectors,
/// anonymous scrollers, and the siblings of a control with nested actions.
private final class WebAccessibilitySnapshot<State> {
    typealias Node = Runtime<State>.FlatNode
    typealias Item = WebA11yMirrorItem

    let runtime: Runtime<State>
    let automation: Bool
    let nodes: [Node]
    let edges: AccessibilityTreeEdges
    let visible: [Bool]?
    let zoom: Float
    var semantic: [Int: AccessibilityNode] = [:]
    var output: [Item] = []
    var previousInline: (index: Int, owner: Int?, selectable: Bool, count: Int)?
    var duplicateKeys: Set<TextUTF8Key> = []

    init(_ runtime: Runtime<State>, automation: Bool) {
        self.runtime = runtime
        self.automation = automation
        zoom = max(1e-3, runtime.zoom())
        let nodes = runtime.flatNodes
        self.nodes = nodes
        edges = AccessibilityTreeEdges(count: nodes.count) { nodes[$0].parentIndex }
        visible = runtime.a11yVisibleMask(isExiting: runtime.scene.isExiting)
    }

    func items() -> [Item] {
        guard !nodes.isEmpty else { return [] }
        let root = runtime.accessibilitySnapshot(securePaths: [], webPortalControls: true, deferredBranch: nil)
        var pending = [root]
        while let item = pending.popLast() {
            if let path = item.runtimePath, let i = runtime.webMirrorIndex(path) { semantic[i] = item }
            pending.append(contentsOf: item.children)
        }
        if nodes.contains(where: { $0.el.ownsPortal }) {
            var used = Set<TextUTF8Key>()
            for node in nodes where !runtime.scene.isExiting(node.nodeId) {
                if let key = node.key, !used.insert(TextUTF8Key(key)).inserted { duplicateKeys.insert(TextUTF8Key(key)) }
            }
        }
        let context = WebMirrorContext(flow: nodes[0].flow)
        var stack = edges.roots.reversed().map { ($0, context) }
        while let (i, inherited) = stack.popLast() {
            guard let next = visit(i, inherited) else { continue }
            for child in edges.children(of: i).reversed() { stack.append((child, next)) }
        }
        return output
    }

    func id(_ i: Int) -> String? {
        guard let key = nodes[i].key, let base = webAnchorID(key) else { return nil }
        if duplicateKeys.contains(TextUTF8Key(key)), runtime.enclosingPortalOwnerIndex(i) != nil {
            return "\(base)--p\(nodes[i].nodeId.rawValue)"
        }
        return base
    }

    func relation(_ keys: [String]) -> String? {
        let tokens = keys.compactMap { key -> String? in
            if let i = runtime.webMirrorIndex(key) { return id(i) }
            return webAnchorID(key)
        }
        return tokens.isEmpty ? nil : tokens.joined(separator: " ")
    }

    func aria(_ el: El<State>, _ node: AccessibilityNode?, secure: Bool) -> WebA11yMirrorAria {
        var a = WebA11yMirrorAria()
        a.multiselectable = node?.isMultiselectable ?? false
        a.required = node?.isRequired ?? false
        a.invalid = el.a11yInvalid
        a.readOnly = el.a11yReadOnly
        a.roleDescription = node?.roleDescription
        a.sorted = el.a11ySorted
        a.shortcut = el.a11yShortcutHint.flatMap(WebAccessibilityShortcuts.normalize)
        a.current = node?.current
        a.rowCount = node?.rowCount
        a.columnCount = node?.columnCount
        a.rowIndex = node?.rowIndex.map { $0 + 1 }
        a.columnIndex = node?.columnIndex.map { $0 + 1 }
        a.rowSpan = node?.rowSpan.flatMap { $0 > 1 ? $0 : nil }
        a.columnSpan = node?.columnSpan.flatMap { $0 > 1 ? $0 : nil }
        if el.role == .list, let start = node?.listStart, start != 1 {
            a.listStart = Int(exactly: start)
        }
        if !secure, let node {
            a.hasPopup = node.hasPopup
            a.orientation = node.orientation
            a.autoComplete = node.autoComplete
            a.controls = relation(node.controls)
            a.owns = relation(node.owns)
        }
        if el.hasEditLens {
            a.multiline = !secure && !el.isSingleLineInput
            a.readOnly = a.readOnly || !el.hasEditAccess || node?.isReadOnly == true
            a.placeholder = el.placeholder.flatMap { $0.isEmpty ? nil : $0 }
        }
        return a
    }

    func rect(_ i: Int, _ shift: SIMD2<Double>) -> [Float] {
        let n = nodes[i]
        let box = runtime.presentedRectByPath[n.path] ?? n.targetRect
        let x = (Double(box.left) + shift.x) * Double(zoom)
        let y = (Double(box.top) + shift.y + Double(runtime.pageOffset)) * Double(zoom)
        return [roundCSS(Float(x)), roundCSS(Float(y)), roundCSS(max(0, box.width) * zoom),
                roundCSS(max(0, box.height) * zoom)]
    }

    func actions(_ node: AccessibilityNode?, on item: Item, parent: Int?, dir: String?) {
        guard let node, !node.isDisabled else { return }
        for action in node.customActions {
            var extra = Item(kind: "button", path: item.path, rect: [item.rect[0], item.rect[1], 1, 1])
            extra.text = action.description
            extra.customAction = action.name
            extra.parent = parent
            extra.dir = dir
            output.append(extra)
        }
    }

    func role(_ el: El<State>) -> String {
        (el.runtimeExtras["htmlRole"] as? String) ?? el.a11yRawRole ?? AccessibilityRoleSpec.name(of: el.role)
    }

    func acceptsPress(_ el: El<State>) -> Bool {
        el.role != .presentation && (runtime.a11yPressable(el) || el.role == .button ||
            AccessibilityRoleSpec.byName[role(el)]?.controlARIA != nil)
    }

    func hasNestedPress(_ i: Int) -> Bool {
        var stack = Array(edges.children(of: i))
        while let child = stack.popLast() {
            if acceptsPress(nodes[child].el) { return true }
            stack.append(contentsOf: edges.children(of: child))
        }
        return false
    }

    func contentName(_ i: Int) -> String? {
        var stack = [i]
        var words: [String] = []
        while let j = stack.popLast() {
            let n = nodes[j], el = n.el
            guard !el.isSecure, !el.inheritsSecureText, semantic[j]?.isSecure != true,
                  !n.isHidden, !el.isInert, !el.isA11yHidden, el.opacity > 0.01, !runtime.scene.isExiting(n.nodeId),
                  visible?[j] != false, j == i || !acceptsPress(el) else { continue }
            if let label = AccessibilityNameSource.nonblank(el.a11yLabel) { words.append(label) }
            else if !el.hasEditLens, let label = AccessibilityNameSource.nonblank(A11ySpokenText.spokenText(for: el)) {
                words.append(label)
            }
            stack.append(contentsOf: edges.children(of: j).reversed())
        }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    func visit(_ i: Int, _ context: WebMirrorContext) -> WebMirrorContext? {
        let n = nodes[i], el = n.el, node = semantic[i]
        guard !el.isInert, !n.isHidden, !el.isA11yHidden, el.opacity > 0.01, !runtime.scene.isExiting(n.nodeId),
              el.a11yRawRole != "list-marker" else { return nil }
        if visible?[i] == false { return nil }
        let secure = el.isSecure || el.inheritsSecureText || node?.isSecure == true
        if secure && !el.hasEditLens { return nil }

        var next = context
        next.selects = context.selects && webPageTextSelects(el)
        if runtime.a11yModalGateActive, runtime.a11yModalAncestor(n.path), !runtime.a11yModalMemberPaths.contains(n.path),
           node?.isModal != true { return next }
        let page = runtime.isPageMode
        let horizontal = page && el.layout.scrollAxes == [.horizontal]
        let box = rect(i, horizontal ? .zero : context.scroll)
        let hasArea = box[2] > 0 && box[3] > 0
        let testId = el.a11yTestId
        let dir = context.flow == n.flow ? nil : (n.flow == .rtl ? "rtl" : "ltr")
        let role = role(el)
        let spec = AccessibilityRoleSpec.byName[role]
        let live = el.effectiveA11yLiveRegion?.rawValue
        let name = AccessibilityNameSource.nonblank(el.a11yLabel) ?? (el.a11yLabelledBy == nil ? nil : node?.label)
        let help = AccessibilityNameSource.helpName(help: el.a11yHelp, helpWhenTruncated: el.isHelpWhenTruncated)
        let value = secure ? "" : (el.a11yValue ?? "")
        let disabled = node?.isDisabled ?? el.a11yDisabled
        var item = Item(kind: "group", path: n.path, rect: box)
        item.parent = context.parent
        item.dir = dir
        item.busy = el.a11yBusy
        item.testId = testId
        if horizontal {
            item.kind = "scroll_x"
            item.tag = "div"
            next.parent = output.count
            next.flow = n.flow
            let x = runtime.scrollOffsets[n.path]?.x ?? 0
            next.scroll.x += Double(n.flow == .rtl ? (runtime.scrollMaxExtents[n.path]?.x ?? 0) - x : x)
            output.append(item)
            return next
        }

        let attributes = aria(el, node, secure: secure)
        func stamp(_ item: inout Item, _ label: String?, disabled: Bool) {
            item.text = label ?? ""
            item.aria = attributes
            item.disabled = disabled
            item.description = node?.help ?? AccessibilityNameSource.nonblank(el.a11yDescription) ?? ""
        }
        func assignPosition(_ item: inout Item) {
            guard let pos = node?.positionInSet,
                  AccessibilityRoleRules.orderedSetItem(role: el.role,
                    inContainer: n.parentIndex.map { nodes[$0].el.role } ?? .group,
                    containerRawRole: n.parentIndex.flatMap { nodes[$0].el.a11yRawRole }) else { return }
            item.setPosition = (pos + 1, node?.sizeOfSet)
        }

        if el.hasEditLens {
            let combo = !secure && role == "combobox"
            if !context.inControl && hasArea && (combo || automation || runtime.focusedPath != n.path) {
                let label = name ?? help ?? el.placeholder ?? ""
                item.kind = combo && !automation ? "button" : "textbox"
                if automation {
                    item.tag = !combo && attributes.multiline ? "textarea" : "input"
                    item.secure = secure
                }
                item.role = combo ? "combobox" : (!secure && role == "searchbox" ? "searchbox" : "textbox")
                if combo {
                    item.expanded = el.a11yExpanded
                    item.level = el.a11yLevel.map { UInt32(clamping: $0) }
                }
                item.value = secure ? "" : (value.isEmpty ? node?.value ?? "" : value)
                stamp(&item, label, disabled: disabled)
                if !combo || automation || !label.isEmpty || !item.value.isEmpty || testId != nil { output.append(item) }
            }
            return !secure && el.hasLineWidgets ? next : nil
        }

        let text = el.plainText ?? el.richSpans?.map(\.text).joined() ?? el._cold?.positionedTextPayload?.text
        let presentational = role == "none" || role == "presentation"
        let explicitGroup = el.a11yExplicitGroup && attributes.roleDescription != nil
        let custom = !el.resolvedCustomA11yActions.isEmpty
        let keepsGroup = presentational && (node?.isFocusable == true || custom)
        let keepsLive = presentational && (live == "polite" || live == "assertive")
        let labelGroup = (role == "group" && (name != nil || explicitGroup || custom)) || keepsGroup
        let liveGroup = text == nil && ((role == "group" && !runtime.a11yPressable(el) && el.a11yHref == nil && live != nil) || keepsLive)
        let container = text == nil || spec?.containerARIA == nil ? spec?.tag : nil
        let scroller = !page && !el.layout.scrollAxes.isEmpty && (!presentational || keepsGroup || keepsLive)
        if !context.inControl && (container != nil || scroller || labelGroup || liveGroup) {
            item.tag = role == "list" && node?.listStart != nil ? "ol" : container ?? "div"
            item.role = spec?.containerARIA ?? (labelGroup ? "group" : nil)
            item.live = live
            item.level = el.a11yLevel.map { UInt32(clamping: $0) }
            item.expanded = el.a11yExpanded
            item.id = id(i)
            assignPosition(&item)
            let content = keepsGroup ? A11ySpokenText.spokenText(for: el) : nil
            stamp(&item, name ?? content ?? help, disabled: presentational ? disabled : el.a11yDisabled)
            if scroller {
                let offset = runtime.scrollOffsets[n.path] ?? .zero
                let drawn = runtime.presentedScales[n.path] ?? Vec2(1, 1)
                let sx = offset.x * drawn.x, sy = offset.y * drawn.y
                item.scroll = [roundCSS(sx * zoom), roundCSS(sy * zoom)]
                next.scroll += SIMD2(Double(sx), Double(sy))
            }
            next.parent = output.count
            next.flow = n.flow
            output.append(item)
            actions(node, on: item, parent: next.parent, dir: nil)
            return next
        }

        if !presentational, let href = el.a11yHref.flatMap(WebURLSecurity.checkHref) {
            let label = name ?? contentName(i) ?? help
            if hasArea && (label != nil || testId != nil) {
                item.kind = "link"
                item.href = href
                item.id = id(i)
                stamp(&item, label, disabled: el.a11yDisabled)
                output.append(item)
            }
            return nil
        }
        if !context.inControl && el.role == .image, let label = name ?? help {
            item.kind = "image"
            stamp(&item, label, disabled: false)
            output.append(item)
            return nil
        }

        func range() -> [Double]? {
            guard let r = el.effectiveA11yRange, r.min.isFinite, r.max.isFinite, r.value.isFinite else { return nil }
            return [r.min, r.max, r.value]
        }
        if !context.inControl && role == "progressbar" && (name != nil || help != nil || testId != nil) {
            item.kind = "progressbar"
            item.role = role
            item.live = live
            item.range = range()
            item.valueText = value
            stamp(&item, name ?? help, disabled: el.a11yDisabled)
            output.append(item)
            return nil
        }

        let control = spec?.controlARIA
        let isRange = control == "slider" || control == "spinbutton" || control == "scrollbar"
        let selected = el.itemSelected || el.isFocusSelected
        let stateful = control != nil && (el.a11yDisabled || runtime.nodeTakesFocus(el) || el.a11yChecked != nil
            || selected || el.a11yExpanded != nil)
        let delegated = control != nil && !el.a11yDisabled && AccessibilityRoleRules.compositeItem(el.role)
            && runtime.a11yActionAncestor(of: i) != nil
        let pressable = role == "button" || isRange || control == "combobox" || stateful || runtime.a11yPressable(el) || delegated
        if !presentational && hasArea && pressable && !el.isWindowDrag && el.a11yHref == nil && el.a11yActionDelegate == nil {
            let nested = hasNestedPress(i)
            let label = name ?? contentName(i) ?? help
            if (!nested || control != nil) && (label != nil || !value.isEmpty || (control == "scrollbar" && range() != nil) || testId != nil) {
                item.kind = "button"
                item.level = el.a11yLevel.map { UInt32(clamping: $0) }
                item.expanded = el.a11yExpanded
                item.role = control
                if isRange {
                    item.range = range()
                    item.valueText = value
                } else {
                    item.value = value
                }
                if control != nil {
                    if [.option, .tab, .listItem, .treeItem, .row, .gridCell].contains(el.role) { item.selected = selected }
                    assignPosition(&item)
                }
                if let checked = el.a11yChecked ?? (role == "radio" ? (selected ? .trueState : .falseState) : nil) {
                    switch control {
                    case nil, "button": item.pressed = checked.rawValue
                    case "checkbox", "radio", "switch", "menuitem", "menuitemcheckbox", "menuitemradio", "treeitem":
                        item.checked = checked.rawValue
                    case "tab", "option": item.selected = checked == .trueState
                    default: break
                    }
                }
                stamp(&item, label, disabled: el.a11yDisabled)
                output.append(item)
                actions(node, on: item, parent: context.parent, dir: dir)
                next.inControl = true
                return nested ? next : nil
            }
        }

        if !context.inControl {
            if let text, (!presentational || keepsLive), (hasArea || live != nil) {
                item.kind = role == "heading" ? "heading" : "text"
                item.live = live
                item.disabled = disabled
                item.aria = attributes
                if item.kind == "heading" {
                    item.level = UInt32(max(1, min(6, el.a11yLevel ?? 2)))
                    item.id = id(i)
                } else if edges.children(of: i).isEmpty || spec?.defaultLive != nil {
                    item.role = spec?.containerARIA
                }
                if appendText(i, text: text, as: item, selects: next.selects) { return next }
            } else if role == "heading", let label = name ?? help {
                item.kind = "heading"
                item.fontSize = roundCSS(16 * zoom)
                item.level = UInt32(max(1, min(6, el.a11yLevel ?? 2)))
                item.live = live
                item.aria = attributes
                item.id = id(i)
                item.text = label
                output.append(item)
                return next
            }
            if testId != nil {
                item.tag = "div"
                next.parent = output.count
                next.flow = n.flow
                output.append(item)
            }
        }
        return next
    }

    func appendText(_ i: Int, text: String, as base: Item, selects: Bool) -> Bool {
        let n = nodes[i], el = n.el
        let style = el.textStyle
        let inset = runtime.textInsets(n)
        let positioned = el._cold?.positionedTextPayload
        let scale = positioned == nil ? Vec2(1, 1) : runtime.presentedScales[n.path] ?? Vec2(1, 1)
        let projection = AccessibilityTextProjection(text, element: el)
        var item = base
        item.rect = [roundCSS(base.rect[0] + inset.left * scale.x * zoom),
                     roundCSS(base.rect[1] + inset.top * scale.y * zoom),
                     roundCSS(max(0, base.rect[2] - (inset.left + inset.right) * scale.x * zoom)),
                     roundCSS(max(0, base.rect[3] - (inset.top + inset.bottom) * scale.y * zoom))]
        let runs: [WebA11yRun]
        if let positioned {
            let frame = runtime.presentedRectByPath[n.path] ?? n.targetRect
            let tf = PositionedTransform.pageBox(positioned, inset: inset, rect: frame, scale: scale)
            runs = WebA11yPositionedRuns.runs(path: n.path, text: positioned, links: el.textLinks,
                                              scale: [tf.sx * zoom, tf.sy * zoom], projection: projection)
        } else {
            runs = WebA11yPositionedRuns.plainRuns(path: n.path, text: text, links: el.textLinks, projection: projection)
            if let align = el._cold?.textAlignY, align != .start,
               let box = runtime.nodeTextLayouts[n.nodeId]?.box {
                let height = box.shaped.size.y * zoom
                item.rect[1] = roundCSS(item.rect[1] + align.textOffset(in: item.rect[3], text: height))
                item.rect[3] = roundCSS(max(0, min(height, item.rect[3])))
            }
        }
        guard !runs.isEmpty || base.live != nil || base.testId != nil else { return false }

        let selectable = el.isSelectable || (runtime.isPageMode && selects)
        let plain = positioned == nil && item.kind == "text" && item.role == nil && item.live == nil &&
            !item.busy && !item.disabled && item.aria.current == nil && item.aria.roleDescription == nil && item.testId == nil
        var flowOwner: Int?
        if let parent = n.parentIndex, n.key?.hasPrefix("flow-") == true {
            flowOwner = nodes[parent].key == nil ? nodes[parent].parentIndex ?? parent : parent
        }
        let canMerge = plain && (flowOwner != nil || runtime.caretBrowsingHost(of: i) == nil)
        defer {
            previousInline = canMerge ? (i, flowOwner, selectable, output.count) : nil
        }
        if canMerge, let previous = previousInline, previous.count == output.count, previous.owner == flowOwner,
           nodes[previous.index].flow == n.flow, nodes[previous.index].el.textCaseValue == el.textCaseValue,
           output.last?.parent == item.parent {
            if flowOwner != nil {
                let space = runs.first?.text.first.map { !")].,;:".contains($0) } ?? false
                join(base.rect, runs, space: space, flowing: true)
                return true
            }
            let prior = nodes[previous.index]
            if previous.selectable == selectable && prior.parentIndex == n.parentIndex,
               let space = WebDocumentInlineFlow.separator(prior.targetRect, style: prior.el.textStyle,
                                                          before: n.targetRect, style: style, right: prior.targetRect.right) {
                join(item.rect, runs, space: space, flowing: false)
                return true
            }
        }
        if runs.count == 1, runs[0].isPlain, flowOwner == nil { item.text = runs[0].text }
        else { item.runs = runs }
        item.fontSize = roundCSS(style.size * zoom)
        item.selectable = runtime.isPageMode && selectable
        let height = (style.lineHeight ?? 0) > 0 ? style.lineHeight ?? 0 : style.size * 1.25
        let align = style.align == .center ? "center" : style.align == .trailing ? "end" : "start"
        item.font = WebA11yMirrorFont(family: WebA11yMirrorFont.familyName(style.family), weight: style.weight,
                                      lineHeight: roundCSS(height * zoom), tracking: style.letterSpacing * zoom,
                                      italic: style.italic, align: align, textTransform: el.textCaseValue)
        output.append(item)
        return true
    }

    /// Preserve link identity when joining words and line fragments. A flowed
    /// paragraph keeps its runs even if it happens to contain no links.
    func join(_ box: [Float], _ runs: [WebA11yRun], space: Bool, flowing: Bool) {
        var item = output.removeLast()
        let r = item.rect
        let left = min(r[0], box[0]), top = min(r[1], box[1])
        item.rect = [left, top, roundCSS(max(r[0] + r[2], box[0] + box[2]) - left),
                    roundCSS(max(r[1] + r[3], box[1] + box[3]) - top)]
        let needsSpace = space && (item.runs.last?.text ?? item.text).last?.isWhitespace == false
            && runs.first?.text.first?.isWhitespace == false
        if item.runs.isEmpty && runs.allSatisfy(\.isPlain) && !flowing {
            if needsSpace { item.text.append(" ") }
            for run in runs { item.text.append(run.text) }
        } else {
            if item.runs.isEmpty {
                item.runs = [WebA11yRun(text: item.text)]
                item.text = ""
            }
            if needsSpace {
                if item.runs.last?.isPlain == true { item.runs[item.runs.count - 1].text.append(" ") }
                else { item.runs.append(WebA11yRun(text: " ")) }
            }
            for run in runs {
                if (!flowing || runs.count == 1) && run.isPlain && item.runs.last?.isPlain == true {
                    item.runs[item.runs.count - 1].text.append(run.text)
                } else {
                    item.runs.append(run)
                }
            }
        }
        output.append(item)
    }
}
