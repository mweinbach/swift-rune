import RuneMotion

extension Runtime {
    /// The app's normal popup queue remains ordered while a mobile platform
    /// presents and manages its own selection menus.
    public func frontIsTextMenu() -> Bool {
        textMenus && popupQueue.front?.isTextMenu == true
    }

    public func takeTextMenuShow() -> PopupShow? {
        guard frontIsTextMenu(), case .success(let show) = takePopup() else { return nil }
        return show
    }

    public func takeTextMenu() -> PopupMenu? { takeTextMenuShow()?.menu }

    @discardableResult
    public func resolveTextMenu(_ picked: String?) -> Bool {
        guard frontIsTextMenu() else { return false }
        do {
            try resolvePopup(picked)
            return true
        } catch { return false }
    }

    public func cancelNonTextPopups() {
        guard textMenus else { cancelPopups(); return }
        clearPopupFallback()
        for _ in 0..<64 {
            if frontIsTextMenu() || popupQueue.isEmpty { return }
            do { try resolvePopup(nil) } catch { return }
        }
    }

    func enqueueSelectionCopyMenu(_ content: (text: String, html: String?)?, at point: Vec2) {
        let menu = PopupMenu().item("copy", RuneLabels.shared.label(for: .copy),
                                    enabled: content != nil, keyEquivalent: "mod+c")
        enqueuePopupRequest(ErasedPopupRequest(menu: menu, anchor: .point(point.x, point.y),
            onPick: { _, picked, tx in
                if picked == "copy", let content {
                    tx.copyRich(ClipboardContent(content.text, html: content.html))
                }
            }, isTextMenu: true), needsLayout: false)
    }

    /// Rebuild a menu from the current selection, such as after a handle
    /// drag. Do not retain the text captured for a previous native menu.
    @discardableResult
    public func openSelectionTextMenu() -> Bool { openSelectionTextMenu(at: .zero) }

    /// Drop only the front text menu, queued or open. A moving selection
    /// invalidates the captured copy payload without answering an app menu.
    @discardableResult
    func dismissFrontTextMenu() -> Bool {
        guard popupQueue.front?.isTextMenu == true else { return false }
        switch popupQueue {
        case .closed: return false
        case .queued(var list):
            list.removeFirst()
            popupQueue = list.isEmpty ? .closed : .queued(list)
        case .showing(_, let rest):
            popupQueue = rest.isEmpty ? .closed : .queued(rest)
        }
        clearPopupFallback()
        return true
    }

    /// Queue the current selection menu at a view-space anchor, for
    /// instance the released end of a web selection handle.
    @discardableResult
    public func openSelectionTextMenu(at anchor: Vec2) -> Bool {
        if frontIsTextMenu() { _ = resolveTextMenu(nil) }
        else { dismissFrontTextMenu() }
        if let i = focusedInputNodeIndex(), !selectionSubtreeExiting(i), !isNodeDisabled(i),
           let lens = flatNodes[i].el.handlers.activeEditLens(in: state), lens.get(state).preedit == nil {
            let node = flatNodes[i]
            guard !node.el.fieldMenuDisabled else { return false }
            return openFieldMenu(node: node, at: anchor, fromPointer: false, at: currentTime)
        }
        guard let content = copySelectionContent() else { return false }
        enqueueSelectionCopyMenu(content, at: anchor)
        return true
    }
}
