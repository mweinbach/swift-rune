import Foundation
import RuneMotion

// MARK: - iOS accessibility tree mirror (`a11y/ios/tree.rs`, upstream f64ce275d)
//
// Reading-order walk over Rune's projected `AccessibilityNode` tree producing flat
// `IOSAccessibilityElement`s, live-region / `Tx.announce` diffing, focus-aware
// `LayoutChanged` and modal `ScreenChanged` notifications, and synthesis of the requests
// UIKit's `accessibilityActivate` / `Increment` / `Decrement` / `Scroll:` / custom actions /
// `accessibilityElementDidBecomeFocused` turn into.

/// What request synthesis needs to know about a mirrored node (AccessKit `Node` subset).
internal struct IOSAccessibilityNodeFacts: Sendable, Equatable {
    var disabled: Bool
    var actions: [AccessibilityAction]
    var customActionIDs: [Int32]
    var extraActions: [String]
    var frame: IOSAccessibilityFrame

    init(_ node: AccessibilityNode) {
        disabled = node.iosDisabled
        actions = node.actions
        customActionIDs = node.customActions.map(\.id)
        extraActions = node.extraActions
        frame = IOSAccessibilityFrame(node.frame)
    }

    func supports(_ action: AccessibilityAction) -> Bool { actions.contains(action) }

    func supports(_ scroll: IOSAccessibilityScrollAction) -> Bool {
        switch scroll {
        case .scrollUp: return extraActions.contains("scroll-up")
        case .scrollDown: return extraActions.contains("scroll-down")
        case .scrollLeft: return extraActions.contains("scroll-left")
        case .scrollRight: return extraActions.contains("scroll-right")
        }
    }
}

/// Live mirror of Rune's accessibility tree converted into iOS element descriptors (`IosTreeState`).
public struct IOSAccessibilityTreeState: Sendable {
    private typealias Scroll = (target: String, axes: (vertical: Bool, horizontal: Bool))

    private struct WalkContext {
        var clip: IOSAccessibilityFrame?
        var scroll: Scroll?
        var inModal: Bool
    }

    private struct WalkAccumulator {
        var elements: [IOSAccessibilityElement] = []
        var liveNow: [TextUTF8Key: String] = [:]
        var liveOrder: [TextUTF8Key] = []
        var firstScroll: Scroll?
        var hasModal = false
        var focus: String?
        var facts: [TextUTF8Key: IOSAccessibilityNodeFacts] = [:]
    }

    private var focus: String?
    private var facts: [TextUTF8Key: IOSAccessibilityNodeFacts] = [:]
    public private(set) var elements: [IOSAccessibilityElement] = []
    private var defaultScroll: Scroll?
    private var hadModal = false
    private var initialized = false
    private var lastAnnouncer: String?
    private var lastLive: [TextUTF8Key: String] = [:]
    private var lastFocus: String?

    public init() {}

    /// Clears all mirrored tree state (deactivation or teardown).
    public mutating func clear() {
        self = IOSAccessibilityTreeState()
    }

    public func element(forNode id: String) -> IOSAccessibilityElement? {
        elements.first { TextUTF8Key.equalBytes($0.nodeID, id) }
    }

    /// First element whose stable identifier (author key) is `identifier`.
    public func element(identifier: String) -> IOSAccessibilityElement? {
        elements.first { $0.identifier.map { TextUTF8Key.equalBytes($0, identifier) } == true }
    }

    public var hasModal: Bool { hadModal }

    /// The node currently holding Rune focus, if it is exported.
    public var focusedNode: String? { lastFocus }

    /// Applies a full projected tree (`Runtime.nativeAccessibilitySnapshot()`) plus the window's
    /// `Tx.announce` state and returns whether the element list changed and what to post
    /// (`IosTreeState::apply_update`).
    public mutating func apply(root: AccessibilityNode, announcement: AccessibilityAnnouncement? = nil) -> IOSAccessibilityUpdateOutcome {
        var acc = WalkAccumulator()
        // Upstream's root is AccessKit's Window node, never an element; Swift's projected root is
        // the app's top element itself, so it is walked like any other node.
        walk(root, WalkContext(clip: nil, scroll: nil, inModal: false), &acc)
        focus = acc.focus
        facts = acc.facts

        var notifications: [IOSAccessibilityNotification] = []
        collectAnnouncements(announcement: announcement, live: acc, into: &notifications)

        let changed = elements != acc.elements
        elements = acc.elements
        defaultScroll = acc.firstScroll

        let newFocus = focus.flatMap { id in
            elements.contains(where: { TextUTF8Key.equalBytes($0.nodeID, id) }) ? id : nil
        }
        let focusMoved = initialized && newFocus.map(TextUTF8Key.init) != lastFocus.map(TextUTF8Key.init)
        let modalToggled = initialized && acc.hasModal != hadModal

        if modalToggled {
            notifications.append(.screenChanged(focus: newFocus))
        } else if initialized && (changed || focusMoved) {
            notifications.append(.layoutChanged(focus: focusMoved ? newFocus : nil))
        }

        hadModal = acc.hasModal
        lastFocus = newFocus
        initialized = true
        return IOSAccessibilityUpdateOutcome(changed: changed, notifications: notifications)
    }

    private mutating func collectAnnouncements(
        announcement: AccessibilityAnnouncement?,
        live acc: WalkAccumulator,
        into out: inout [IOSAccessibilityNotification]
    ) {
        // `Tx.announce`'s live region. Compare the raw text including Rune's alternating `\u{200B}`
        // suffix so identical repeated announcements still fire.
        let raw = announcement?.spokenText.flatMap { iosCleanAnnouncement($0).isEmpty ? nil : $0 }
        if raw.map(TextUTF8Key.init) != lastAnnouncer.map(TextUTF8Key.init) {
            if let raw, initialized {
                let spoken = iosCleanAnnouncement(raw)
                if !spoken.isEmpty { out.append(.announcement(spoken)) }
            }
            lastAnnouncer = raw
        }
        // Element-level live regions (`Role::Alert`, `Role::Status`, `El.liveRegion`).
        if initialized {
            for id in acc.liveOrder {
                guard let text = acc.liveNow[id], !text.isEmpty, lastLive[id].map(TextUTF8Key.init) != TextUTF8Key(text) else { continue }
                out.append(.announcement(text))
            }
        }
        lastLive = acc.liveNow
    }

    // MARK: Walk

    /// AccessibilityNode is a value tree. Index by position instead of authored
    /// identifiers (which can repeat), and fold the interactive flag once on the
    /// way back up. Holding the sibling array avoids copying large node payloads.
    struct WalkPlan {
        struct Entry {
            let siblings: [AccessibilityNode]
            let offset: Int
            var end: Int = 0
            var interactiveDescendant = false
            var node: AccessibilityNode { siblings[offset] }
        }
        let entries: [Entry]

        init(_ root: AccessibilityNode) {
            var entries = [Entry(siblings: [root], offset: 0)]
            var stack = [(index: 0, next: 0)]
            while let cursor = stack.last {
                let node = entries[cursor.index].node
                if cursor.next < node.children.count {
                    stack[stack.count - 1].next += 1
                    stack.append((entries.count, 0))
                    entries.append(Entry(siblings: node.children, offset: cursor.next))
                } else {
                    stack.removeLast()
                    entries[cursor.index].end = entries.count
                    if let parent = stack.last?.index, entries[cursor.index].interactiveDescendant ||
                        node.iosIsActionable(focused: node.isFocused) || node.iosRole.isAtomicControl {
                        entries[parent].interactiveDescendant = true
                    }
                }
            }
            self.entries = entries
        }
    }

    private enum WalkStep {
        case visit(index: Int, limit: Int, context: WalkContext, interactiveOnly: Bool)
        case fallback(index: Int, before: Int, context: WalkContext)
    }

    private func walk(_ root: AccessibilityNode, _ initial: WalkContext, _ acc: inout WalkAccumulator) {
        let entries = WalkPlan(root).entries
        var stack = [WalkStep.visit(index: 0, limit: entries.count, context: initial, interactiveOnly: false)]
        while let step = stack.popLast() {
            switch step {
            case let .fallback(index, before, context):
                guard acc.elements.count == before else { continue }
                let node = entries[index].node
                let role = node.iosRole
                let include: Bool
                if role.isItemOrTextContainer {
                    include = node.iosIsActionable(focused: node.isFocused) ||
                        resolveLabel(node) != nil || iosNonBlank(node.value)
                } else if role.isStatusOrMeter {
                    include = resolveLabel(node) != nil || iosNonBlank(node.value) || node.range != nil ||
                        node.iosIsActionable(focused: node.isFocused)
                } else {
                    include = node.iosIsActionable(focused: node.isFocused) || directLabel(node) != nil
                }
                if include {
                    pushElement(node, rawFrame: IOSAccessibilityFrame(node.frame), clip: context.clip,
                                scroll: context.scroll, inModal: context.inModal, focused: node.isFocused, &acc)
                    if role.isStatusOrMeter && !entries[index].interactiveDescendant {
                        recordSubtreeFacts(entries[(index + 1)..<entries[index].end], &acc)
                    }
                }

            case let .visit(index, limit, ctx, interactiveOnly):
                let entry = entries[index]
                if entry.end < limit {
                    stack.append(.visit(index: entry.end, limit: limit, context: ctx, interactiveOnly: interactiveOnly))
                }
                let node = entry.node
                let id = node.iosTarget
                acc.facts[TextUTF8Key(id)] = IOSAccessibilityNodeFacts(node)
                if node.isFocused && acc.focus == nil { acc.focus = id }
                let role = node.iosRole
                let actionable = node.iosIsActionable(focused: node.isFocused)
                if interactiveOnly && !actionable && !role.isAtomicControl {
                    if index + 1 < entry.end {
                        stack.append(.visit(index: index + 1, limit: entry.end, context: ctx, interactiveOnly: true))
                    }
                    continue
                }

                if node.liveRegion != nil, !node.liveRegionOff, let spoken = resolveSpokenText(node) {
                    let key = TextUTF8Key(id)
                    if acc.liveNow.updateValue(spoken, forKey: key) == nil { acc.liveOrder.append(key) }
                }
                let modalDialog = node.iosIsModalDialog
                if modalDialog { acc.hasModal = true }
                let inModal = ctx.inModal || modalDialog
                let rawFrame = IOSAccessibilityFrame(node.frame)
                var childClip = ctx.clip
                if node.clipsChildren && !rawFrame.isEmpty {
                    childClip = ctx.clip.map { $0.intersect(rawFrame) } ?? rawFrame
                }
                var scroll = ctx.scroll
                if node.iosIsScrollContainer {
                    let axes = node.iosScrollAxes
                    if axes.vertical || axes.horizontal {
                        if acc.firstScroll == nil { acc.firstScroll = (id, axes) }
                        scroll = (id, axes)
                    }
                }

                // Atomic and named image nodes absorb decorative descendants. Other
                // containers become leaves only when none of their children emitted.
                let atomic = role.isAtomicControl || role == .heading || role == .label
                let image = role == .image || role == .canvas || role == .svgRoot
                let item = role.isItemOrTextContainer && actionable && !entry.interactiveDescendant
                if atomic || image || item {
                    if (role != .label && !image) || actionable || resolveLabel(node) != nil ||
                        (image && iosNonBlank(node.help)) {
                        pushElement(node, rawFrame: rawFrame, clip: ctx.clip, scroll: scroll, inModal: inModal,
                                    focused: node.isFocused, &acc)
                    }
                    if image || !entry.interactiveDescendant {
                        recordSubtreeFacts(entries[(index + 1)..<entry.end], &acc)
                        continue
                    }
                } else if role != .window && role != .genericContainer && role != .scrollView {
                    let context = WalkContext(clip: ctx.clip, scroll: scroll, inModal: inModal)
                    stack.append(.fallback(index: index, before: acc.elements.count, context: context))
                }
                if index + 1 < entry.end && (!role.isStatusOrMeter || entry.interactiveDescendant) {
                    let context = WalkContext(clip: childClip, scroll: scroll, inModal: inModal)
                    stack.append(.visit(index: index + 1, limit: entry.end, context: context, interactiveOnly: atomic))
                }
            }
        }
    }

    /// Descendants folded into one element stay addressable for requests.
    private func recordSubtreeFacts(_ entries: ArraySlice<WalkPlan.Entry>, _ acc: inout WalkAccumulator) {
        for entry in entries {
            let child = entry.node
            let id = TextUTF8Key(child.iosTarget)
            if acc.facts[id] == nil { acc.facts[id] = IOSAccessibilityNodeFacts(child) }
            if child.isFocused && acc.focus == nil { acc.focus = id.source }
        }
    }

    private func pushElement(
        _ node: AccessibilityNode,
        rawFrame: IOSAccessibilityFrame,
        clip: IOSAccessibilityFrame?,
        scroll: Scroll?,
        inModal: Bool,
        focused: Bool,
        _ acc: inout WalkAccumulator
    ) {
        var frame = rawFrame
        if let clip, !rawFrame.isEmpty, !clip.isEmpty {
            let clipped = rawFrame.intersect(clip)
            if clipped.isEmpty {
                // Off-screen content is omitted unless it holds focus, then pinned to the viewport.
                guard focused else { return }
                frame = clip
            } else {
                frame = clipped
            }
        }

        let disabled = node.iosDisabled
        let label = resolveLabel(node)
        let value = iosResolveValue(node, label: label)
        let hint = iosResolveHint(node, label: label, value: value)
        let customActions = disabled ? [] : node.customActions.map {
            IOSAccessibilityCustomAction(id: $0.id, name: $0.description)
        }
        let inputLabels = label.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : [$0] } ?? []

        acc.elements.append(IOSAccessibilityElement(
            nodeID: node.iosTarget,
            role: node.role,
            identifier: node.id.isEmpty ? nil : node.id,
            label: label,
            value: value,
            hint: hint,
            userInputLabels: inputLabels,
            traits: iosTraits(for: node),
            frame: frame,
            activatable: !disabled && node.iosSupportsActivate,
            adjustable: !disabled && node.iosSupportsStep,
            customActions: customActions,
            showsContextMenu: !disabled && node.actions.contains(.showContextMenu),
            scrollContainer: scroll?.target,
            scrollAxes: scroll?.axes ?? (false, false),
            inModal: inModal,
            focused: focused
        ))
    }

    // MARK: Names

    /// `direct_label`: the node's own non-blank name (Swift resolves `labelled_by` at projection).
    private func directLabel(_ node: AccessibilityNode) -> String? {
        iosNonBlank(node.label) ? node.label : nil
    }

    private func resolveLabel(_ node: AccessibilityNode) -> String? {
        let role = node.iosRole
        if role == .label {
            if let l = directLabel(node) { return l }
            if !node.isSecure, iosNonBlank(node.value) { return node.value }
            return collectDescendantText(node)
        }
        if let l = directLabel(node) { return l }
        if role.namedFromContent { return collectDescendantText(node) }
        return nil
    }

    private func resolveSpokenText(_ node: AccessibilityNode) -> String? {
        if let l = resolveLabel(node) { return l }
        if !node.isSecure, iosNonBlank(node.value) { return node.value }
        return collectDescendantText(node)
    }

    private func collectDescendantText(_ node: AccessibilityNode) -> String? {
        var parts: [String] = []
        var pending = [(children: node.children, next: 0)]
        while let cursor = pending.last {
            guard cursor.next < cursor.children.count else {
                pending.removeLast()
                continue
            }
            let child = cursor.children[cursor.next]
            pending[pending.count - 1].next += 1
            if child.iosRole == .listMarker { continue }
            let spoken = child.iosRole == .label ? (child.isSecure ? nil : child.value ?? child.label) : child.label
            if let spoken, iosNonBlank(spoken) {
                parts.append(spoken.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if !child.children.isEmpty {
                pending.append((child.children, 0))
            }
        }
        let joined = parts.joined(separator: " ")
        return iosNonBlank(joined) ? joined : nil
    }

    // MARK: Requests

    /// UIKit `accessibilityActivate` (`activate_request`): click, expand, collapse, then focus.
    public func activateRequest(_ id: String) -> IOSAccessibilityRequest? {
        guard let node = facts[TextUTF8Key(id)], !node.disabled else { return nil }
        let action: IOSAccessibilityRequestAction
        if node.supports(.press) { action = .press }
        else if node.supports(.expand) { action = .expand }
        else if node.supports(.collapse) { action = .collapse }
        else if node.supports(.focus) { action = .focus }
        else { return nil }
        return IOSAccessibilityRequest(target: id, action: action)
    }

    /// UIKit `accessibilityIncrement` (`increment_request`).
    public func incrementRequest(_ id: String) -> IOSAccessibilityRequest? {
        guard let node = facts[TextUTF8Key(id)], !node.disabled, node.supports(.increment) else { return nil }
        return IOSAccessibilityRequest(target: id, action: .increment)
    }

    /// UIKit `accessibilityDecrement` (`decrement_request`).
    public func decrementRequest(_ id: String) -> IOSAccessibilityRequest? {
        guard let node = facts[TextUTF8Key(id)], !node.disabled, node.supports(.decrement) else { return nil }
        return IOSAccessibilityRequest(target: id, action: .decrement)
    }

    public func contextMenuRequest(_ id: String) -> IOSAccessibilityRequest? {
        guard let node = facts[TextUTF8Key(id)], !node.disabled, node.supports(.showContextMenu) else { return nil }
        return IOSAccessibilityRequest(target: id, action: .showContextMenu)
    }

    /// One `UIAccessibilityCustomAction` (`custom_action_request`).
    public func customActionRequest(_ id: String, actionID: Int32) -> IOSAccessibilityRequest? {
        guard let node = facts[TextUTF8Key(id)], !node.disabled, node.customActionIDs.contains(actionID) else { return nil }
        return IOSAccessibilityRequest(target: id, action: .customAction(actionID))
    }

    /// UIKit `accessibilityElementDidBecomeFocused` (`focus_requests`): scroll into view, then focus.
    public func focusRequests(_ id: String) -> [IOSAccessibilityRequest] {
        guard let node = facts[TextUTF8Key(id)] else { return [] }
        var out: [IOSAccessibilityRequest] = []
        if node.supports(.scrollIntoView) { out.append(IOSAccessibilityRequest(target: id, action: .scrollIntoView)) }
        if node.supports(.focus) { out.append(IOSAccessibilityRequest(target: id, action: .focus)) }
        return out
    }

    /// UIKit `accessibilityScroll:` (`scroll_request`): the element's scroll container, else the
    /// focused element's, else the first scroll container in reading order.
    public func scrollRequest(_ target: String?, rawDirection: Int) -> IOSAccessibilityRequest? {
        func container(of id: String?) -> Scroll? {
            guard let id, let el = element(forNode: id), let sid = el.scrollContainer else { return nil }
            return (sid, el.scrollAxes)
        }
        guard let (scrollID, axes) = container(of: target) ?? container(of: focus) ?? defaultScroll,
              let action = iosScrollDirectionToAction(rawDirection, canScrollY: axes.vertical, canScrollX: axes.horizontal),
              let node = facts[TextUTF8Key(scrollID)], !node.disabled, node.supports(action) else { return nil }
        return IOSAccessibilityRequest(target: scrollID, action: .scrollPage(action))
    }

    /// Mirrored frame of `id` (host view points), used to aim page scrolls.
    public func frame(ofNode id: String) -> IOSAccessibilityFrame? { facts[TextUTF8Key(id)]?.frame }
}
