import Foundation
import RuneMotion

// MARK: - Caret Browsing (`crates/rune/src/runtime/selection/caret_browse/*`)

extension Runtime {
    /// Current keyboard caret-browsing position, if active (`El.caretBrowsing(true)`).
    public var caretBrowsePosition: CaretBrowsePosition? {
        sync2921.caretBrowse
    }

    /// Whether caret browsing is enabled on node `index` or any ancestor.
    internal func isCaretBrowsingEnabled(at index: Int) -> Bool {
        var cur: Int? = index
        while let i = cur, flatNodes.indices.contains(i) {
            if let flag = flatNodes[i].el._cold?.caretBrowsing {
                return flag
            }
            cur = flatNodes[i].parentIndex
        }
        return false
    }

    /// Whether drag text selection is enabled for node `index` (`El.selectionEnabled`).
    internal func isSelectionEnabledInSubtree(at index: Int) -> Bool {
        var cur: Int? = index
        while let i = cur, flatNodes.indices.contains(i) {
            if let flag = flatNodes[i].el._cold?.selectionEnabled {
                return flag
            }
            cur = flatNodes[i].parentIndex
        }
        return true
    }

    /// Extracts plain selectable text for a non-input node (plain, rich, live, or positioned text).
    internal func caretBrowseNodeText(_ node: FlatNode) -> String? {
        let el = node.el
        guard !el.isSecure, el.handlers.editLens == nil else { return nil }
        if let pos = el._cold?.positionedTextPayload, !pos.entries.isEmpty {
            return pos.entries.map(\.text).joined()
        }
        if let plain = el.plainText { return plain }
        if let spans = el.richSpans { return spans.map(\.text).joined() }
        if let live = el.liveText { return live.get() }
        return nil
    }

    /// Places the caret-browsing cursor inside a selectable text node.
    public func setCaretBrowse(path: String, byteOffset: Int, extendSelection: Bool = false) {
        guard let idx = nodeByPath[path], let text = caretBrowseNodeText(flatNodes[idx]) else {
            sync2921.caretBrowse = nil
            return
        }
        let clamped = max(0, min(text.utf8.count, byteOffset))
        if extendSelection, let cur = sync2921.caretBrowse {
            sync2921.caretBrowse = CaretBrowsePosition(
                path: path,
                byteOffset: clamped,
                anchorPath: cur.anchorPath,
                anchorByteOffset: cur.anchorByteOffset,
                preferredX: cur.preferredX
            )
        } else {
            sync2921.caretBrowse = CaretBrowsePosition(path: path, byteOffset: clamped)
        }
        caretBlinkMachine.activity()
    }

    /// Handles keyboard navigation inside mounted `El.caretBrowsing(true)` selectable text (`8c0ed3f30`, `0d6ec149b`).
    @discardableResult
    internal func handleCaretBrowseKey(_ event: KeyEvent, at now: Double) -> Bool {
        // Only runs when no textInput field is focused.
        if let fp = focusedPath, let fIdx = nodeByPath[fp], flatNodes[fIdx].el.handlers.editLens != nil {
            return false
        }
        // Locate target node from active caretBrowse or focused element.
        let activeIdx: Int?
        if let pos = sync2921.caretBrowse, let idx = nodeByPath[pos.path] {
            activeIdx = idx
        } else if let fp = focusedPath, let idx = nodeByPath[fp],
                  flatNodes[idx].el.isSelectable, isCaretBrowsingEnabled(at: idx) {
            activeIdx = idx
        } else {
            return false
        }
        guard let idx = activeIdx, isCaretBrowsingEnabled(at: idx), isSelectionEnabledInSubtree(at: idx) else {
            return false
        }

        let node = flatNodes[idx]
        guard let text = caretBrowseNodeText(node) else { return false }
        let utf8 = Array(text.utf8)
        let current = sync2921.caretBrowse ?? CaretBrowsePosition(path: node.path, byteOffset: 0)
        var offset = max(0, min(utf8.count, current.byteOffset))
        let extend = event.mods.shift

        func stepScalarLeft(_ off: Int) -> Int {
            guard off > 0 else { return 0 }
            var i = off - 1
            while i > 0 && (utf8[i] & 0xC0) == 0x80 { i -= 1 }
            return i
        }
        func stepScalarRight(_ off: Int) -> Int {
            guard off < utf8.count else { return utf8.count }
            var i = off + 1
            while i < utf8.count && (utf8[i] & 0xC0) == 0x80 { i += 1 }
            return i
        }
        func lineStart(_ off: Int) -> Int {
            var i = off
            while i > 0 && utf8[i - 1] != 0x0A { i -= 1 }
            return i
        }
        func lineEnd(_ off: Int) -> Int {
            var i = off
            while i < utf8.count && utf8[i] != 0x0A { i += 1 }
            return i
        }

        // Gather sibling selectable text nodes within the same selection group / caret-browse container.
        let groupSelectable: [Int] = flatNodes.indices.filter { j in
            let n = flatNodes[j]
            return !n.effectiveInert && n.el.isSelectable && isCaretBrowsingEnabled(at: j) && selectableNodeText(n) != nil
        }
        let posInGroup = groupSelectable.firstIndex(of: idx)

        switch event.key {
        case .arrowLeft:
            if offset > 0 {
                offset = stepScalarLeft(offset)
                setCaretBrowse(path: node.path, byteOffset: offset, extendSelection: extend)
            } else if let gPos = posInGroup, gPos > 0 {
                let prevNode = flatNodes[groupSelectable[gPos - 1]]
                let prevLen = selectableNodeText(prevNode)?.utf8.count ?? 0
                setCaretBrowse(path: prevNode.path, byteOffset: prevLen, extendSelection: extend)
            }
        case .arrowRight:
            if offset < utf8.count {
                offset = stepScalarRight(offset)
                setCaretBrowse(path: node.path, byteOffset: offset, extendSelection: extend)
            } else if let gPos = posInGroup, gPos + 1 < groupSelectable.count {
                let nextNode = flatNodes[groupSelectable[gPos + 1]]
                setCaretBrowse(path: nextNode.path, byteOffset: 0, extendSelection: extend)
            }
        case .home:
            if event.mods.cmd || event.mods.ctrl, let first = groupSelectable.first {
                setCaretBrowse(path: flatNodes[first].path, byteOffset: 0, extendSelection: extend)
            } else {
                setCaretBrowse(path: node.path, byteOffset: lineStart(offset), extendSelection: extend)
            }
        case .end:
            if event.mods.cmd || event.mods.ctrl, let last = groupSelectable.last {
                let lastNode = flatNodes[last]
                setCaretBrowse(path: lastNode.path, byteOffset: selectableNodeText(lastNode)?.utf8.count ?? 0, extendSelection: extend)
            } else {
                setCaretBrowse(path: node.path, byteOffset: lineEnd(offset), extendSelection: extend)
            }
        case .arrowUp, .pageUp:
            let ls = lineStart(offset)
            if ls > 0 {
                let col = offset - ls
                let prevEnd = ls - 1
                let prevStart = lineStart(prevEnd)
                var target = min(prevEnd, prevStart + col)
                while target > prevStart && target < utf8.count && (utf8[target] & 0xC0) == 0x80 {
                    target -= 1
                }
                setCaretBrowse(path: node.path, byteOffset: target, extendSelection: extend)
            } else if let gPos = posInGroup, gPos > 0 {
                let prevNode = flatNodes[groupSelectable[gPos - 1]]
                let prevLen = selectableNodeText(prevNode)?.utf8.count ?? 0
                setCaretBrowse(path: prevNode.path, byteOffset: prevLen, extendSelection: extend)
            }
        case .arrowDown, .pageDown:
            let le = lineEnd(offset)
            if le < utf8.count {
                let col = offset - lineStart(offset)
                let nextStart = le + 1
                let nextEnd = lineEnd(nextStart)
                var target = min(nextEnd, nextStart + col)
                while target > nextStart && target < utf8.count && (utf8[target] & 0xC0) == 0x80 {
                    target -= 1
                }
                setCaretBrowse(path: node.path, byteOffset: target, extendSelection: extend)
            } else if let gPos = posInGroup, gPos + 1 < groupSelectable.count {
                let nextNode = flatNodes[groupSelectable[gPos + 1]]
                setCaretBrowse(path: nextNode.path, byteOffset: 0, extendSelection: extend)
            }
        default:
            return false
        }

        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    // MARK: - Image Context Menu (`crates/rune/src/runtime/selection/image_menu.rs`)

    /// Opens the opt-in `El.imageMenu` context menu (Copy Image, Save Image As, Copy Image Address).
    @discardableResult
    internal func openImageMenuIfApplicable(at windowPos: Vec2, at now: Double) -> Bool {
        guard let hit = hitTest(at: windowPos, predicate: { _ in true }) else { return false }
        let hitIdx = hit.node.index
        var cur: Int? = hitIdx
        var menuNodeIdx: Int? = nil
        while let i = cur, flatNodes.indices.contains(i) {
            if flatNodes[i].el._cold?.imageMenu != nil {
                menuNodeIdx = i
                break
            }
            cur = flatNodes[i].parentIndex
        }
        guard let idx = menuNodeIdx else { return false }
        let node = flatNodes[idx]
        guard !node.effectiveInert, !isNodeDisabled(idx), let spec = node.el._cold?.imageMenu else { return false }

        let pixels = spec.pixels ?? node.el.pixelsPayload
        var menu = PopupMenu()
        var hasItems = false
        if pixels != nil {
            menu = menu.item("copy-image", RuneLabels.shared.label(for: .copyImage))
            hasItems = true
        }
        if spec.save != nil {
            menu = menu.item("save-image-as", RuneLabels.shared.label(for: .saveImageAs))
            hasItems = true
        }
        let validAddress: String? = spec.address.flatMap { try? UrlOpener.validate($0) }
        if validAddress != nil {
            menu = menu.item("copy-image-address", RuneLabels.shared.label(for: .copyImageAddress))
            hasItems = true
        }
        guard hasItems else { return false }

        let saveSource = spec.save
        let saveFileName = spec.fileName
        enqueuePopupRequest(ErasedPopupRequest(
            menu: menu,
            anchor: .point(windowPos.x, windowPos.y),
            onPick: { _, pickedId, tx in
                guard let pickedId else { return }
                switch pickedId {
                case "copy-image":
                    if let px = pixels {
                        tx.copyImage(px)
                    }
                case "copy-image-address":
                    if let addr = validAddress {
                        tx.copyText(addr)
                    }
                case "save-image-as":
                    guard let source = saveSource else { break }
                    let opts = FileDialogOptions(fileName: saveFileName)
                    tx.saveFile(opts) { (_: inout State, result: FileDialogResult, _: inout Tx) in
                        guard case .success(let destURL?) = result else { return }
                        switch source {
                        case .bytes(let data):
                            try? data.write(to: destURL, options: .atomic)
                        case .filePath(let srcPath):
                            let resolved = URL(fileURLWithPath: srcPath).resolvingSymlinksInPath()
                            guard let vals = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                                  vals.isRegularFile == true,
                                  let size = vals.fileSize,
                                  size >= 0 && size <= 256 * 1024 * 1024 else { return }
                            if let data = try? Data(contentsOf: resolved) {
                                try? data.write(to: destURL, options: .atomic)
                            }
                        }
                    }
                default:
                    break
                }
            },
            isFieldMenu: false
        ))
        popupNeedsLayout = true
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    // MARK: - Default Link Context Menu (`crates/rune/src/runtime/selection/link_menu.rs`)

    /// Opens the built-in Open Link / Copy Link context menu on secondary click over a real-address link (`30f19d81f`).
    @discardableResult
    internal func openDefaultLinkMenuIfApplicable(
        node: FlatNode,
        href: String,
        at windowPos: Vec2,
        at now: Double
    ) -> Bool {
        if node.el._cold?.linkMenuEnabled == false { return false }
        guard let validated = try? UrlOpener.validate(href) else { return false }
        let menu = PopupMenu()
            .item("open-link", RuneLabels.shared.label(for: .openLink))
            .item("copy-link", RuneLabels.shared.label(for: .copyLink))
        enqueuePopupRequest(ErasedPopupRequest(
            menu: menu,
            anchor: .point(windowPos.x, windowPos.y),
            onPick: { _, pickedId, tx in
                guard let pickedId else { return }
                switch pickedId {
                case "open-link":
                    _ = try? tx.openUrl(validated)
                case "copy-link":
                    tx.copyText(validated)
                default:
                    break
                }
            },
            isFieldMenu: false
        ))
        popupNeedsLayout = true
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    // MARK: - Link Hover Tracking (`El.onLinkHover`) & `Tx.linkRect`

    /// Updates `El.onLinkHover` whenever the pointer moves over or leaves a link inside text.
    internal func updateLinkHover(at windowPos: Vec2, at now: Double) {
        var nextPath: String? = nil
        var nextLinkId: String? = nil
        var nextLinkRect: [Float]? = nil

        if let hit = hitTest(at: windowPos, predicate: { _ in true }) {
            let node = hit.node
            let hitPath = node.path
            if !node.effectiveInert, !node.el.a11yDisabled, !node.el.isSecure,
               let boxes = linkBoxesByPath[hitPath] {
                for box in boxes {
                    let r = MotionRect.fromXYWH(box.visibleUnion.x, box.visibleUnion.y, box.visibleUnion.z, box.visibleUnion.w)
                    if halfOpenContains(r, windowPos) {
                        nextPath = hitPath
                        nextLinkId = box.link.id
                        nextLinkRect = [r.left, r.top, r.width, r.height]
                        break
                    }
                }
            }
        }

        let prevPath = sync2921.hoveredLinkPath
        let prevLinkId = sync2921.hoveredLinkId
        guard prevPath != nextPath || prevLinkId != nextLinkId else { return }

        // Fire leave on previous owner if it changed or left link.
        if let prevPath, prevPath != nextPath, let pIdx = nodeByPath[prevPath],
           let leaveHandler = flatNodes[pIdx].el.handlers.onLinkHover {
            var tx = makeTx(at: now)
            leaveHandler(&state, nil, nil, &tx)
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
        }

        sync2921.hoveredLinkPath = nextPath
        sync2921.hoveredLinkId = nextLinkId
        sync2921.hoveredLinkRect = nextLinkRect

        if let nextPath, let nIdx = nodeByPath[nextPath],
           let enterHandler = flatNodes[nIdx].el.handlers.onLinkHover {
            var tx = makeTx(at: now)
            enterHandler(&state, nextLinkId, nextLinkRect, &tx)
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
        }
    }

    // MARK: - Field Menu Interceptor (`App.onFieldMenu` & `Tx.resolveFieldMenu`)

    /// Installs an app-level field-menu interceptor (`App.onFieldMenu`).
    public func setFieldMenuInterceptor(_ handler: ((inout State, FieldMenuRequest, inout Tx) -> Void)?) {
        sync2921.fieldMenuInterceptor = handler
    }

    /// Resolves an intercepted `App.onFieldMenu` request directly (called by `Tx.resolveFieldMenu`).
    public func resolveFieldMenu(_ picked: String?, at now: Double? = nil) {
        applyFieldMenuResolution(picked, at: now ?? currentTime)
    }

    internal func applyFieldMenuResolution(_ picked: String?, at now: Double) {
        guard let pending = sync2921.activeFieldMenuIntercept else { return }
        sync2921.activeFieldMenuIntercept = nil
        guard let picked else { return }
        dispatchCustomOrBuiltinFieldMenuPick(pending: pending, picked: picked, at: now)
    }

    internal func dispatchCustomOrBuiltinFieldMenuPick(pending: PendingFieldMenuIntercept, picked: String, at now: Double) {
        let builtins: Set<String> = ["cut", "copy", "paste", "select-all", "learn-spelling", "spellcheck"]
        let isBuiltin = builtins.contains(picked) || picked.hasPrefix("suggestion-") || picked.hasPrefix("language-")
        if !isBuiltin, let idx = nodeByPath[pending.targetPath],
           let custom = flatNodes[idx].el.handlers.onFieldMenu {
            var tx = makeTx(at: now)
            custom.onPick(&state, picked, pending.context, &tx)
            applyTx(tx, at: now)
            return
        }
        var tx = makeTx(at: now)
        applyBuiltinFieldMenuPick(
            targetPath: pending.targetPath,
            pickedId: picked,
            wordRange: pending.wordRange,
            word: pending.word,
            suggestions: pending.suggestions,
            capturedLanguages: pending.capturedLanguages,
            tx: &tx,
            at: now
        )
        applyTx(tx, at: now)
    }

    // MARK: - Text Field Option-as-Alt Helper (`El.imeOptionAsAltMode`)

    /// Resolves whether macOS Option acts as Alt for the currently focused element (`OptionAsAlt`).
    internal func effectiveOptionAsAlt(for el: El<State>) -> OptionAsAlt {
        if let mode = el._cold?.optionAsAltMode {
            return mode
        }
        return el.isImeOptionAsAlt ? .both : .none
    }

    /// Whether `el` is a read-only text field (`El.readOnly(true)`).
    internal func isReadOnlyField(_ el: El<State>) -> Bool {
        el.a11yReadOnly
    }
}
