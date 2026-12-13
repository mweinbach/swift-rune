/// A key path can start at any keyed ancestor. The chain is stored from the
/// target outwards, skipping structural children without authored keys.
func matchesWithin(_ keys: [String], selector: String) -> Bool {
    guard !selector.isEmpty else { return false }
    for index in keys.indices {
        if matchesAuthoredKey(keys[index], selector) { return true }
        guard selector.utf8.contains(0x2f) else { continue }
        // Match whole authored keys. "row/0" is a single possible
        // key even though '/' also separates keys in a selector.
        var remaining = selector.utf8[...]
        for key in keys[index...] {
            let bytes = key.utf8
            guard remaining.count >= bytes.count,
                  remaining.suffix(bytes.count).elementsEqual(bytes) else { break }
            remaining = remaining.dropLast(bytes.count)
            if remaining.isEmpty { return true }
            guard remaining.last == 0x2f else { break }
            remaining = remaining.dropLast()
        }
    }
    return false
}

extension Runtime {
    /// Set all focus reads from one destination. During a focus transition
    /// the previous field may still be finishing its composition.
    func captureFocus(in tx: inout Tx, path: String?, linkIndex: Int? = nil) {
        tx.textFocusedValue = isEditableTextField(at: path)
        tx.focusedPathValue = path
        tx.focusedElementKey = nil
        tx.focusPathChain.removeAll(keepingCapacity: true)
        guard let path else { return }
        if let index = currentNodeIndex(path) {
            if let link = linkIndex ?? (path == focusedPath ? focusedLinkIndex : nil),
               flatNodes[index].el.textLinks.indices.contains(link) {
                let id = flatNodes[index].el.textLinks[link].id
                tx.focusPathChain.append(id)
                tx.focusedElementKey = id
            } else {
                tx.focusedElementKey = flatNodes[index].key
            }
            appendFocusKeys(from: index, to: &tx.focusPathChain)
        } else if let entry = virtualInputs[path] {
            tx.focusedElementKey = entry.key
            tx.focusPathChain = entry.rowFocusKeys
            if let list = currentNodeIndex(entry.listPath) {
                appendFocusKeys(from: list, to: &tx.focusPathChain)
            }
        } else if path == focusedPath {
            tx.focusedElementKey = focusedKey
        }
        if tx.focusedElementKey == nil, let part = path.utf8.split(separator: 0x2f).last {
            // Unkeyed Swift layout paths store a decimal sibling index.
            let segment = String(decoding: part, as: UTF8.self)
            tx.focusedElementKey = segment.hasPrefix("#") ? segment : "#" + segment
        }
    }

    private func appendFocusKeys(from index: Int, to keys: inout [String]) {
        var node: Int? = index
        var visits = 0
        while let i = node, flatNodes.indices.contains(i), visits < flatNodes.count {
            if let key = flatNodes[i].key { keys.append(key) }
            node = flatNodes[i].ancestorIndex
            visits += 1
        }
    }

    /// Keyboard focus inside a hover group affects its motion targets now.
    /// A tree with no such targets needs no pointer hit test for a focus move.
    func refreshFocusInteraction(at now: Double) {
        guard layoutObservers.hasKeyboardHoverGroup || !layoutObservers.groupMotions.isEmpty ||
              !layoutObservers.interactionScales.isEmpty else { return }
        _ = refreshHoverAndSyncTracks(at: cxSettings.scaledTime(at: now), wallNow: now,
                                      cut: false, dispatchPolicy: .never)
    }

    /// An offscreen editor stores the relative row path only. Re-attach the
    /// current list's read-only, privacy and input flags on each commit.
    func inheritVirtualInputFlags() {
        guard !virtualInputs.isEmpty else { return }
        for (path, value) in virtualInputs {
            guard let list = currentNodeIndex(value.listPath) else { continue }
            if flatNodes[list].effectiveInert || flatNodes[list].isHidden || isNodeDisabled(list) {
                virtualInputs[path]?.el.a11yDisabled = true
            }
            if isNodeReadOnly(list) { virtualInputs[path]?.el.a11yReadOnly = true }
            if isInSecureTextQuerySubtree(list) { virtualInputs[path]?.secureAncestor = true }
        }
    }
}
