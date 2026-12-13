import Foundation

public extension El {
    /// Keep a read-only label's selected value stable while the model or a
    /// live source changes. Descendants inherit this policy and can opt out.
    /// Editors, secure labels and secure subtrees never retain snapshots.
    func freezeWhileSelected(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().freezeWhileSelected = enabled
        return copy
    }
}

/// Preserve text data only. The new view's handlers, accessibility roles,
/// layout properties and children continue following the current state.
final class FrozenSelectionText {
    let plain: String?
    let spans: [TextSpan]?
    let style: TextStyle
    let color: Color?
    let links: [TextLink]
    let highlights: [TextHighlight]?
    let decorations: [TextDecoration]
    let textCase: TextCase?
    let positioned: PositionedText?
    let fade: Bool
    let fadeWidth: Float
    let inlineCount: Int
    let lineWidgetCount: Int
    let trailing: Bool
    var extra: [String: Any]
    let liveLayout: LiveTextLayout?
    var source: LiveText?
    var suppressed = false
    private var replacedText = false

    /// A live binding may have changed without a view rebuild. Compare text
    /// at release so style-only changes still allow a second click.
    var releasesNewText: Bool {
        guard let source else { return replacedText }
        return !TextUTF8Key.equalBytes(plain ?? "", source.get())
    }

    private static let extraKeys = [
        EditDisplayTransformKey.cases, EditDisplayTransformKey.concealed,
        EditDisplayTransformKey.replacements, El<Void>.copyBreaksExtraKey,
        El<Void>.copyPrefixExtraKey, El<Void>.uncopiedExtraKey,
        "inlineIcons", "pillChips"
    ]

    init<S>(_ el: borrowing El<S>) {
        plain = el.plainText ?? el.liveText?.get()
        spans = el.richSpans
        style = el.textStyle
        color = el.textColor
        links = el.textLinks
        highlights = el.textHighlights
        decorations = el.textDecorations
        textCase = el.textCaseValue
        positioned = el._cold?.positionedTextPayload
        fade = el.isTruncateFadeEnabled
        fadeWidth = el.truncateFadeEm
        inlineCount = el._cold?.inlineBoxes?.count ?? 0
        lineWidgetCount = el.lineWidgetRuns.count
        trailing = el._cold?.trailingLastLine != nil
        extra = el.runtimeExtras.filter { Self.extraKeys.contains($0.key) }
        liveLayout = el._cold?.liveTextLayout
        source = el.liveText
    }

    func substitute<S>(in el: inout El<S>) -> Bool {
        guard inlineCount == (el._cold?.inlineBoxes?.count ?? 0), lineWidgetCount == el.lineWidgetRuns.count,
              trailing == (el._cold?.trailingLastLine != nil) else { return false }
        source = el.liveText
        if source == nil {
            let before = positioned?.text ?? plain ?? spans?.map(\.text).joined() ?? ""
            replacedText = !TextUTF8Key.equalBytes(before, el.selectableAuthoredText ?? "")
        }
        suppressed = suppressed || replacedText || plain != el.plainText || spans != el.richSpans
            || style != el.textStyle || color != el.textColor || links != el.textLinks
            || highlights != el.textHighlights || decorations != el.textDecorations
            || textCase != el.textCaseValue || positioned != el._cold?.positionedTextPayload
            || fade != el.isTruncateFadeEnabled || fadeWidth != el.truncateFadeEm
            || !extra.isEmpty || Self.extraKeys.contains { el.runtimeExtra($0) != nil }
        el.liveText = nil
        el.plainText = plain
        el.richSpans = spans
        el.textStyle = style
        el.textColor = color
        el.textLinks = links
        el.textHighlights = highlights
        el.ensureCold().textDecorations = decorations
        el.textCaseValue = textCase
        el.ensureCold().positionedTextPayload = positioned
        el.ensureCold().liveTextLayout = liveLayout
        el.isTruncateFadeEnabled = fade
        el.truncateFadeEm = fadeWidth
        for key in Self.extraKeys where extra[key] != nil || el.runtimeExtra(key) != nil {
            el.runtimeExtras[key] = extra[key]
        }
        return true
    }
}

private struct FreezeScope {
    var enabled = false
    var secure = false
    var allowed = true
    var inert = false

    func child<S>(_ el: borrowing El<S>) -> Self {
        FreezeScope(enabled: el._cold?.freezeWhileSelected ?? enabled, secure: secure || el.isSecure,
            allowed: el._cold?.selectionEnabled ?? allowed, inert: inert || el.isInert)
    }

    func permits<S>(_ el: borrowing El<S>) -> Bool {
        enabled && allowed && !secure && !inert && !el.hasEditLens && !el.isSecure && el.isSelectable
    }
}

extension Runtime {
    private func freezeScope(at index: Int) -> FreezeScope {
        var path: [Int] = []
        var j: Int? = index
        while let i = j, flatNodes.indices.contains(i) {
            path.append(i)
            j = flatNodes[i].parentIndex
        }
        var scope = FreezeScope()
        for i in path.reversed() { scope = scope.child(flatNodes[i].el) }
        return scope
    }

    private func frozenText(at path: String) -> FrozenSelectionText? {
        if let exact = frozenSelectionTexts[path] { return exact }
        var only: FrozenSelectionText?
        for (key, value) in frozenSelectionTexts where SelectionMath.sameKeyedPath(key, path) {
            if only != nil { return nil }
            only = value
        }
        return only
    }

    /// Apply before text measurement. The cached authored tree remains
    /// untouched, so unfreezing can restore live bindings and updated content.
    func applyingFrozenSelection(to root: El<State>, path: String? = nil, parent: Int? = nil) -> El<State> {
        let base = parent.map(freezeScope) ?? FreezeScope()
        let rootPath = path ?? root.storageKeyId.map { "/@\($0)" } ?? "/0"
        func visit(_ item: borrowing El<State>, _ path: String, _ inherited: FreezeScope) -> El<State>? {
            let scope = inherited.child(item)
            guard !scope.secure && !scope.inert else { return nil }
            var result: El<State>?
            if scope.permits(item), let frozen = frozenText(at: path) {
                var changed = copy item
                if frozen.substitute(in: &changed) { result = changed }
            }
            var seen: [String: Int] = [:]
            for i in item.children.indices {
                let child = item.children[i]
                let segment = layoutPathSegment(keyId: child.storageKeyId, siblingIndex: i, siblingKeysSeen: &seen).0
                let childPath = child.portalMeta?.path(child.storageKeyId) ?? "\(path)/\(segment)"
                if let displayed = visit(child, childPath, scope) {
                    if result == nil { result = copy item }
                    result!.children[i] = displayed
                }
            }
            return result
        }
        return visit(root, rootPath, base) ?? root
    }

    /// Capture a pressed label immediately, including a caret-sized press
    /// before its first drag. Only retain covered, mounted, opted-in labels
    /// and the endpoints of rows currently pinned off screen.
    func syncFrozenSelection(at now: Double) {
        if !layoutObservers.hasSelectionFreezing && frozenSelectionTexts.isEmpty { return }
        let phase = selectionState.coordinator.phase
        let selected = phase.selection
        let active = selected.map { !$0.hostOwned && (phase.isDragging || selectionState.armedForDrift != nil || $0.far != nil || $0.anchor != $0.focus) } ?? false
        if !active && selectionState.armedForDrift == nil && frozenSelectionTexts.isEmpty { return }
        var next: [String: FrozenSelectionText] = [:]
        var retained: Set<ObjectIdentifier> = []
        func capture(_ i: Int) {
            let n = flatNodes[i]
            guard !n.effectiveInert, freezeScope(at: i).permits(n.el), selectableLive(i) else { return }
            let frozen = frozenText(at: n.path) ?? FrozenSelectionText(n.el)
            guard retained.insert(ObjectIdentifier(frozen)).inserted else { return }
            next[n.path] = frozen
            if n.el.liveText != nil {
                var replacement = n.el
                if frozen.substitute(in: &replacement) { flatNodes[i].el = replacement }
            }
        }
        if let arm = selectionState.armedForDrift, let i = liveNode(arm.start.path) { capture(i) }
        if active, let anchor = selectionHolderEnd() {
            let focus = focusHolderEnd(anchor) ?? anchor
            if let i = anchor.mountedIdx { capture(i) }
            if focus.path != anchor.path {
                if let i = focus.mountedIdx { capture(i) }
                if let group = anchor.groupPath {
                    let a = selectionTreeOrder(of: anchor), f = selectionTreeOrder(of: focus)
                    let lower = min(a, f), upper = max(a, f)
                    for index in flatNodes.indices {
                        let item = flatNodes[index]
                        if index == anchor.mountedIdx || index == focus.mountedIdx || !item.el.isSelectable { continue }
                        if selectionGroupPath(ofMounted: index) != group { continue }
                        let order = selectionTreeOrder(mountedIdx: index)
                        if lower <= order && order <= upper { capture(index) }
                    }
                }
            }
            for end in [anchor, focus] where end.mountedIdx == nil {
                if let value = frozenText(at: end.path), let list = end.listIdx, !freezeScope(at: list).secure {
                    next[end.path] = value
                    retained.insert(ObjectIdentifier(value))
                }
            }
        }
        var released = false
        for (path, value) in frozenSelectionTexts where !retained.contains(ObjectIdentifier(value)) {
            if (value.source != nil || value.suppressed), let i = liveNode(path) {
                // A later press on the new value starts a new click sequence.
                // Preserve real selections on pointer cancellation.
                if selectionState.lastClickPath == path && value.releasesNewText {
                    selectionState.clearClicks()
                }
                selectionState.unfrozenIds.insert(flatNodes[i].nodeId)
                released = true
            }
        }
        frozenSelectionTexts = next
        if released { dirtyCommit(at: now, external: true, why: CommitWhy.relayout, inputChange: false) }
    }
}
