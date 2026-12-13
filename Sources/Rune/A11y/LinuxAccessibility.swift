#if os(Linux)
import CRuneLinuxA11y
import Foundation
import RuneMotion

/// Projects the live Rune tree into the desktop's AT-SPI registry. All tree access and
/// assistive requests run on the SDL thread; the descriptor watcher only wakes that thread.
final class LinuxAccessibilityHost {
    private let waker: Waker
    private let overlay: Bool
    private let projectOnDemand: (LinuxAccessibilityHost) -> Void
    private var publishing = false
    private var window: OpaquePointer?
    private var visible: Bool
    private var startup: ReaderAdapterStart
    private var lastRoot: AccessibilityNode?
    private var lastTitle = ""
    private var lastWindowFocused = false
    private var lastWindowRect: [Int32] = []
    // Keep the properties exported to ATK separate from their moving window bounds.
    // Most virtual rows retain the same semantic node while the viewport scrolls.
    private struct Semantics: Equatable {
        let role: String
        let name: TextUTF8Key
        let help, value, shortcut: TextUTF8Key?
        let state, actions: UInt32
        let selection: SIMD2<Int32>
        let range: A11yRange?
        let level: Int32
        let tableCell: SIMD4<Int32>
        let spelling: [Int32]
    }
    private struct Published {
        let parent: TextUTF8Key?
        let index: Int
        let semantics: Semantics
        let box: SIMD4<Int32>
        let offscreen: Bool
        let children: [AccessibilityNode]
    }
    private var published: [TextUTF8Key: Published] = [:]
    private var lastFrame: AccessibilityFrameStamp?
    private var nextPublished: [TextUTF8Key: Published] = [:]
    private var hasAnnouncements = false
    private struct Field {
        let key, target: String
        let clip: MotionRect
        var geometry: GeometrySource?
    }

    private struct GeometrySource: Equatable {
        let box: ObjectIdentifier
        let width: Float?
        let origin, scale: Vec2
        let clip: MotionRect
        let caret: Int?
        let upstream: Bool
        let commit: UInt64
    }

    private var fields: [TextUTF8Key: Field] = [:]
    private var nextFields: [TextUTF8Key: Field] = [:]

    private enum Request {
        case action(String, AccessibilityAction, AccessibilityActionValue?)
        case edit(String, anchor: Int, focus: Int, replacement: String?)
    }
    private var requests: [Request] = []

    init(title: String, waker: Waker, isVisible: Bool = true, overlay: Bool = false,
         startup: ReaderAdapterStart = .made, projectOnDemand: @escaping (LinuxAccessibilityHost) -> Void) {
        self.overlay = overlay
        self.waker = waker
        self.projectOnDemand = projectOnDemand
        self.lastTitle = title
        self.visible = isVisible
        self.startup = startup
        if startup == .made { openAdapter() }
    }

    func afterFirstFrame() {
        guard startup.claim(firstFrameReady: true) else { return }
        openAdapter()
        LaunchMarks.mark("window.a11y")
    }

    private func openAdapter() {
        let open = overlay ? rune_ax_open_overlay : rune_ax_open
        self.window = open(lastTitle, visible ? 1 : 0, { context in
            guard let context else { return }
            Unmanaged<Waker>.fromOpaque(context).takeUnretainedValue().wake()
        }, Unmanaged.passUnretained(waker).toOpaque())
        rune_ax_set_projection_callback(window, { context in
            guard let context else { return }
            let host = Unmanaged<LinuxAccessibilityHost>.fromOpaque(context).takeUnretainedValue()
            host.projectOnDemand(host)
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit { rune_ax_close(window) }

    func setVisible(_ visible: Bool) {
        self.visible = visible
        rune_ax_visible(window, visible ? 1 : 0)
    }

    func serviceDemand<State>(runtime: Runtime<State>) {
        guard let window, lastWindowRect.count >= 2, !publishing else { return }
        let readerNeedsTree = rune_ax_is_active(window) != 0
        runtime.setAccessibilityActive(readerNeedsTree)
        let treeIsPublished = !published.isEmpty
        if readerNeedsTree != treeIsPublished {
            update(runtime: runtime, windowX: lastWindowRect[0], windowY: lastWindowRect[1])
        }
    }

    @discardableResult
    func pump<State>(runtime: Runtime<State>, at now: Double, requestWindowFocus: () -> Void = {}) -> Bool {
        guard window != nil else { return false }
        drain()
        if !requests.isEmpty { runtime.accessibilityActivity.nativeWake = true }
        defer { requests.removeAll(keepingCapacity: true) }
        guard rune_ax_is_active(window) != 0, !runtime.accessibilityActivity.viewChanged else {
            serviceDemand(runtime: runtime)
            return false
        }
        var changed = false
        for request in requests {
            switch request {
            case let .action(id, action, value):
                if runtime.accessibilityAction(id, action, value: value, at: now) {
                    if action == .focus && !runtime.windowFocused { requestWindowFocus() }
                    changed = true
                }
            case let .edit(id, anchor, focus, replacement):
                guard let idx = runtime.a11yTargetIndex(id), runtime.a11yAllowed(idx),
                      !runtime.isNodeDisabled(idx) else { continue }
                let el = runtime.flatNodes[idx].el
                guard el.hasEditAccess, !el.isSecure, let lens = el.handlers.editLens else { continue }
                let field = el.withEditDisplayOverrides(lens.get(runtime.state))
                guard !field.isSecure,
                      let range = Self.displayOffsets(in: field.a11yExposedText, anchor: anchor, focus: focus)
                else { continue }
                if let replacement {
                    guard !runtime.isNodeReadOnly(idx), anchor <= focus else { continue }
                    let edited = runtime.a11yEdit(index: idx, at: now) { edit in
                        let mapped = field.modelSelection(forDisplayAnchor: range.anchor, focus: range.focus)
                        edit.setSelectionRaw(anchor: mapped.anchor, cursor: mapped.focus)
                        if replacement.isEmpty {
                            if mapped.anchor != mapped.focus { edit.deleteForward() }
                        } else {
                            edit.paste(replacement)
                        }
                    }
                    changed = changed || edited
                } else if runtime.accessibilitySelectText(id, anchor: range.anchor, focus: range.focus, at: now) {
                    changed = true
                }
            }
        }
        // A reader can attach or leave while the window has no scheduled frame.
        serviceDemand(runtime: runtime)
        return changed
    }

    /// AT-SPI positions count Unicode scalar values, including combining
    /// marks individually. Convert against the same text the reader saw.
    static func displayOffsets(in text: String, anchor: Int, focus: Int) -> (anchor: Int, focus: Int)? {
        guard anchor >= 0, focus >= 0 else { return nil }
        let scalars = text.unicodeScalars
        let lo = min(anchor, focus), hi = max(anchor, focus)
        guard let first = scalars.index(scalars.startIndex, offsetBy: lo, limitedBy: scalars.endIndex),
              let last = scalars.index(first, offsetBy: hi - lo, limitedBy: scalars.endIndex) else { return nil }
        let a = text.utf8.distance(from: text.utf8.startIndex, to: first)
        let b = text.utf8.distance(from: text.utf8.startIndex, to: last)
        return anchor <= focus ? (a, b) : (b, a)
    }

    private func drain() {
        let service = overlay ? rune_ax_take_requests : rune_ax_pump
        service(window, { context, target, kind, text, number, start, end in
            guard let context, let target else { return }
            let host = Unmanaged<LinuxAccessibilityHost>.fromOpaque(context).takeUnretainedValue()
            let id = String(cString: target)
            switch Int(kind) {
            case RUNE_AX_PRESS: host.requests.append(.action(id, .press, nil))
            case RUNE_AX_SHOW_CONTEXT_MENU: host.requests.append(.action(id, .showContextMenu, nil))
            case RUNE_AX_FOCUS: host.requests.append(.action(id, .focus, nil))
            case RUNE_AX_INCREMENT: host.requests.append(.action(id, .increment, nil))
            case RUNE_AX_DECREMENT: host.requests.append(.action(id, .decrement, nil))
            case RUNE_AX_SCROLL_INTO_VIEW: host.requests.append(.action(id, .scrollIntoView, nil))
            case RUNE_AX_SET_TEXT:
                if let text { host.requests.append(.action(id, .setValue, .text(String(cString: text)))) }
            case RUNE_AX_SET_NUMBER: host.requests.append(.action(id, .setValue, .number(number)))
            case RUNE_AX_SELECT_TEXT, RUNE_AX_REPLACE_TEXT:
                if start >= 0 && end >= 0 {
                    host.requests.append(.edit(id, anchor: Int(start), focus: Int(end),
                                               replacement: text.map(String.init(cString:))))
                }
            default: break
            }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    func update<State>(runtime: Runtime<State>, windowX: Int32, windowY: Int32) {
        guard let window, !publishing else { return }
        publishing = true
        defer { publishing = false }
        let width = pixel(runtime.viewport.x), height = pixel(runtime.viewport.y)
        let title = runtime.windowTitle ?? lastTitle
        let windowRect = [windowX, windowY, width, height]
        if lastTitle != title || lastWindowRect != windowRect || lastWindowFocused != runtime.windowFocused {
            rune_ax_begin(window, title, windowX, windowY, width, height, runtime.windowFocused ? 1 : 0)
        }
        lastTitle = title
        lastWindowRect = windowRect
        lastWindowFocused = runtime.windowFocused
        let active = rune_ax_is_active(window) != 0
        runtime.setAccessibilityActive(active)
        guard active else {
            runtime.announcementConsumerActive = false
            lastFrame = nil
            if !published.isEmpty {
                for key in published.keys { rune_ax_remove(window, key.source) }
                published.removeAll()
                fields.removeAll()
                lastRoot = nil
            }
            return
        }
        // A view that started observing Cx.a11yActive may mount custom proxy nodes.
        // The old frame must not be sent as the initial tree.
        guard runtime.commitCount != 0, runtime.shouldSyncDesktopAccessibility() else { return }
        let projection = RuneExecutionContext.uptimeNanoseconds
        let announcement = runtime.nextNativeAnnouncement()
        let stamp = runtime.accessibilityFrameStamp(title: title, announcement: announcement)
        if let stamp, stamp == lastFrame {
            runtime.finishNativeAnnouncement()
            refreshTextGeometry(runtime: runtime, window: window)
            return
        }
        var root = runtime.nativeAccessibilitySnapshot()
        if announcement.count != 0 {
            root.children.append(AccessibilityTreeState.announcerNode(announcement, holdWords: false))
        }
        hasAnnouncements = false
        let dispatch = RuneExecutionContext.uptimeNanoseconds
        defer { runtime.finishAccessibilityDispatch(projectingSince: projection, started: dispatch) }
        publish(root, parent: nil, index: 0, clip: .fromXYWH(0, 0, runtime.viewport.x, runtime.viewport.y), place: false)
        for key in published.keys where nextPublished[key] == nil { rune_ax_remove(window, key.source) }
        swap(&published, &nextPublished)
        nextPublished.removeAll(keepingCapacity: true)
        swap(&fields, &nextFields)
        nextFields.removeAll(keepingCapacity: true)
        if hasAnnouncements, let lastRoot {
            for announcement in AccessibilityTreeBuilder.liveAnnouncements(previous: lastRoot, current: root) {
                rune_ax_announce(window, announcement.text, announcement.politeness == .assertive ? 1 : 0)
            }
        } else if lastRoot == nil, runtime.a11yAnnouncement.recent(), let words = runtime.a11yAnnouncement.words {
            // Match the upstream attach window for words spoken while a reader was starting.
            rune_ax_announce(window, words.text, words.politeness == .assertive ? 1 : 0)
        }
        lastRoot = root
        lastFrame = stamp
        runtime.finishNativeAnnouncement()
        // The caret or horizontal input offset can change while the semantic frame stays still.
        refreshTextGeometry(runtime: runtime, window: window)
    }

    private func publish(_ node: AccessibilityNode, parent: TextUTF8Key?, index: Int, clip: MotionRect, place: Bool) {
        // Runtime paths distinguish namesakes, including links with the same label. Synthetic
        // children without a path keep their authored id scoped to their projected parent.
        let key = TextUTF8Key(node.runtimePath.map { "runtime:" + $0 } ?? "\(parent?.source ?? "")/node:\(index):\(node.id)")
        let target = node.runtimePath ?? node.id
        let visible = intersectRects(node.frame, clip)
        let offscreen = visible.width <= 0 || visible.height <= 0
        let numeric = node.nativeRange
        var state = 0
        if node.range?.value.isNaN == true { state |= RUNE_AX_MIXED }
        if numeric != nil { state |= RUNE_AX_RANGE }
        if node.isDisabled { state |= RUNE_AX_DISABLED }
        if node.acceptsAccessibilityFocus { state |= RUNE_AX_FOCUSABLE }
        if node.isFocused && lastWindowFocused { state |= RUNE_AX_FOCUSED }
        if node.selectedState != nil { state |= RUNE_AX_SELECTABLE }
        if node.selectedState == true || (node.selectedState == nil && node.isSelected) { state |= RUNE_AX_SELECTED }
        if node.isExpanded != nil { state |= RUNE_AX_EXPANDABLE }
        if node.isExpanded == true { state |= RUNE_AX_EXPANDED }
        if node.isReadOnly { state |= RUNE_AX_READ_ONLY }
        if node.isBusy { state |= RUNE_AX_BUSY }
        if node.isInvalid { state |= RUNE_AX_INVALID }
        if node.isModal { state |= RUNE_AX_MODAL }
        if node.toggled != nil || [.switchControl, .checkbox, .radio, .menuItemCheckbox, .menuItemRadio].contains(node.role) {
            state |= RUNE_AX_CHECKABLE
            let checked = node.toggled ?? node.value.flatMap(A11yChecked.init(rawValue:))
            if checked == .trueState { state |= RUNE_AX_CHECKED }
            if checked == .mixed { state |= RUNE_AX_MIXED }
        }

        // AT-SPI Component.ScrollTo accepts every runtime element, including a field
        // already in view. The optional scroll hint resolves to its owning element.
        var actions = node.runtimePath == nil || node.proxyFlags.contains(.explicitActions)
            ? 0 : RUNE_AX_SCROLL_INTO_VIEW
        for action in node.actions {
            switch action {
            case .press: actions |= RUNE_AX_PRESS
            case .showContextMenu: actions |= RUNE_AX_SHOW_CONTEXT_MENU
            case .focus: actions |= RUNE_AX_FOCUS
            case .increment: actions |= RUNE_AX_INCREMENT
            case .decrement: actions |= RUNE_AX_DECREMENT
            case .setValue:
                if numeric != nil { actions |= RUNE_AX_SET_NUMBER }
                else if node.range == nil { actions |= RUNE_AX_SET_TEXT }
            case .scrollIntoView: actions |= RUNE_AX_SCROLL_INTO_VIEW
            case .scrollUp, .scrollDown, .scrollLeft, .scrollRight, .setScrollOffset: break
            case .expand, .collapse: break // AT-SPI activates disclosures through their primary action.
            }
        }
        var properties = RuneA11yProperties()
        properties.x = pixel(node.frame.left.rounded(.down))
        properties.y = pixel(node.frame.top.rounded(.down))
        properties.width = pixel(max(0, node.frame.right.rounded(.up) - node.frame.left.rounded(.down)))
        properties.height = pixel(max(0, node.frame.bottom.rounded(.up) - node.frame.top.rounded(.down)))
        properties.state = UInt32(state | (offscreen ? RUNE_AX_OFFSCREEN : 0))
        properties.anchor = -1
        properties.caret = -1
        // `#1174`: empty fields count as short and on Linux AT-SPI a runless/empty field must not
        // publish an out-of-range selection on itself.
        if !node.isSecure, !node.isDisabled, !node.proxyFlags.contains(.explicitActions),
           let selection = node.textSelection, selection.count == 4, selection[0] == 0, selection[2] == 0,
           let value = node.value {
            if !value.isEmpty {
                properties.anchor = scalarOffset(selection[1], in: value)
                properties.caret = scalarOffset(selection[3], in: value)
                actions |= RUNE_AX_SELECT_TEXT
            }
            if actions & RUNE_AX_SET_TEXT != 0 && !node.isReadOnly { actions |= RUNE_AX_REPLACE_TEXT }
        }
        properties.actions = UInt32(actions)
        if let range = numeric {
            properties.minimum = range.min
            properties.maximum = range.max
            properties.value = range.value
            properties.step = range.step ?? 0
        }
        properties.level = node.level.map { Int32(clamping: $0) } ?? -1
        properties.row_index = node.rowIndex.map { Int32(clamping: $0) } ?? -1
        properties.column_index = node.columnIndex.map { Int32(clamping: $0) } ?? -1
        properties.row_span = Int32(clamping: max(1, node.rowSpan ?? 1))
        properties.column_span = Int32(clamping: max(1, node.columnSpan ?? 1))
        let text: String?
        switch node.role {
        case .text, .heading, .mark, .code: text = node.value ?? node.label
        default: text = node.value
        }
        let tableCell = SIMD4(properties.row_index, properties.column_index, properties.row_span, properties.column_span)
        let semantics = Semantics(role: node.nativeRoleName, name: TextUTF8Key(AccessibilityDump.resolvedName(for: node) ?? ""),
                                  help: node.help.map(TextUTF8Key.init), value: node.isSecure ? nil : text.map(TextUTF8Key.init),
                                  shortcut: node.keyboardShortcut.map(TextUTF8Key.init), state: UInt32(state), actions: UInt32(actions),
                                  selection: SIMD2(properties.anchor, properties.caret), range: numeric,
                                  level: properties.level, tableCell: tableCell,
                                  spelling: node.nativeSpellingOffsets(.unicodeScalars))
        let box = SIMD4(properties.x, properties.y, properties.width, properties.height)
        let old = published[key]
        if place || old?.semantics != semantics || old?.parent != parent || old?.index != index {
            rune_ax_node(window, key.source, parent?.source, Int32(clamping: index), target, semantics.role,
                         semantics.name.source, node.help ?? "", semantics.value?.source, node.keyboardShortcut, properties)
            if !semantics.spelling.isEmpty || old?.semantics.spelling.isEmpty == false {
                rune_ax_text_spelling(window, key.source, semantics.spelling, Int32(semantics.spelling.count / 2))
            }
        } else if old?.box != box || old?.offscreen != offscreen {
            rune_ax_geometry(window, key.source, box.x, box.y, box.z, box.w, offscreen ? 1 : 0)
        }
        nextPublished[key] = Published(parent: parent, index: index, semantics: semantics, box: box,
                                       offscreen: offscreen, children: node.children)
        if !node.isSecure && (node.liveRegion != nil || node.isModal || node.role == .dialog || node.role == .alertDialog) {
            hasAnnouncements = true
        }
        let wasTableCell = old.map { $0.semantics.tableCell.x >= 0 && $0.semantics.tableCell.y >= 0 } ?? false
        let isTableCell = tableCell.x >= 0 && tableCell.y >= 0
        let mayReplace = old?.semantics.role != semantics.role || old?.semantics.actions != semantics.actions
            || wasTableCell != isTableCell || (old?.semantics.range != nil) != (numeric != nil)
        if !node.isSecure, node.role == .textInput || node.role == .multilineTextInput || node.role == .searchbox, let path = node.runtimePath {
            nextFields[key] = Field(key: key.source, target: path, clip: visible, geometry: mayReplace ? nil : fields[key]?.geometry)
        }
        // A changed ATK interface can recreate the parent. Insertions and removals can
        // also displace a sibling whose own index happens to match its previous index.
        let placeChildren = mayReplace || !Self.sameChildren(old?.children ?? [], node.children)
        let childClip = node.clipsNativeChildren ? visible : clip
        for (i, child) in node.children.enumerated() {
            publish(child, parent: key, index: i, clip: childClip, place: placeChildren)
        }
    }

    private static func sameChildren(_ previous: [AccessibilityNode], _ current: [AccessibilityNode]) -> Bool {
        guard previous.count == current.count else { return false }
        return zip(previous, current).allSatisfy { old, new in
            switch (old.runtimePath, new.runtimePath) {
            case let (a?, b?): return TextUTF8Key.equalBytes(a, b)
            case (nil, nil): return TextUTF8Key.equalBytes(old.id, new.id)
            default: return false
            }
        }
    }

    private func refreshTextGeometry<State>(runtime: Runtime<State>, window: OpaquePointer) {
        for (key, field) in fields {
            let layout = runtime.accessibilityTextLayout(target: field.target, clip: field.clip)
            let source = layout.map {
                GeometrySource(box: ObjectIdentifier($0.box), width: $0.box.maxWidth, origin: $0.origin,
                               scale: $0.scale, clip: $0.clip, caret: $0.caret, upstream: $0.upstream,
                               commit: runtime.commitCount)
            }
            if let source, field.geometry == source { continue }
            fields[key]?.geometry = source
            // On Linux SDL and AT-SPI expose the same window logical coordinates, even
            // when the GPU drawable has a higher pixel density than the window.
            guard let cells = layout?.cells(unit: .unicodeScalars, pixelScale: 1) else {
                rune_ax_text_geometry(window, field.key, nil, 0)
                continue
            }
            let native = cells.map {
                RuneA11yTextCell(start: $0.start, end: $0.end, line: $0.line,
                                 x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            }
            native.withUnsafeBufferPointer {
                rune_ax_text_geometry(window, field.key, $0.baseAddress, Int32($0.count))
            }
        }
    }

    private func scalarOffset(_ byteOffset: Int, in text: String) -> Int32 {
        let utf8 = text.utf8
        let index = utf8.index(utf8.startIndex, offsetBy: max(0, byteOffset), limitedBy: utf8.endIndex) ?? utf8.endIndex
        guard let scalar = index.samePosition(in: text.unicodeScalars) else { return -1 }
        return Int32(clamping: text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: scalar))
    }

    private func pixel(_ value: Float) -> Int32 {
        guard value.isFinite else { return 0 }
        return Int32(clamping: Int64(max(Double(Int32.min), min(Double(Int32.max), Double(value)))))
    }
}
#endif
