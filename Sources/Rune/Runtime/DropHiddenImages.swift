import Foundation

/// The same immutable child array may back every flattened sibling, a
/// virtual pin and a memoized subtree. Rewrite each array at most once,
/// retaining the original owner while using its storage identity.
internal struct HiddenImageScrubber<State> {
    private struct Batch {
        let source: [El<State>]
        let replacement: [El<State>]?
    }
    private var batches: [UInt: Batch] = [:]
    private(set) var changed = false
    private(set) var textChanged = false

    mutating func cleaned(_ elements: [El<State>]) -> [El<State>]? {
        guard !elements.isEmpty else { return nil }
        let id = elements.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        if let previous = batches[id], previous.source.count == elements.count {
            return previous.replacement
        }
        var replacement = elements
        var edited = false
        for index in elements.indices {
            if let update = cleaned(elements[index]) {
                replacement[index] = update
                edited = true
            }
        }
        let result = edited ? replacement : nil
        batches[id] = Batch(source: elements, replacement: result)
        return result
    }

    mutating func cleaned(_ element: borrowing El<State>) -> El<State>? {
        var copy = copy element
        var edited = false
        if let cold = element._cold {
            if cold.imagePayload != nil || cold.pixelsPayload != nil || cold.imageMenu != nil {
                let storage = copy.ensureCold()
                storage.imagePayload = nil
                storage.pixelsPayload = nil
                storage.imageMenu = nil
                edited = true
            }
            if cold.pillImageLookup != nil || cold.pillInlineImageLookup != nil {
                let storage = copy.ensureCold()
                storage.pillImageLookup = nil
                storage.pillInlineImageLookup = nil
                textChanged = true
                edited = true
            }
            if let extras = cleaned(cold.runtimeExtras) {
                copy.runtimeExtras = extras
                edited = true
            }
            if var inline = cold.inlineBoxes {
                var replaced = false
                for index in inline.indices {
                    if let child = cleaned(inline[index].child) {
                        inline[index].child = child
                        replaced = true
                    }
                }
                if replaced {
                    copy.ensureCold().inlineBoxes = inline
                    edited = true
                }
            }
            if let owner = cold.memoLayoutChildren, let children = cleaned(owner.children) {
                copy.memoLayoutChildren = MemoLayoutChildren(children)
                edited = true
            }
        }
        if let children = cleaned(element.children) {
            copy.children = children
            edited = true
        }
        guard edited else { return nil }
        changed = true
        return copy
    }

    /// Keep byte ranges, accessible names and selection/copy metadata.
    mutating func cleaned(_ extra: [String: Any]) -> [String: Any]? {
        var replacement = extra
        var edited = false
        if var pills = extra["pillChips"] as? [PillChip], pills.contains(where: {
            $0.pillPixels != nil || $0.bareImage != nil || $0.inlineImage != nil || $0.icon?.image != nil
        }) {
            for i in pills.indices {
                pills[i].bareImage = nil
                pills[i].inlineImage = nil
                pills[i].pillPixels = nil
                pills[i].icon?.image = nil
            }
            replacement["pillChips"] = pills
            edited = true
        }
        if var icons = extra["inlineIcons"] as? [InlineIcon], icons.contains(where: { $0.image != nil || $0.pixels != nil }) {
            for i in icons.indices {
                icons[i].image = nil
                icons[i].pixels = nil
            }
            replacement["inlineIcons"] = icons
            edited = true
        }
        guard edited else { return nil }
        changed = true
        textChanged = true
        return replacement
    }
}

extension Runtime {
    /// A hidden, reusable window retains the input tree for keyboard state
    /// and offscreen selection. Pixel handles and image-only lookup closures
    /// come back from the next view build.
    internal func scrubHiddenImages() -> (changed: Bool, textChanged: Bool) {
        var scrubber = HiddenImageScrubber<State>()
        for index in flatNodes.indices {
            flatNodes[index].element.scrubImages(&scrubber)
        }
        for key in Array(virtualInputs.keys) {
            if let entry = virtualInputs[key], let clean = scrubber.cleaned(entry.el) {
                virtualInputs[key]?.el = clean
            }
        }
        for path in Array(virtualSelectionSources.keys) {
            guard let source = virtualSelectionSources[path] else { continue }
            if let clean = scrubber.cleaned(source.storedChildren) {
                virtualSelectionSources[path]?.storedChildren = clean
            }
            for (key, row) in source.pinnedRows.rows {
                if let clean = scrubber.cleaned(row) { source.pinnedRows.rows[key] = clean }
            }
        }
        for selection in frozenSelectionTexts.values {
            if let clean = scrubber.cleaned(selection.extra) { selection.extra = clean }
        }
        memo.visitStoredElements(as: State.self) { element in _ = scrubber.cleaned(element) }
        return (scrubber.changed, scrubber.textChanged)
    }
}
