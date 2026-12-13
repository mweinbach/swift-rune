import Foundation
import RuneMotion

// MARK: - Caret Browsing (`crates/rune/src/runtime/selection/caret_browse/*`)

extension Runtime {
    /// Whether drag text selection is enabled for node `index` (`El.selectionEnabled`).
    internal func isSelectionEnabledInSubtree(at index: Int) -> Bool {
        var cur: Int? = index
        while let i = cur, flatNodes.indices.contains(i) {
            if let flag = flatNodes[i].el._cold?.selectionEnabled {
                return flag
            }
            cur = flatNodes[i].ancestorIndex
        }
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
            cur = flatNodes[i].ancestorIndex
        }
        guard let idx = menuNodeIdx else { return false }
        return openImageMenu(on: idx, at: windowPos, at: now)
    }

    private func imageMenuLink(_ index: Int) -> (url: String, press: ((inout State, inout Tx) -> Void)?)? {
        var candidate: Int? = index
        var remaining = flatNodes.count
        while let i = candidate, flatNodes.indices.contains(i), remaining > 0,
              hoverAllowed(i), !subtreeExiting(i) {
            let host = flatNodes[i]
            if !isNodeDisabled(i), let href = host.el.a11yHref,
               let url = try? UrlOpener.validate(href) {
                return (url, host.el.handlers.onClick)
            }
            candidate = host.ancestorIndex
            remaining -= 1
        }
        return nil
    }

    /// Semantic clients address a node directly, including behind an overlapping sibling.
    internal func openImageMenu(on idx: Int, at windowPos: Vec2, at now: Double) -> Bool {
        guard flatNodes.indices.contains(idx) else { return false }
        let node = flatNodes[idx]
        guard hoverAllowed(idx), !subtreeExiting(idx), !isNodeDisabled(idx),
              node.el.handlers.onSecondaryClick == nil,
              let spec = node.el._cold?.imageMenu else { return false }

        let pixels = spec.pixels ?? node.el.pixelsPayload
        let link = imageMenuLink(idx)
        let selectable = node.el.isSelectable && isSelectionEnabledInSubtree(at: idx)
            && selectableNodeText(node)?.isEmpty == false
        let content = selectable ? copySelectionContent() : nil
        var menu = PopupMenu()
        if let link {
            if link.press != nil {
                menu = menu.item("open-link", RuneLabels.shared.label(for: .openLink))
            }
            menu = menu.item("copy-link", RuneLabels.shared.label(for: .copyLink)).separator()
        }
        var hasItems = false
        let imageState = pixels?.imageState
        let ready = imageState?.error == nil && imageState?.isReady != false
        #if !os(WASI)
        if spec.save != nil {
            menu = menu.item("save-image-as", RuneLabels.shared.label(for: .saveImageAs), enabled: ready)
            hasItems = true
        }
        #endif
        if let pixels {
            let size = pixels.size
            let count = UInt64(size.width) * UInt64(size.height)
            menu = menu.item("copy-image", RuneLabels.shared.label(for: .copyImage),
                             enabled: ready && count > 0 && count <= ClipboardImage.maxImagePixels)
            hasItems = true
        }
        let validAddress: String? = spec.address.flatMap { try? UrlOpener.validate($0) }
        if validAddress != nil {
            menu = menu.item("copy-image-address", RuneLabels.shared.label(for: .copyImageAddress))
            hasItems = true
        }
        guard hasItems else { return false }
        if selectable {
            menu = menu.separator().item("copy", RuneLabels.shared.label(for: .copy),
                                         enabled: content != nil, keyEquivalent: "mod+c")
        }

        let saveSource = spec.save
        let saveFileName = spec.fileName
        enqueuePopupRequest(ErasedPopupRequest(
            menu: menu,
            anchor: .point(windowPos.x, windowPos.y),
            onPick: { app, pickedId, tx in
                guard let pickedId else { return }
                switch pickedId {
                case "open-link":
                    guard let press = link?.press, var current = app as? State else { return }
                    press(&current, &tx)
                    app = current
                case "copy-link":
                    if let link { tx.copyText(link.url) }
                case "copy":
                    if let content {
                        if let html = content.html { tx.copyHTML(content.text, html: html) }
                        else { tx.copyText(content.text) }
                    }
                case "copy-image":
                    if let px = pixels {
                        tx.copyImageThenErased(px) { _, result, tx in
                            if case let .failure(error) = result, error != .superseded {
                                tx.announce("Couldn't copy image: \(error)", .assertive)
                            }
                        }
                    }
                case "copy-image-address":
                    if let addr = validAddress {
                        tx.copyText(addr)
                    }
                case "save-image-as":
                    guard let source = saveSource else { break }
                    let opts = ImageSaveName.options(source, name: saveFileName, address: validAddress)
                    tx.saveFile(opts) { (_: inout State, result: FileDialogResult, tx: inout Tx) in
                        if case let .failure(error) = result {
                            tx.announce("Couldn't save image: \(error)", .assertive)
                            return
                        }
                        guard case .success(let destURL?) = result else { return }
                        switch source {
                        case .bytes(let data):
                            try? data.write(to: destURL, options: .runeFileWrite)
                        case .filePath(let srcPath):
                            let resolved = URL(fileURLWithPath: srcPath).resolvingSymlinksInPath()
                            guard let vals = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                                  vals.isRegularFile == true,
                                  let size = vals.fileSize,
                                  size >= 0 && size <= 256 * 1024 * 1024 else { return }
                            if let data = try? Data(contentsOf: resolved) {
                                try? data.write(to: destURL, options: .runeFileWrite)
                            }
                        }
                    }
                default:
                    break
                }
            },
            isFieldMenu: false
        ), needsLayout: false)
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
        ), needsLayout: false)
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    // MARK: - Field Menu Interceptor (`App.onFieldMenu` & `Tx.resolveFieldMenu`)

    /// Installs a direct field-menu interceptor, including on hosts with a
    /// native desktop menu presenter. App.onFieldMenu uses the host preference.
    public func setFieldMenuInterceptor(_ handler: ((inout State, FieldMenuRequest, inout Tx) -> Void)?) {
        sync2921.forceFieldMenuFallback = handler != nil
        sync2921.fieldMenuInterceptor = handler
    }

    func setConfiguredFieldMenu(_ handler: ((inout State, FieldMenuRequest, inout Tx) -> Void)?) {
        sync2921.forceFieldMenuFallback = false
        sync2921.fieldMenuInterceptor = handler
    }

    /// Resolves an intercepted `App.onFieldMenu` request directly (called by `Tx.resolveFieldMenu`).
    public func resolveFieldMenu(_ picked: String?, at now: Double? = nil) {
        applyFieldMenuResolution(picked, at: now ?? currentTime)
    }

    internal func applyFieldMenuResolution(_ picked: String?, at now: Double, token: UInt64? = nil) {
        guard let pending = sync2921.activeFieldMenuIntercept,
              token == nil || pending.token == token else { return }
        guard let picked else {
            sync2921.activeFieldMenuIntercept = nil
            logInputEvent("field-menu:cancel")
            return
        }
        guard pending.request.menu.findItem(id: picked)?.enabled == true else { return }
        // A modal menu often asks to close and pick in a single action.
        // Wait for that closing commit to expose the field beneath it.
        if activeModalPath != nil, let path = pending.request.fieldPath, !menuFieldIsLive(path) {
            sync2921.activeFieldMenuIntercept?.deferred = picked
            dirtyCommit(at: now, why: CommitWhy.input)
            return
        }
        sync2921.activeFieldMenuIntercept = nil
        enterWindowTurn()
        defer { leaveWindowTurn() }
        currentTime = now
        logInputEvent("field-menu:pick:" + picked)
        var tx = makeTx(at: now, sourcePath: pending.request.fieldPath)
        var value: Any = state
        pending.request.onPick(&value, picked, &tx)
        applyTx(tx, at: now)
    }

    func menuFieldIsLive(_ path: String) -> Bool {
        guard let i = currentNodeIndex(path), !flatNodes[i].isHidden, !flatNodes[i].effectiveInert,
              !subtreeExiting(i), !isNodeDisabled(i), a11yModalMember(path) != false else { return false }
        return flatNodes[i].el.handlers.activeEditLens(in: state) != nil
    }

    /// An unsuccessful modal close leaves its menu pending. It never
    /// replays a stale answer after another menu replaces this one.
    func finishDeferredFieldMenu(at now: Double) -> Bool {
        guard let pending = sync2921.activeFieldMenuIntercept, let id = pending.deferred else { return false }
        sync2921.activeFieldMenuIntercept?.deferred = nil
        guard let path = pending.request.fieldPath, menuFieldIsLive(path) else { return false }
        applyFieldMenuResolution(id, at: now, token: pending.token)
        return true
    }

    // MARK: - Text Field Option-as-Alt Helper (`El.imeOptionAsAltMode`)

    /// Resolves whether macOS Option acts as Alt for the currently focused element (`OptionAsAlt`).
    internal func effectiveOptionAsAlt(for el: El<State>) -> OptionAsAlt {
        el._cold?.optionAsAltMode ?? .none
    }

    /// Whether `el` is a read-only text field (`El.readOnly(true)`).
    internal func isReadOnlyField(_ el: El<State>) -> Bool {
        el.a11yReadOnly
    }
}
