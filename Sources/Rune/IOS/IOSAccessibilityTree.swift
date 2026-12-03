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
        var isRoot: Bool
    }

    private struct WalkAccumulator {
        var elements: [IOSAccessibilityElement] = []
        var liveNow: [String: String] = [:]
        var liveOrder: [String] = []
        var firstScroll: Scroll?
        var hasModal = false
        var focus: String?
        var facts: [String: IOSAccessibilityNodeFacts] = [:]
    }

    private var rootTarget: String?
    private var focus: String?
    private var facts: [String: IOSAccessibilityNodeFacts] = [:]
    public private(set) var elements: [IOSAccessibilityElement] = []
    private var defaultScroll: Scroll?
    private var hadModal = false
    private var initialized = false
    private var lastAnnouncer: String?
    private var lastLive: [String: String] = [:]
    private var lastFocus: String?

    public init() {}

    /// Clears all mirrored tree state (deactivation or teardown).
    public mutating func clear() {
        self = IOSAccessibilityTreeState()
    }

    public func element(forNode id: String) -> IOSAccessibilityElement? {
        elements.first { $0.nodeID == id }
    }

    /// First element whose stable identifier (author key) is `identifier`.
    public func element(identifier: String) -> IOSAccessibilityElement? {
        elements.first { $0.identifier == identifier }
    }

    public var hasModal: Bool { hadModal }

    /// The node currently holding Rune focus, if it is exported.
    public var focusedNode: String? { lastFocus }

    /// Applies a full projected tree (`Runtime.nativeAccessibilitySnapshot()`) plus the window's
    /// `Tx.announce` state and returns whether the element list changed and what to post
    /// (`IosTreeState::apply_update`).
    public mutating func apply(root: AccessibilityNode, announcement: AccessibilityAnnouncement? = nil) -> IOSAccessibilityUpdateOutcome {
        var acc = WalkAccumulator()
        walk(root, WalkContext(clip: nil, scroll: nil, inModal: false, isRoot: true), &acc)
        rootTarget = root.iosTarget
        focus = acc.focus
        facts = acc.facts

        var notifications: [IOSAccessibilityNotification] = []
        collectAnnouncements(announcement: announcement, live: acc, into: &notifications)

        let changed = elements != acc.elements
        elements = acc.elements
        defaultScroll = acc.firstScroll

        let newFocus = focus.flatMap { id in
            id != rootTarget && elements.contains(where: { $0.nodeID == id }) ? id : nil
        }
        let focusMoved = initialized && newFocus != lastFocus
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
        if raw != lastAnnouncer {
            if let raw, initialized {
                let spoken = iosCleanAnnouncement(raw)
                if !spoken.isEmpty { out.append(.announcement(spoken)) }
            }
            lastAnnouncer = raw
        }
        // Element-level live regions (`Role::Alert`, `Role::Status`, `El.liveRegion`).
        if initialized {
            for id in acc.liveOrder {
                guard let text = acc.liveNow[id], !text.isEmpty, lastLive[id] != text else { continue }
                out.append(.announcement(text))
            }
        }
        lastLive = acc.liveNow
    }

    // MARK: Walk

    private func walk(_ node: AccessibilityNode, _ ctx: WalkContext, _ acc: inout WalkAccumulator) {
        let id = node.iosTarget
        acc.facts[id] = IOSAccessibilityNodeFacts(node)
        let focused = node.isFocused
        if focused && acc.focus == nil { acc.focus = id }
        let role = node.iosRole

        if !ctx.isRoot, node.liveRegion != nil, !node.liveRegionOff, let spoken = resolveSpokenText(node) {
            if acc.liveNow.updateValue(spoken, forKey: id) == nil { acc.liveOrder.append(id) }
        }

        let modalDialog = node.iosIsModalDialog
        if modalDialog { acc.hasModal = true }
        let inModal = ctx.inModal || modalDialog

        let rawFrame = IOSAccessibilityFrame(node.frame)
        var childClip = ctx.clip
        if !ctx.isRoot && node.clipsChildren && !rawFrame.isEmpty {
            childClip = ctx.clip.map { $0.intersect(rawFrame) } ?? rawFrame
        }

        var scroll = ctx.scroll
        if !ctx.isRoot && node.iosIsScrollContainer {
            let axes = node.iosScrollAxes
            if axes.vertical || axes.horizontal {
                if acc.firstScroll == nil { acc.firstScroll = (id, axes) }
                scroll = (id, axes)
            }
        }

        let childCtx = WalkContext(clip: childClip, scroll: scroll, inModal: inModal, isRoot: false)

        if ctx.isRoot || role == .window {
            for child in node.children { walk(child, childCtx, &acc) }
            return
        }

        let interactiveDescendant = hasInteractiveDescendant(node)
        func push() {
            pushElement(node, rawFrame: rawFrame, clip: ctx.clip, scroll: scroll, inModal: inModal,
                        focused: focused, &acc)
        }

        if role.isAtomicControl || role == .heading {
            push()
            finishLeafOrInteractiveChildren(node, childCtx, interactiveDescendant, &acc)
            return
        }

        if role == .label {
            if resolveLabel(node) != nil || node.iosIsActionable(focused: focused) { push() }
            finishLeafOrInteractiveChildren(node, childCtx, interactiveDescendant, &acc)
            return
        }

        if role == .image || role == .canvas || role == .svgRoot {
            if resolveLabel(node) != nil || iosNonBlank(node.help) || node.iosIsActionable(focused: focused) {
                push()
            }
            recordSubtreeFacts(node, &acc)
            return
        }

        if role.isItemOrTextContainer {
            let actionable = node.iosIsActionable(focused: focused)
            if actionable && !interactiveDescendant {
                push()
                recordSubtreeFacts(node, &acc)
                return
            }
            let before = acc.elements.count
            for child in node.children { walk(child, childCtx, &acc) }
            if acc.elements.count == before &&
                (actionable || resolveLabel(node) != nil || iosNonBlank(node.value)) {
                push()
            }
            return
        }

        if role.isStatusOrMeter {
            let before = acc.elements.count
            if interactiveDescendant {
                for child in node.children { walk(child, childCtx, &acc) }
            }
            if acc.elements.count == before &&
                (resolveLabel(node) != nil || iosNonBlank(node.value) || node.range != nil ||
                 node.iosIsActionable(focused: focused)) {
                push()
                recordSubtreeFacts(node, &acc)
            }
            return
        }

        let before = acc.elements.count
        for child in node.children { walk(child, childCtx, &acc) }
        if acc.elements.count == before && role != .genericContainer && role != .scrollView &&
            (node.iosIsActionable(focused: focused) || directLabel(node) != nil) {
            push()
        }
    }

    private func finishLeafOrInteractiveChildren(
        _ node: AccessibilityNode, _ childCtx: WalkContext, _ interactiveDescendant: Bool,
        _ acc: inout WalkAccumulator
    ) {
        if interactiveDescendant {
            for child in node.children { walkInteractiveOnly(child, childCtx, &acc) }
        } else {
            recordSubtreeFacts(node, &acc)
        }
    }

    private func walkInteractiveOnly(_ node: AccessibilityNode, _ ctx: WalkContext, _ acc: inout WalkAccumulator) {
        if node.iosIsActionable(focused: node.isFocused) || node.iosRole.isAtomicControl {
            walk(node, ctx, &acc)
            return
        }
        acc.facts[node.iosTarget] = IOSAccessibilityNodeFacts(node)
        if node.isFocused && acc.focus == nil { acc.focus = node.iosTarget }
        for child in node.children { walkInteractiveOnly(child, ctx, &acc) }
    }

    /// `mark_subtree_reachable`: descendants folded into one element stay addressable for requests.
    private func recordSubtreeFacts(_ node: AccessibilityNode, _ acc: inout WalkAccumulator) {
        for child in node.children {
            let id = child.iosTarget
            if acc.facts[id] == nil { acc.facts[id] = IOSAccessibilityNodeFacts(child) }
            if child.isFocused && acc.focus == nil { acc.focus = id }
            recordSubtreeFacts(child, &acc)
        }
    }

    private func hasInteractiveDescendant(_ node: AccessibilityNode) -> Bool {
        for child in node.children {
            if child.iosIsActionable(focused: child.isFocused) || child.iosRole.isAtomicControl ||
                hasInteractiveDescendant(child) {
                return true
            }
        }
        return false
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
        func collect(_ n: AccessibilityNode) {
            for child in n.children {
                if child.iosRole == .listMarker { continue }
                if child.iosRole == .label {
                    let text = child.isSecure ? nil : (child.value ?? child.label)
                    if iosNonBlank(text), let text {
                        parts.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else {
                        collect(child)
                    }
                } else if iosNonBlank(child.label), let l = child.label {
                    parts.append(l.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    collect(child)
                }
            }
        }
        collect(node)
        let joined = parts.joined(separator: " ")
        return iosNonBlank(joined) ? joined : nil
    }

    // MARK: Requests

    /// UIKit `accessibilityActivate` (`activate_request`): click, expand, collapse, then focus.
    public func activateRequest(_ id: String) -> IOSAccessibilityRequest? {
        guard let node = facts[id], !node.disabled else { return nil }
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
        guard let node = facts[id], !node.disabled, node.supports(.increment) else { return nil }
        return IOSAccessibilityRequest(target: id, action: .increment)
    }

    /// UIKit `accessibilityDecrement` (`decrement_request`).
    public func decrementRequest(_ id: String) -> IOSAccessibilityRequest? {
        guard let node = facts[id], !node.disabled, node.supports(.decrement) else { return nil }
        return IOSAccessibilityRequest(target: id, action: .decrement)
    }

    /// One `UIAccessibilityCustomAction` (`custom_action_request`).
    public func customActionRequest(_ id: String, actionID: Int32) -> IOSAccessibilityRequest? {
        guard let node = facts[id], !node.disabled, node.customActionIDs.contains(actionID) else { return nil }
        return IOSAccessibilityRequest(target: id, action: .customAction(actionID))
    }

    /// UIKit `accessibilityElementDidBecomeFocused` (`focus_requests`): scroll into view, then focus.
    public func focusRequests(_ id: String) -> [IOSAccessibilityRequest] {
        guard let node = facts[id] else { return [] }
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
              let node = facts[scrollID], !node.disabled, node.supports(action) else { return nil }
        return IOSAccessibilityRequest(target: scrollID, action: .scrollPage(action))
    }

    /// Mirrored frame of `id` (host view points), used to aim page scrolls.
    public func frame(ofNode id: String) -> IOSAccessibilityFrame? { facts[id]?.frame }
}
