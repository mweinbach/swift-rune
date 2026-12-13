import Foundation

extension Runtime {
    private func resolveNearestOnSpellcheck(
        from startIdx: Int
    ) -> (enabled: Bool, handler: (inout State, Bool, inout Tx) -> Void)? {
        var cur: Int? = startIdx
        while let i = cur, flatNodes.indices.contains(i) {
            let h = flatNodes[i].el.handlers
            if let enabled = h.onSpellcheckEnabled, let fn = h.onSpellcheck {
                return (enabled, fn)
            }
            cur = flatNodes[i].parentIndex
        }
        return nil
    }

    private func resolveNearestOnSpellcheckLanguages(
        from startIdx: Int
    ) -> ((inout State, [String], inout Tx) -> Void)? {
        var cur: Int? = startIdx
        while let i = cur, flatNodes.indices.contains(i) {
            if let fn = flatNodes[i].el.handlers.onSpellcheckLanguages {
                return fn
            }
            cur = flatNodes[i].parentIndex
        }
        return nil
    }

    /// Opens a text field's standard context menu at `windowPos` (`runtime/input/field_menu.rs`).
    @discardableResult
    internal func openFieldMenu(
        node: FlatNode,
        at windowPos: Vec2,
        fromPointer: Bool,
        at now: Double
    ) -> Bool {
        guard !node.effectiveInert, !node.isHidden, !isNodeDisabled(node.index),
              let editLens = node.el.handlers.activeEditLens(in: state) else { return false }
        fillTextNearNode(node.index)
        let focusChanged = focusedPath != node.path
        let previous = editLens.get(state)
        var edit = previous
        let isSecure = isInSecureTextQuerySubtree(node.index) || edit.isSecure
        let readOnly = isNodeReadOnly(node.index)
        if isSecure {
            edit.isSecure = true
            if node.el.isRevealed { edit.isRevealed = true }
        }

        let spellEnabled = (node.el.spellcheck || edit.spellcheckEnabled) && !isSecure && !readOnly && edit.preedit == nil
        let exclusions = node.el.spellExclusions(for: edit)
        let checker = fieldSpelling.checker ?? .shared
        func suggestionsForHit(in value: TextEdit, at offset: Int) -> (range: Range<Int>, word: String, suggestions: [String])? {
            guard spellEnabled, !exclusions.fullyCovers(0..<value.textByteCount) else { return nil }
            let ranges = checker.misspelledUTF8Ranges(in: value.text)
            guard let range = ranges.first(where: {
                $0.lowerBound >= 0 && $0.upperBound <= value.textByteCount &&
                    $0.lowerBound <= offset && offset <= $0.upperBound && !exclusions.overlaps($0)
            }) else { return nil }
            let word = String(decoding: value.text.utf8.dropFirst(range.lowerBound).prefix(range.count), as: UTF8.self)
            return (range, word, checker.suggestions(for: word))
        }
        var hitOffset: Int?
        if fromPointer && edit.preedit == nil {
            let result = inputHit(node: node, windowPos: windowPos, edit: edit, glyph: textMenus && !isSecure)
            let hit = result.hit
            if !isSecure { hitOffset = hit.utf8Offset }
            let offset = hit.utf8Offset
            let sel = edit.selectedUTF8Range
            if !edit.hasSelection || offset < sel.lowerBound || offset > sel.upperBound {
                var hitWordRange: Range<Int>? = nil
                if spellEnabled {
                    hitWordRange = suggestionsForHit(in: edit, at: offset)?.range
                }
                // A tap in blank space can resolve to the end of a word.
                // Select a word only when the painted glyph itself was hit.
                if textMenus, hitWordRange == nil, let glyph = result.glyph, !isSecure {
                    let displayEdit = node.el.withEditDisplayOverrides(edit)
                    let (lo, hi) = inputWordUnit(displayEdit, model: glyph, display: result.display)
                    if lo < hi, hi <= edit.text.utf8.count {
                        let word = String(decoding: edit.text.utf8.dropFirst(lo).prefix(hi - lo), as: UTF8.self)
                        if word.contains(where: { !$0.isWhitespace }) { hitWordRange = lo..<hi }
                    }
                }
                if let range = hitWordRange {
                    edit.setCursor(utf8Offset: range.lowerBound, extendSelection: false)
                    edit.setCursor(utf8Offset: range.upperBound, extendSelection: true)
                } else {
                    edit.setCursor(hit)
                }
                writeEdit(edit, through: editLens, source: node.index)
            }
        }
        if fromPointer {
            if focusChanged {
                setFocus(path: node.path, keyboard: false, at: now)
                focusedLinkIndex = nil
            }
            focusVisible = false
            hoveredHighlightActive = false
        }

        let selectionChanged = previous.anchor != edit.anchor || previous.cursor != edit.cursor
        if selectionChanged {
            notifyInputSelectionChange(node.el, at: now)
            guard node.el.handlers.editIsAvailable?(state) != false else { return true }
        }
        if node.el.fieldMenuDisabled {
            if textMenus && selectionChanged { selectionState.coordinator.touchSelectionRevision &+= 1 }
            if focusChanged || selectionChanged {
                pendingCommitKind = pendingCommitKind.instant()
                dirtyCommit(at: now, why: CommitWhy.input)
                return true
            }
            return false
        }
        let spellToggle = readOnly ? nil : resolveNearestOnSpellcheck(from: node.index)
        let languagesHook = spellToggle == nil ? nil : resolveNearestOnSpellcheckLanguages(from: node.index)

        let spellingHit: (range: Range<Int>, word: String, suggestions: [String])? = spellEnabled
            ? {
                guard let hit = suggestionsForHit(in: edit, at: edit.cursor) else { return nil }
                if edit.hasSelection && edit.selectedUTF8Range != hit.range { return nil }
                return hit
            }()
            : nil

        var menu = PopupMenu()
        if let hit = spellingHit {
            if hit.suggestions.isEmpty {
                menu = menu.item("no-guesses", RuneLabels.shared.label(for: .noGuesses), enabled: false)
            } else {
                for (i, guess) in hit.suggestions.enumerated() {
                    menu = menu.item("suggestion-\(i)", guess)
                }
            }
            menu = menu
                .separator()
                .item("learn-spelling", RuneLabels.shared.label(for: .learnSpelling))
                .separator()
        }

        let canCopy = edit.hasAnySelection && !isSecure
        let canCut = canCopy && !readOnly
        // Query the OS clipboard only after a user chooses Paste.
        let canPaste = !readOnly
        menu = menu
            .item("cut", RuneLabels.shared.label(for: .cut), enabled: canCut, keyEquivalent: "mod+x")
            .item("copy", RuneLabels.shared.label(for: .copy), enabled: canCopy, keyEquivalent: "mod+c")
            .item("paste", RuneLabels.shared.label(for: .paste), enabled: canPaste, keyEquivalent: "mod+v")
        #if !os(macOS)
        menu = menu.item("select-all", RuneLabels.shared.label(for: .selectAll), enabled: !edit.text.isEmpty, keyEquivalent: "mod+a")
        #endif

        var capturedLanguages: [String] = []
        if let toggle = spellToggle {
            menu = menu
                .separator()
                .item("spellcheck", RuneLabels.shared.label(for: .spellcheck), checked: toggle.enabled)
        }
        let availableLanguages = languagesHook == nil ? [] : SpellChecker.shared.availableLanguages()
        if !availableLanguages.isEmpty {
            let current = SpellChecker.shared.languages()
            capturedLanguages = current
            let localeId = RuneLabels.shared.locale
            var named = availableLanguages.map { tag -> (tag: String, title: String) in
                let custom = RuneLabels.shared.named(.language(tag))
                let localized = localeId.flatMap {
                    SpellChecker.shared.languageName(for: tag, in: $0) ?? Locale(identifier: $0).localizedString(forIdentifier: tag)
                }
                return (tag, custom ?? localized ?? SpellChecker.shared.languageName(for: tag))
            }
            #if os(Windows)
            if let localeId {
                var pairs = named.map { ($0.title, $0.tag) }
                SpellChecker.shared.sortNames(&pairs, in: localeId)
                named = pairs.map { (tag: $0.1, title: $0.0) }
            } else {
                named.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            }
            #else
            named.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            #endif
            var sub = PopupMenu()
            for entry in named {
                let isChecked = current.contains { $0.caseInsensitiveCompare(entry.tag) == .orderedSame }
                let onlyChecked = isChecked && current.count == 1
                sub = sub.item(
                    "language-\(entry.tag)",
                    entry.title,
                    enabled: !onlyChecked,
                    checked: isChecked
                )
            }
            menu = menu.submenu(
                RuneLabels.shared.label(for: .spellcheckLanguages),
                sub,
                enabled: spellToggle?.enabled ?? true
            )
        }

        let targetPath = node.path
        let targetWordRange = spellingHit?.range
        let targetWord = spellingHit?.word
        let targetSuggestions = spellingHit?.suggestions ?? []

        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let menuPress = PointerPress(
            window: windowPos,
            local: Vec2(windowPos.x - rect.x, windowPos.y - rect.y),
            elementSize: Vec2(rect.width, rect.height),
            button: .secondary,
            mods: .none,
            clicks: 1
        )
        let fieldCtx = FieldMenuContext(
            point: menuPress,
            hitOffset: hitOffset,
            caret: edit.cursor,
            selection: edit.selectedUTF8Range,
            misspelledWord: targetWordRange
        )

        // Element-level `El.fieldMenu` customization (`86df731b7`).
        if let custom = node.el.handlers.onFieldMenu {
            menu = custom.build(&turnState, fieldCtx, menu)
            if menu.entries.isEmpty {
                // A custom builder can decline the menu after updating the model.
                // Do not dispatch an empty menu to native or application fallbacks.
                dirtyCommit(at: now, why: CommitWhy.input)
                return true
            }
        }

        let custom = node.el.handlers.onFieldMenu
        let request = ErasedPopupRequest(
            menu: menu,
            anchor: .point(windowPos.x, windowPos.y),
            onPick: { [weak self] _, pickedId, tx in
                guard let self, let pickedId, self.menuFieldIsLive(targetPath) else { return }
                if self.focusedPath != targetPath {
                    self.setFocus(path: targetPath, keyboard: false, at: self.currentTime)
                }
                let builtins: Set<String> = ["cut", "copy", "paste", "select-all", "learn-spelling", "spellcheck", "no-guesses"]
                let isBuiltin = builtins.contains(pickedId) || pickedId.hasPrefix("suggestion-") || pickedId.hasPrefix("language-")
                if !isBuiltin {
                    custom?.onPick(&self.turnState, pickedId, fieldCtx, &tx)
                    return
                }
                self.handleFieldMenuPick(
                    targetPath: targetPath, pickedId: pickedId, wordRange: targetWordRange, word: targetWord,
                    suggestions: targetSuggestions, spellToggle: spellToggle, capturedLanguages: capturedLanguages,
                    languagesHook: languagesHook, tx: &tx, at: self.currentTime
                )
            },
            isFieldMenu: true,
            fieldPath: targetPath
        )
        if textMenus { selectionState.coordinator.touchSelectionRevision &+= 1 }
        // Swift also exposes an explicit interceptor on desktops with native
        // popups. Mobile text menus retain their dedicated host presenter.
        if !textMenus, let interceptor = sync2921.fieldMenuInterceptor,
           sync2921.forceFieldMenuFallback || inWindowPopupMenus() || !popupMenuSupported() {
            sync2921.activeFieldMenuIntercept = PendingFieldMenuIntercept(request: request)
            logInputEvent("field-menu:open")
            let presentation = FieldMenuRequest(fieldKey: node.key, fieldPath: targetPath, point: menuPress, menu: menu)
            var tx = makeTx(at: now, button: .secondary, sourcePath: targetPath)
            tx.runtimeActions["fieldMenu.opened"] = true
            tx.instant()
            invokeInputHandler(&tx) { state, tx in interceptor(&state, presentation, &tx) }
            applyTx(tx, at: now)
            return true
        }
        enqueuePopupRequest(request, needsLayout: false)
        pendingCommitKind = pendingCommitKind.instant()
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    /// Reuse the same edit / clipboard route for a native field menu
    /// selection delivered outside the popup request's callback.
    internal func applyBuiltinFieldMenuPick(
        targetPath: String, pickedId: String, wordRange: Range<Int>?, word: String?,
        suggestions: [String], capturedLanguages: [String], tx: inout Tx, at now: Double
    ) {
        guard menuFieldIsLive(targetPath), let index = nodeByPath[targetPath] else { return }
        if focusedPath != targetPath { setFocus(path: targetPath, keyboard: false, at: now) }
        handleFieldMenuPick(
            targetPath: targetPath, pickedId: pickedId, wordRange: wordRange, word: word,
            suggestions: suggestions, spellToggle: resolveNearestOnSpellcheck(from: index),
            capturedLanguages: capturedLanguages, languagesHook: resolveNearestOnSpellcheckLanguages(from: index),
            tx: &tx, at: now
        )
    }

    private func handleFieldMenuPick(
        targetPath: String,
        pickedId: String,
        wordRange: Range<Int>?,
        word: String?,
        suggestions: [String],
        spellToggle: (enabled: Bool, handler: (inout State, Bool, inout Tx) -> Void)?,
        capturedLanguages: [String],
        languagesHook: ((inout State, [String], inout Tx) -> Void)?,
        tx: inout Tx,
        at now: Double
    ) {
        let node = nodeByPath[targetPath].map { flatNodes[$0] }
        if pickedId == "learn-spelling" || pickedId.hasPrefix("suggestion-") {
            // A native menu can outlive the text it was built for. Never
            // learn or overwrite bytes after a password toggle or a stale pick.
            guard let node, let word, let range = wordRange,
                  !isNodeDisabled(node.index), !isNodeReadOnly(node.index),
                  !isInSecureTextQuerySubtree(node.index),
                  let edit = node.el.handlers.activeEditLens(in: state)?.get(state),
                  (node.el.spellcheck || edit.spellcheckEnabled), !edit.isSecure, edit.preedit == nil,
                  range.lowerBound >= 0, range.upperBound <= edit.textByteCount,
                  !node.el.spellExclusions(for: edit).overlaps(range),
                  edit.text.utf8.dropFirst(range.lowerBound).prefix(range.count).elementsEqual(word.utf8)
            else { return }
        }
        switch pickedId {
        case "cut": _ = performEditAction(.cut, at: now)
        case "copy": _ = performEditAction(.copy, at: now)
        case "paste": _ = performEditAction(.paste, at: now)
        case "select-all": _ = performEditAction(.selectAll, at: now)
        case "learn-spelling":
            if let word, !word.isEmpty {
                (fieldSpelling.checker ?? .shared).learnWord(word)
                dirtyCommit(at: now, why: CommitWhy.input)
            }
        case "spellcheck":
            if let spellToggle {
                invokeInputHandler(&tx) { state, tx in spellToggle.handler(&state, !spellToggle.enabled, &tx) }
            }
        default:
            if pickedId.hasPrefix("language-"), let hook = languagesHook {
                let tag = String(pickedId.dropFirst("language-".count))
                var updated = capturedLanguages
                if let idx = updated.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                    if updated.count > 1 { updated.remove(at: idx) }
                } else {
                    updated.append(tag)
                }
                SpellChecker.shared.setLanguages(updated)
                invokeInputHandler(&tx) { state, tx in hook(&state, updated, &tx) }
            } else if pickedId.hasPrefix("suggestion-"),
                      let n = Int(pickedId.dropFirst("suggestion-".count)),
                      n >= 0, n < suggestions.count,
                      let wordRange,
                      let node, !isNodeReadOnly(node.index), !isInSecureTextQuerySubtree(node.index),
                      let editLens = node.el.handlers.activeEditLens(in: state) {
                let prevEdit = editLens.get(state)
                var nextEdit = prevEdit
                nextEdit.replaceUTF8Range(wordRange, with: suggestions[n])
                deliverInputEdit(el: node.el, previousEdit: prevEdit, newEdit: nextEdit, editLens: editLens, at: now)
            }
        }
    }
}
