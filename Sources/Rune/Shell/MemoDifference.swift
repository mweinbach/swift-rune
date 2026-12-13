#if DEBUG
import Foundation

/// A single actionable difference. Stop at the first differing property and use
/// authored keys, with stable child indices for the unkeyed parts of the path.
struct MemoDifference {
    let path: String
    let kind: String
    var detail: String?

    static func first<State>(_ a: El<State>, _ b: El<State>, state: State?) -> Self? {
        var stack = [(a, b, "/" + (a.keyId ?? b.keyId ?? "#0"))]
        while let (old, new, path) = stack.popLast() {
            if let difference = local(old, new, state: state, path: path) { return difference }
            guard old.children.count == new.children.count else {
                return Self(path: path, kind: "children", detail: "\(old.children.count) -> \(new.children.count)")
            }
            for i in old.children.indices.reversed() {
                let x = old.children[i], y = new.children[i]
                let name = x.keyId ?? y.keyId ?? "#\(i)"
                stack.append((x, y, path + "/" + name))
            }
        }
        return nil
    }

    private static func bytesEqual(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case let (.some(lhs), .some(rhs)): return lhs.utf8.elementsEqual(rhs.utf8)
        case (nil, nil): return true
        default: return false
        }
    }

    private static func snippet(_ text: String?) -> String {
        guard let text else { return "none" }
        let scalars = text.unicodeScalars
        let end = scalars.index(scalars.startIndex, offsetBy: 48, limitedBy: scalars.endIndex) ?? scalars.endIndex
        return String(reflecting: String(scalars[..<end]) + (end == scalars.endIndex ? "" : "…"))
    }

    private static func local<State>(_ a: El<State>, _ b: El<State>, state: State?, path: String) -> Self? {
        func report(_ kind: String, _ detail: String? = nil) -> Self {
            Self(path: path, kind: kind, detail: detail)
        }
        func textDetail(_ old: String?, _ new: String?) -> String {
            if a.isSecure || b.isSecure { return "[redacted]" }
            return "\(snippet(old)) -> \(snippet(new))"
        }
        guard bytesEqual(a.keyId, b.keyId) else { return report("key", textDetail(a.keyId, b.keyId)) }
        guard a.role == b.role else { return report("role", "\(a.role) -> \(b.role)") }
        guard a.scale == b.scale else { return report("scale") }
        guard a.layout == b.layout else { return report("style") }
        guard a.background == b.background else { return report("fill") }
        guard a.hoverBg == b.hoverBg, a.pressBg == b.pressBg,
              a._cold?.ignoresInvertColors == b._cold?.ignoresInvertColors else { return report("visuals") }
        guard a.corners == b.corners else { return report("radius") }
        if a.opacity != b.opacity && !(a.opacity.isNaN && b.opacity.isNaN) {
            return report("opacity", "\(a.opacity) -> \(b.opacity)")
        }
        guard a.borderColor == b.borderColor, a.borderWidth == b.borderWidth,
              a.shadows == b.shadows, a.shapes == b.shapes else { return report("box paint") }
        guard a.origin == b.origin, a.rotate == b.rotate, a.offset == b.offset, a.blur == b.blur,
              a.backdropBlur == b.backdropBlur, a.zIndex == b.zIndex, a.isolatedLayer == b.isolatedLayer
        else { return report("visuals") }
        guard a.liveText === b.liveText else { return report("live text") }
        if a.liveText == nil && !bytesEqual(a.plainText, b.plainText) {
            return report("text", textDetail(a.plainText, b.plainText))
        }
        guard (a._cold?.isHairline ?? false) == (b._cold?.isHairline ?? false) else { return report("hairline") }
        guard a._cold?.caretStyle == b._cold?.caretStyle else { return report("caret style") }
        guard a.textStyle == b.textStyle else { return report("text style") }
        guard a.textPathSpec == b.textPathSpec else { return report("text path") }
        guard a.textColor == b.textColor else { return report("text color") }
        guard a.richSpans == b.richSpans else { return report("text spans") }
        guard bytesEqual(a.a11yLabel, b.a11yLabel) else { return report("label", textDetail(a.a11yLabel, b.a11yLabel)) }
        guard a._cold?.a11yProxy == b._cold?.a11yProxy else { return report("a11yProxy") }
        guard a.a11yDisabled == b.a11yDisabled else { return report("disabled") }
        guard a.largeContentRef() == b.largeContentRef(),
              a.a11yHelp == b.a11yHelp, a.a11ySelected == b.a11ySelected, a.a11yExpanded == b.a11yExpanded,
              a.a11yChecked == b.a11yChecked, a.a11yLevel == b.a11yLevel, a.a11yDescription == b.a11yDescription,
              a.spellcheck == b.spellcheck,
              (a._cold?.spellcheckSkippedRanges ?? []) == (b._cold?.spellcheckSkippedRanges ?? []),
              a.a11yValue == b.a11yValue, a.a11yReadOnly == b.a11yReadOnly, a.a11yRange == b.a11yRange,
              a.a11yLabelledBy == b.a11yLabelledBy, a.a11yDescribedBy == b.a11yDescribedBy,
              a.a11yActiveDescendant == b.a11yActiveDescendant, a.a11yBusy == b.a11yBusy,
              a.a11yInvalid == b.a11yInvalid, a.a11yShortcutHint == b.a11yShortcutHint,
              a.a11ySorted == b.a11ySorted, a.a11yLive == b.a11yLive else { return report("a11y") }
        guard a.focusable == b.focusable, a.focusOptOut == b.focusOptOut, a.autofocus == b.autofocus,
              a.focusGroup == b.focusGroup, a.isFocusSelected == b.isFocusSelected,
              a.focusReturnKey == b.focusReturnKey, a.isFocusRequested == b.isFocusRequested,
              a.focusWithinKeyboard == b.focusWithinKeyboard, a.isHit == b.isHit, a.isInert == b.isInert
        else { return report("focus") }
        guard a.isSecure == b.isSecure, a.isRevealed == b.isRevealed, a.hasEditLens == b.hasEditLens,
              a.isSingleLineInput == b.isSingleLineInput, a.editAccessWithheld == b.editAccessWithheld,
              a.placeholder == b.placeholder, a.placeholderColor == b.placeholderColor,
              a.placeholderFont == b.placeholderFont else { return report("input") }
        if a.hasEditLens, let state {
            let old = a.handlers.activeEditLens(in: state)?.get(state)
            let new = b.handlers.activeEditLens(in: state)?.get(state)
            if old?.focused != new?.focused { return report("input focus") }
            if !bytesEqual(old?.text, new?.text) { return report("input text", textDetail(old?.text, new?.text)) }
            if old?.cursor != new?.cursor || old?.anchor != new?.anchor { return report("input selection") }
            if old != new { return report("input state") }
        }
        if a.focusActivation != b.focusActivation { return report("focus activation") }
        if a.isLandmarkEntry != b.isLandmarkEntry { return report("landmark entry") }
        guard a.virtualRowsSource?.count == b.virtualRowsSource?.count,
              a.skipsEagerSelection == b.skipsEagerSelection,
              (a.virtualRowLabel == nil) == (b.virtualRowLabel == nil),
              a.virtualGridBreaks == b.virtualGridBreaks,
              a.virtualStickyHeaderRows == b.virtualStickyHeaderRows,
              a.virtualGridSpec == b.virtualGridSpec,
              a._cold?.virtualVisibleInset == b._cold?.virtualVisibleInset,
              a.virtualRowsVersionHash == b.virtualRowsVersionHash else { return report("virtual rows") }
        guard a.liveBindings.count == b.liveBindings.count,
              zip(a.liveBindings, b.liveBindings).allSatisfy({ $0.target == $1.target && $0.source === $1.source })
        else { return report("live binding") }
        guard a.anchor == b.anchor, a.isModal == b.isModal, a.modalClickOutside == b.modalClickOutside,
              a.scrollMarginPts == b.scrollMarginPts, a.scrollAnchorEnabled == b.scrollAnchorEnabled,
              a.excludesScrollAnchor == b.excludesScrollAnchor,
              a.scrollResizeProportionEnabled == b.scrollResizeProportionEnabled,
              a.scrollXWheelEnabled == b.scrollXWheelEnabled,
              a.overscrollX == b.overscrollX, a.overscrollY == b.overscrollY,
              a.wheelScrollsTarget == b.wheelScrollsTarget, a.passesWheelBelow == b.passesWheelBelow,
              a.isUnmirrored == b.isUnmirrored, a.isWidthLeads == b.isWidthLeads,
              a.explicitDir == b.explicitDir else { return report("element properties") }
        if a._cold !== b._cold {
            let x = a._cold ?? ElColdData(), y = b._cold ?? ElColdData()
            guard x.matchesAppDrop(y, identity: false) else { return report("payload drop types") }
            guard x.matchesPaintValues(y), a.childExitTransition == b.childExitTransition else { return report("visuals") }
        }
        guard a.iconPayload?.0 == b.iconPayload?.0, a.iconPayload?.1 == b.iconPayload?.1,
              a.pixelsPayload === b.pixelsPayload else { return report("image") }
        guard a.attachedCursor == b.attachedCursor else { return report("cursor") }
        guard a.suppressesDisabledCursor == b.suppressesDisabledCursor else { return report("noDisabledCursor") }
        if a.hasAuthoredHandlers || b.hasAuthoredHandlers {
            let x = a.handlers, y = b.handlers
            guard x.pointerButtons == y.pointerButtons, x.hoverDelay == y.hoverDelay,
                  x.clickSlop == y.clickSlop, x.longPressDelay == y.longPressDelay,
                  x.nearTopReport?.threshold == y.nearTopReport?.threshold,
                  x.drawnRectSink == y.drawnRectSink,
                  x.farFromBottomReport?.min == y.farFromBottomReport?.min,
                  x.farFromBottomReport?.frameKey == y.farFromBottomReport?.frameKey,
                  x.fieldSubstitutionSource == y.fieldSubstitutionSource,
                  x.fieldInputBudget == y.fieldInputBudget, x.fieldReturnInsertsNewline == y.fieldReturnInsertsNewline,
                  sameHandlerPresence(x, y) else { return report("handlers") }
        }
        return nil
    }

    /// Closures are often rebuilt even for the same input. Compare the presence of
    /// every handler slot, without retaining closures or comparing their addresses.
    private static func sameHandlerPresence<State>(_ a: ElementHandlers<State>, _ b: ElementHandlers<State>) -> Bool {
        for (x, y) in zip(Mirror(reflecting: a).children, Mirror(reflecting: b).children) {
            let lhs = Mirror(reflecting: x.value)
            guard lhs.displayStyle == .optional else { continue }
            if lhs.children.isEmpty != Mirror(reflecting: y.value).children.isEmpty { return false }
        }
        return true
    }
}
#endif
