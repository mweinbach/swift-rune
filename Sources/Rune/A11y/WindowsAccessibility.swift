#if os(Windows)
import CRuneWin32
import Foundation

/// UI Automation reads copies of the semantic tree. Only the window thread acts on the runtime.
internal final class WindowsAccessibilityHost {
    private var host: OpaquePointer?
    private var identifiers: [AccessibilityIdentity: Int32] = [:]
    private var targets: [Int32: String] = [:]
    private var nextID: Int32 = 1
    private var requested: UInt64 = 0
    private var idle = WindowsReaderProbe.inactive
    private var rootEvents = WindowsRootEvents()
    private var lastFingerprint: AccessibilityFrameStamp?
    private let publishOnDemand: (WindowsAccessibilityHost) -> Void

    init(window: UnsafeMutableRawPointer?, publishOnDemand: @escaping (WindowsAccessibilityHost) -> Void) {
        self.publishOnDemand = publishOnDemand
        host = rune_uia_attach(window)
        rune_uia_on_demand(host, Unmanaged.passUnretained(self).toOpaque()) { context in
            // A modal call can pump WM_GETOBJECT before a runtime mutation has finished.
            // In that case the window thread will publish after the outer callback returns.
            guard let context, rune_win_runtime_idle() != 0 else { return }
            let bridge = Unmanaged<WindowsAccessibilityHost>.fromOpaque(context).takeUnretainedValue()
            bridge.publishOnDemand(bridge)
        }
    }

    convenience init<State>(window: UnsafeMutableRawPointer?, runtime: Runtime<State>) {
        self.init(window: window) { [weak runtime] bridge in
            if let runtime { bridge.update(runtime) }
        }
    }

    func close() {
        rune_uia_detach(host)
        host = nil
        identifiers.removeAll()
        targets.removeAll()
        lastFingerprint = nil
    }

    deinit {
        rune_uia_detach(host)
    }

    @discardableResult
    func drainActions<State>(_ runtime: Runtime<State>, at time: Double) -> Bool {
        guard let host, rune_uia_active(host) != 0, !runtime.accessibilityActivity.viewChanged else { return false }
        var id: Int32 = 0, kind: Int32 = 0, number: Double = 0
        var text: UnsafeMutablePointer<CChar>?
        var handled = false
        while true {
            var scroll = RuneUiaScrollRequest()
            if rune_uia_pop_scroll(host, &scroll) != 0 {
                runtime.accessibilityActivity.nativeWake = true
                guard let target = targets[scroll.id] else { continue }
                if scroll.set_x != 0 || scroll.set_y != 0 {
                    let offsets = AccessibilityViewportOffsets(x: scroll.set_x != 0 ? scroll.x : nil,
                                                               y: scroll.set_y != 0 ? scroll.y : nil)
                    if runtime.performAccessibilityOffset(target, offsets: offsets, at: time) { handled = true }
                } else if runtime.performAccessibilitySteps(target, x: Int(scroll.x_steps),
                                                            y: Int(scroll.y_steps), at: time) {
                    handled = true
                }
                continue
            }
            var start: Int32 = 0, end: Int32 = 0, length: Int32 = 0
            if rune_uia_pop_text_selection(host, &id, &start, &end, &text, &length) != 0 {
                runtime.accessibilityActivity.nativeWake = true
                defer { rune_uia_free_text(text) }
                guard let target = targets[id], let text, let index = runtime.a11yTargetIndex(target),
                      let lens = runtime.flatNodes[index].el.handlers.editLens else { continue }
                let el = runtime.flatNodes[index].el
                let editor = el.withEditDisplayOverrides(lens.get(runtime.state))
                guard !el.isSecure, !editor.isSecure, length >= 0 else { continue }
                let expected = UnsafeRawBufferPointer(start: text, count: Int(length))
                let visible = editor.a11yExposedText
                guard visible.utf8.elementsEqual(expected) else { continue }
                let anchor = ImeUTF16Bridge.utf8Offset(in: visible, fromUTF16Offset: Int(start))
                let focus = ImeUTF16Bridge.utf8Offset(in: visible, fromUTF16Offset: Int(end))
                if runtime.accessibilitySelectText(target, anchor: anchor, focus: focus, at: time) { handled = true }
                continue
            }
            guard rune_uia_pop(host, &id, &kind, &text, &number) != 0 else { break }
            runtime.accessibilityActivity.nativeWake = true
            defer { rune_uia_free_text(text) }
            guard let target = targets[id] else { continue }
            let action: AccessibilityAction
            let value: AccessibilityActionValue?
            switch kind {
            case Int32(RUNE_UIA_PRESS.rawValue): action = .press; value = nil
            case Int32(RUNE_UIA_SHOW_CONTEXT_MENU.rawValue): action = .showContextMenu; value = nil
            case Int32(RUNE_UIA_FOCUS.rawValue): action = .focus; value = nil
            case Int32(RUNE_UIA_SCROLL_INTO_VIEW.rawValue): action = .scrollIntoView; value = nil
            case Int32(RUNE_UIA_SET_TEXT.rawValue):
                guard let text else { continue }
                action = .setValue; value = .text(String(cString: text))
            case Int32(RUNE_UIA_SET_NUMBER.rawValue): action = .setValue; value = .number(number)
            case Int32(RUNE_UIA_EXPAND.rawValue): action = .expand; value = nil
            case Int32(RUNE_UIA_COLLAPSE.rawValue): action = .collapse; value = nil
            case Int32(RUNE_UIA_SELECT.rawValue):
                guard let index = runtime.a11yTargetIndex(target) else { continue }
                let item = runtime.flatNodes[index].el
                guard item.currentAccessibilitySelection != (number != 0) else { continue }
                action = .press; value = nil
            default: continue
            }
            if runtime.accessibilityAction(target, action, value: value, at: time) { handled = true }
        }
        return handled
    }

    var demandChanged: Bool {
        guard let host else { return false }
        return requested != rune_uia_request_generation(host)
    }

    func update<State>(_ runtime: Runtime<State>) {
        // The HWND answers discovery synchronously at rest. An active reader continues to
        // receive fresh geometry on scroll and animation frames between authored commits.
        guard let host else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let generation = rune_uia_request_generation(host)
        if requested != generation {
            requested = generation
            idle.requested(at: now)
        }
        if idle.isDue(at: now) {
            _ = rune_uia_try_deactivate_idle(host, generation)
            // The system can synchronously reacquire a provider while
            // disconnecting its predecessor. Preserve that newer request.
            requested = rune_uia_request_generation(host)
            if generation == requested {
                idle.probed(at: now, remainsActive: rune_uia_active(host) != 0)
            } else {
                idle.requested(at: now)
            }
        }
        let active = rune_uia_active(host) != 0
        runtime.setAccessibilityActive(active)
        defer {
            let due = rootEvents.deadline.map { min($0, idle.deadline ?? .infinity) } ?? idle.deadline
            runtime.accessibilityActivity.scheduleReaderIdle(due, hostTime: now, runtimeTime: runtime.currentTime)
        }
        guard active else {
            rootEvents = WindowsRootEvents()
            runtime.announcementConsumerActive = false
            identifiers.removeAll(keepingCapacity: true)
            targets.removeAll(keepingCapacity: true)
            lastFingerprint = nil
            return
        }
        var dispatch: (projection: UInt64, started: UInt64)?
        // Flush latched root events even when the semantic fingerprint is
        // unchanged or publication is throttled. Native UIA updates still
        // reach the new tree immediately.
        defer {
            let changes = rune_uia_commit_changes(host)
            let reorder = UInt32(RUNE_UIA_ROOT_REORDER.rawValue)
            let moved = UInt32(RUNE_UIA_ROOT_MOVED.rawValue)
            let send = rootEvents.consume(structure: changes & reorder != 0, moved: changes & moved != 0,
                                          moving: runtime.accessibilityMotionActive, at: now)
            if send.reorder || send.moved {
                rune_uia_notify_root_changes(host, (send.reorder ? reorder : 0) | (send.moved ? moved : 0))
            }
            // UIA can synchronously run clients during commit. End the
            // measurement after both the targeted and root notifications.
            if let dispatch {
                runtime.finishAccessibilityDispatch(projectingSince: dispatch.projection, started: dispatch.started)
            }
        }
        guard runtime.commitCount != 0, runtime.shouldSyncDesktopAccessibility() else { return }
        let projection = RuneExecutionContext.uptimeNanoseconds
        let announcement = runtime.nextNativeAnnouncement()
        let fingerprint = runtime.accessibilityFrameStamp(title: runtime.windowTitle, announcement: announcement)
        if let fingerprint, fingerprint == lastFingerprint {
            runtime.finishNativeAnnouncement()
            return
        }
        var tree = runtime.nativeAccessibilitySnapshot()
        tree.children.append(AccessibilityTreeState.announcerNode(announcement, holdWords: false))
        let scale = Double(runtime.pixelScale)
        let viewport = MotionRect.fromXYWH(0, 0, runtime.viewport.x, runtime.viewport.y)
        var updatedIDs: [AccessibilityIdentity: Int32] = [:]
        updatedIDs.reserveCapacity(min(identifiers.count, runtime.flatNodes.count))
        var updatedTargets: [Int32: String] = [:]
        updatedTargets.reserveCapacity(min(targets.count, runtime.flatNodes.count))
        dispatch = (projection, RuneExecutionContext.uptimeNanoseconds)
        rune_uia_begin(host, runtime.windowTitle ?? "")

        func oneBased(_ index: Int?) -> Int32 {
            guard let index, index >= 0 else { return 0 }
            return min(Int32(clamping: index), Int32.max - 1) + 1
        }

        func publish(_ node: AccessibilityNode, id: AccessibilityIdentity, under parent: Int32, clippedTo clip: MotionRect) {
            let number: Int32
            if let existing = identifiers[id] {
                number = existing
            } else {
                guard nextID < Int32.max else { return }
                number = nextID
                nextID += 1
            }
            updatedIDs[id] = number
            updatedTargets[number] = node.runtimePath ?? node.id
            let rect = MotionRect(
                left: max(clip.left, node.frame.left), top: max(clip.top, node.frame.top),
                right: min(clip.right, node.frame.right), bottom: min(clip.bottom, node.frame.bottom)
            )
            var native = RuneUiaNode()
            native.id = number
            native.parent = parent
            native.x = Double(rect.left) * scale
            native.y = Double(rect.top) * scale
            native.width = Double(rect.width) * scale
            native.height = Double(rect.height) * scale
            native.focused = node.isFocused ? 1 : 0
            native.focusable = node.acceptsAccessibilityFocus ? 1 : 0
            native.disabled = node.isDisabled ? 1 : 0
            let secure = node.isSecure || node.role == .passwordInput
            native.secure = secure ? 1 : 0
            native.read_only = node.isReadOnly ? 1 : 0
            native.pressable = node.actions.contains(.press) ? 1 : 0
            native.context_menu = node.actions.contains(.showContextMenu) ? 1 : 0
            native.settable = node.actions.contains(.setValue) ? 1 : 0
            native.scroll_item = node.actions.contains(.scrollIntoView) ? 1 : 0
            native.modal = node.isModal ? 1 : 0
            native.toggle = Self.toggleState(node)
            native.selected = -1
            switch node.role {
            case .radio:
                if let path = node.runtimePath, let index = runtime.nodeByPath[path] {
                    let item = runtime.flatNodes[index]
                    let selected = item.el.itemSelected || item.el.isFocusSelected
                    if native.toggle < 0 { native.toggle = selected ? 1 : 0 }
                }
            case .button:
                if let sel = node.selectedState { native.selected = sel ? 1 : 0 }
            case .listItem, .option, .tab, .treeItem, .gridCell, .row:
                if let sel = node.selectedState {
                    native.selected = sel ? 1 : 0
                } else if let path = node.runtimePath, let index = runtime.nodeByPath[path] {
                    let item = runtime.flatNodes[index]
                    let selected = item.el.itemSelected || item.el.isFocusSelected
                    if selected {
                        native.selected = 1
                    } else if runtime.findFocusGroupAncestor(of: index) != nil {
                        native.selected = 0
                    }
                }
            default: break
            }
            native.expanded = node.isExpanded.map { $0 ? 1 : 0 } ?? -1
            native.level = oneBased(node.level)
            native.position = oneBased(node.positionInSet)
            native.size_of_set = node.sizeOfSet.map { Int32(clamping: $0) } ?? 0
            native.row_count = node.rowCount.map { Int32(clamping: $0) } ?? -1
            native.column_count = node.columnCount.map { Int32(clamping: $0) } ?? -1
            native.row_index = node.rowIndex.map { Int32(clamping: $0) } ?? -1
            native.column_index = node.columnIndex.map { Int32(clamping: $0) } ?? -1
            native.row_span = Int32(clamping: max(1, node.rowSpan ?? 1))
            native.column_span = Int32(clamping: max(1, node.columnSpan ?? 1))
            switch node.liveRegion {
            case .polite: native.live = 1
            case .assertive: native.live = 2
            case nil: native.live = 0
            }
            if let range = node.nativeRange {
                native.has_range = 1
                native.minimum = range.min
                native.maximum = range.max
                native.number = range.value
                native.step = range.step ?? 0
            }
            let name = AccessibilityDump.resolvedName(for: node) ?? ""
            rune_uia_add(host, native, node.id, node.nativeRoleName, name, node.help ?? node.placeholder ?? "",
                         secure ? "" : node.value ?? "", node.keyboardShortcut ?? "")
            if node.viewportScroll != nil {
                func axis(_ range: AccessibilityScrollRange?, horizontal: Bool) -> RuneUiaScrollAxis {
                    var axis = RuneUiaScrollAxis()
                    guard let range else { return axis }
                    axis.offset = range.offset
                    axis.minimum = range.min
                    axis.maximum = range.max
                    axis.viewport = Double(horizontal ? node.frame.width : node.frame.height)
                    axis.decrement = node.actions.contains(horizontal ? .scrollLeft : .scrollUp) ? 1 : 0
                    axis.increment = node.actions.contains(horizontal ? .scrollRight : .scrollDown) ? 1 : 0
                    axis.settable = node.actions.contains(.setScrollOffset) ? 1 : 0
                    return axis
                }
                rune_uia_set_scroll(host, number, axis(node.horizontalScroll, horizontal: true),
                                    axis(node.verticalScroll, horizontal: false))
            }
            if !secure, node.role == .textInput || node.role == .multilineTextInput || node.role == .searchbox,
               let selection = node.textSelection, selection.count == 4, let value = node.value,
               let target = node.runtimePath {
                let utf16 = Array(value.utf16)
                if utf16.count < Int(Int32.max) {
                    let anchor = Int32(clamping: ImeUTF16Bridge.utf16Offset(in: value, fromUTF8Offset: selection[1]))
                    let focus = Int32(clamping: ImeUTF16Bridge.utf16Offset(in: value, fromUTF8Offset: selection[3]))
                    let geometry = runtime.windowsTextGeometry(target: target, clip: rect)
                    if geometry?.windowed == false {
                        var offsets: [Int32] = [0]
                        var offset: Int32 = 0
                        for character in value {
                            offset += Int32(character.utf16.count)
                            offsets.append(offset)
                        }
                        rune_uia_text_model(host, number, anchor, focus, utf16, Int32(utf16.count), offsets, Int32(offsets.count))
                    } else {
                        rune_uia_text_model(host, number, anchor, focus, utf16, Int32(utf16.count), nil, 0)
                    }
                    let spelling = node.nativeSpellingOffsets(.utf16)
                    if !spelling.isEmpty {
                        rune_uia_text_spelling(host, number, spelling, Int32(spelling.count / 2))
                    }
                    if let cells = geometry?.cells {
                        rune_uia_text_geometry(host, number, cells, Int32(cells.count), windowsAccessibilityWordBreaks)
                    }
                }
            }
            var occurrences: [TextUTF8Key: Int] = [:]
            for child in node.children {
                let childID = AccessibilityIdentity(child, parent: id, occurrences: &occurrences)
                publish(child, id: childID, under: number, clippedTo: node.clipsNativeChildren ? rect : clip)
            }
        }
        var roots: [TextUTF8Key: Int] = [:]
        let rootID = AccessibilityIdentity(tree, parent: nil, occurrences: &roots)
        publish(tree, id: rootID, under: 0, clippedTo: viewport)
        identifiers = updatedIDs
        targets = updatedTargets
        lastFingerprint = fingerprint
        runtime.finishNativeAnnouncement()
    }

    private static func toggleState(_ node: AccessibilityNode) -> Int8 {
        switch node.toggled {
        case .falseState: return 0
        case .trueState: return 1
        case .mixed: return 2
        case nil:
            switch node.role {
            case .checkbox, .switchControl:
                // Rune also exposes the legacy selected("true"/"false") binding as a value.
                return node.value == "mixed" ? 2 : (node.value == "true" || node.isSelected ? 1 : 0)
            default: return -1
            }
        }
    }
}
#endif
