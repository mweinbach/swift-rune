#if canImport(UIKit) && os(iOS)
import Foundation
import UIKit

// MARK: - UIKit bridge (`platform/ios/accessibility.rs` + `accessibility/element.rs`, upstream f64ce275d)
//
// `IOSAccessibilityHost` owns one `IOSAccessibilityAdapter` per host view and a stable
// `RuneIOSAccessibilityElement` per exported node so VoiceOver focus survives frame updates.
// UIKit callbacks queue requests and wake the host; notifications are posted only after the
// adapter's state is updated, so UIKit's synchronous re-query of `accessibilityElements`
// never observes a half-applied tree.

public extension IOSAccessibilityTraits {
    /// Lossless UIKit conversion: every portable bit carries the `UIAccessibilityTrait*` raw value.
    var uiKit: UIAccessibilityTraits { UIAccessibilityTraits(rawValue: rawValue) }
}

/// What a `RuneIOSAccessibilityElement` asks of the host that owns it.
@MainActor
public protocol IOSAccessibilityElementHost: AnyObject {
    func accessibilityActivate(node: String) -> Bool
    func accessibilityIncrement(node: String)
    func accessibilityDecrement(node: String)
    func accessibilityScroll(node: String?, rawDirection: Int) -> Bool
    func accessibilityPerformEscape() -> Bool
    func accessibilityPerformMagicTap(node: String?) -> Bool
    func accessibilityElementDidLoseFocus(node: String)
    func accessibilityElementDidBecomeFocused(node: String)
    func accessibilityCustomAction(node: String, actionID: Int32) -> Bool
    func accessibilityShowContextMenu(node: String) -> Bool
}

public extension IOSAccessibilityElementHost {
    func accessibilityPerformMagicTap(node: String?) -> Bool { false }
    func accessibilityElementDidLoseFocus(node: String) {}
    func accessibilityShowContextMenu(node: String) -> Bool { false }
}

// Share the same Voice Control names, action rotor, values and traits between
// UIKit's flat element API and the table/list containers hosted by RuneIOSView.
private extension IOSAccessibilityElement {
    @MainActor func configure(_ element: UIAccessibilityElement, host: any IOSAccessibilityElementHost) {
        element.accessibilityLabel = label
        element.accessibilityValue = value
        element.accessibilityHint = hint
        element.accessibilityIdentifier = identifier
        element.accessibilityTraits = traits.uiKit
        element.accessibilityUserInputLabels = userInputLabels.isEmpty ? nil : userInputLabels
        let node = nodeID
        var actions = customActions.map { action in
            let id = action.id
            return UIAccessibilityCustomAction(name: action.name) { [weak element, weak host] _ in
                MainActor.assumeIsolated {
                    guard element?.accessibilityContainer != nil else { return false }
                    return host?.accessibilityCustomAction(node: node, actionID: id) ?? false
                }
            }
        }
        if showsContextMenu {
            actions.append(UIAccessibilityCustomAction(name: NSLocalizedString("Show menu", comment: "Accessibility action")) { [weak element, weak host] _ in
                MainActor.assumeIsolated {
                    guard element?.accessibilityContainer != nil else { return false }
                    return host?.accessibilityShowContextMenu(node: node) ?? false
                }
            })
        }
        element.accessibilityCustomActions = actions.isEmpty ? nil : actions
    }
}

/// `RuneAccessibilityElement`: one flat UIKit element configured from an `IOSAccessibilityElement`.
@MainActor
public final class RuneIOSAccessibilityElement: UIAccessibilityElement {
    public let nodeID: String
    public private(set) var descriptor: IOSAccessibilityElement?
    private weak var host: (any IOSAccessibilityElementHost)?

    public init(container: Any, host: any IOSAccessibilityElementHost, nodeID: String) {
        self.nodeID = nodeID
        self.host = host
        super.init(accessibilityContainer: container)
    }

    /// `configure_element`.
    public func configure(_ desc: IOSAccessibilityElement) {
        descriptor = desc
        isAccessibilityElement = true
        accessibilityFrameInContainerSpace = CGRect(x: desc.frame.x, y: desc.frame.y,
                                                    width: desc.frame.width, height: desc.frame.height)
        if let host { desc.configure(self, host: host) }
    }

    fileprivate func detach() {
        host = nil
        descriptor = nil
        accessibilityContainer = nil
        accessibilityCustomActions = nil
    }

    public override func accessibilityActivate() -> Bool {
        guard descriptor?.activatable == true, let host else { return false }
        return host.accessibilityActivate(node: nodeID)
    }

    public override func accessibilityIncrement() {
        guard descriptor?.adjustable == true else { return }
        host?.accessibilityIncrement(node: nodeID)
    }

    public override func accessibilityDecrement() {
        guard descriptor?.adjustable == true else { return }
        host?.accessibilityDecrement(node: nodeID)
    }

    public override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        host?.accessibilityScroll(node: nodeID, rawDirection: direction.rawValue) ?? false
    }

    public override func accessibilityPerformMagicTap() -> Bool {
        host?.accessibilityPerformMagicTap(node: nodeID) ?? false
    }

    public override func accessibilityElementDidLoseFocus() {
        host?.accessibilityElementDidLoseFocus(node: nodeID)
    }

    public override func accessibilityPerformEscape() -> Bool {
        host?.accessibilityPerformEscape() ?? false
    }

    public override func accessibilityElementDidBecomeFocused() {
        host?.accessibilityElementDidBecomeFocused(node: nodeID)
    }
}

/// `IosAccessibilityHost`: per-view UIKit accessibility host for a `Runtime<State>`.
///
/// The owning view forwards `accessibilityElements`, `accessibilityScroll(_:)` and
/// `accessibilityPerformEscape()` here, calls `syncOnFrame()` after every presented frame and
/// returns `false` from `isAccessibilityElement`.
@MainActor
public final class IOSAccessibilityHost<State>: IOSAccessibilityElementHost {
    public let runtime: Runtime<State>
    public private(set) var adapter: IOSAccessibilityAdapter
    public weak var container: UIView?
    /// Wakes the host view so queued requests run on its next turn.
    public var requestFrame: (() -> Void)?
    /// Sends Escape to the app (`send_escape`); returns whether anything took it.
    public var sendEscape: (() -> Bool)?
    /// True while any viewport has active scroll motion (`a11y_scroll_active`). Defaults to
    /// `Runtime.a11yScrollActive`; hosts may override it.
    public var scrollActive: () -> Bool = { false }
    /// Monotonic clock (seconds).
    public var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }

    private var elementsByNode: [TextUTF8Key: UIAccessibilityElement] = [:]
    private var containers: [AccessibilityIdentity: RuneUIAccessibilityElement] = [:]
    private var cachedArray: [UIAccessibilityElement]?
    private var initialFocusPending = false
    private var magicTap = IOSMagicTapRoute()
    private let observers = ObserverTokens()
    private var viewer: IOSLargeContentViewer?
    private var visualTraitsPending = false

    public init(runtime: Runtime<State>, container: UIView) {
        self.runtime = runtime
        self.container = container
        self.adapter = IOSAccessibilityAdapter()
        self.adapter = IOSAccessibilityAdapter { [weak self] in
            Task { @MainActor in self?.requestFrame?() }
        }
        self.scrollActive = { [weak runtime] in runtime?.a11yScrollActive ?? false }
    }

    /// True when VoiceOver or Switch Control is running (`is_assistive_running`).
    public static var isAssistiveRunning: Bool {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    }

    /// Observe assistive technology status and display preferences.
    public func registerObservers() {
        registerObservers(includingDisplayPreferences: true)
    }

    internal func registerObservers(includingDisplayPreferences: Bool) {
        guard observers.tokens.isEmpty else { return }
        let names: [Notification.Name] = [
            UIAccessibility.voiceOverStatusDidChangeNotification,
            UIAccessibility.switchControlStatusDidChangeNotification,
        ]
        for name in names {
            observers.tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.statusChanged() }
            })
        }
        if let container, viewer == nil {
            viewer = IOSLargeContentViewer(view: container, query: { [weak self] point in
                self?.runtime.largeContentAtWindow(point)
            }, activate: { [weak self] node, point in
                guard let self, self.runtime.activateLargeContentNodeWindow(node, point: point) else { return }
                self.requestFrame?()
            })
        }
        // These settings are independent of VoiceOver. Queue a refresh at the
        // next frame so a UIKit callback never mutates a view being built.
        let visual: [Notification.Name] = [
            UIAccessibility.boldTextStatusDidChangeNotification,
            UIAccessibility.buttonShapesEnabledStatusDidChangeNotification,
            UIAccessibility.differentiateWithoutColorDidChangeNotification,
            UIAccessibility.invertColorsStatusDidChangeNotification,
            UILargeContentViewerInteraction.enabledStatusDidChangeNotification,
            UIContentSizeCategory.didChangeNotification,
        ]
        for name in visual {
            observers.tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.visualTraitsPending else { return }
                    self.visualTraitsPending = true
                    self.requestFrame?()
                }
            })
        }
        guard includingDisplayPreferences else { return }
        for name in [UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
                     UIAccessibility.reduceTransparencyStatusDidChangeNotification] {
            observers.tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.adapter.requestSettingsRefresh() }
            })
        }
    }

    /// `dispatch_a11y_status_changed`.
    public func statusChanged() {
        if Self.isAssistiveRunning {
            adapter.activate()
            requestFrame?()
        } else {
            deactivate()
        }
    }

    public func deactivate() {
        magicTap.reset()
        adapter.deactivate()
        for element in elementsByNode.values { (element as? RuneIOSAccessibilityElement)?.detach() }
        for element in containers.values { element.detach() }
        containers.removeAll()
        elementsByNode.removeAll()
        cachedArray = nil
        initialFocusPending = false
    }

    public func resetThrottle() { adapter.resetThrottle() }

    /// Runs queued requests; returns whether any ran (the view should then redraw).
    @discardableResult
    public func receive() -> Bool {
        let refresh = visualTraitsPending
        visualTraitsPending = false
        let changed = refresh && runtime.readAccessibilityVisualTraits()
        return adapter.receive(runtime, at: clock()) || changed
    }

    internal func detachLargeContentViewer() {
        viewer?.detach()
        viewer = nil
    }

    /// UIKit `accessibilityElements` on the host view (`elements_array`).
    public func accessibilityElements() -> [Any] {
        var pending: [IOSAccessibilityNotification] = []
        if !adapter.isActive || cachedArray == nil {
            let sync = adapter.syncImmediate(runtime, at: clock())
            if sync.changed || cachedArray == nil || adapter.hierarchy != nil { rebuildCachedElements() }
            pending = sync.notifications
            // UIKit may query before the first frame. Keep RuneView's initial
            // focused-control handoff out of this potentially reentrant call.
            initialFocusPending = adapter.exportsHierarchy && adapter.elements.contains(where: \.focused)
        }
        let array = cachedArray ?? []
        post(pending)
        return array
    }

    /// End-of-frame sync (`sync_on_frame`); schedules a delayed flush while scrolling.
    public func syncOnFrame() {
        let wasEmpty = cachedArray == nil
        let sync = adapter.syncOnFrame(runtime, now: clock(), scrolling: scrollActive())
        if sync.changed || adapter.hierarchy != nil || (adapter.isActive && cachedArray == nil) { rebuildCachedElements() }
        var notifications = sync.notifications
        if (wasEmpty || initialFocusPending) && !adapter.elements.isEmpty && !notifications.contains(where: {
            if case .announcement = $0 { return false }
            return true
        }) {
            let focus = adapter.exportsHierarchy ? adapter.elements.first(where: \.focused)?.nodeID : nil
            notifications.append(.layoutChanged(focus: focus))
        }
        initialFocusPending = false
        schedule(sync.wakeAfter)
        post(notifications)
    }

    private func syncOnWake(_ attempt: AttemptToken) {
        if receive() { requestFrame?() }
        let sync = adapter.syncOnWake(runtime, attempt: attempt, now: clock(), scrolling: scrollActive())
        if sync.changed || adapter.hierarchy != nil || (adapter.isActive && cachedArray == nil) { rebuildCachedElements() }
        schedule(sync.wakeAfter)
        post(sync.notifications)
    }

    private func schedule(_ wake: (attempt: AttemptToken, delay: Double)?) {
        guard let wake else { return }
        let attempt = wake.attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + wake.delay) { [weak self] in
            MainActor.assumeIsolated { self?.syncOnWake(attempt) }
        }
    }

    private func rebuildCachedElements() {
        guard let container else { return }
        defer {
            if let id = magicTap.voiceOverFocus, elementsByNode[TextUTF8Key(id)] == nil {
                magicTap.voiceOverFocus = nil
            }
        }
        var live: [TextUTF8Key: UIAccessibilityElement] = [:]
        if adapter.exportsHierarchy {
            guard let root = adapter.takeHierarchy() else { return }
            let array = UIKitAccessibilityMapper.updateElements(from: root, container: container, cache: &containers) { [weak self] target, action in
                Task { @MainActor in
                    guard let self, self.adapter.isActive else { return }
                    if self.runtime.accessibilityAction(target, action, at: self.clock()) { self.requestFrame?() }
                }
            }
            for element in containers.values where element.isAccessibilityElement {
                live[TextUTF8Key(element.actionTarget)] = element
            }
            for desc in adapter.elements {
                guard let element = live[TextUTF8Key(desc.nodeID)] as? RuneUIAccessibilityElement else { continue }
                element.iosHost = self
                desc.configure(element, host: self)
            }
            elementsByNode = live
            cachedArray = array
            return
        }
        var array: [RuneIOSAccessibilityElement] = []
        array.reserveCapacity(adapter.elements.count)
        for desc in adapter.elements {
            let key = TextUTF8Key(desc.nodeID)
            let element = elementsByNode[key] as? RuneIOSAccessibilityElement
                ?? RuneIOSAccessibilityElement(container: container, host: self, nodeID: desc.nodeID)
            element.configure(desc)
            live[key] = element
            array.append(element)
        }
        for (key, element) in elementsByNode where live[key] == nil {
            (element as? RuneIOSAccessibilityElement)?.detach()
        }
        elementsByNode = live
        cachedArray = array
    }

    /// Posts notifications in order (`post_notifications`).
    private func post(_ notifications: [IOSAccessibilityNotification]) {
        for note in notifications {
            switch note {
            case .announcement(let text):
                guard !text.isEmpty else { continue }
                UIAccessibility.post(notification: .announcement, argument: text)
            case .layoutChanged(let focus):
                UIAccessibility.post(notification: .layoutChanged, argument: focus.flatMap { elementsByNode[TextUTF8Key($0)] })
            case .screenChanged(let focus):
                UIAccessibility.post(notification: .screenChanged, argument: focus.flatMap { elementsByNode[TextUTF8Key($0)] })
            }
        }
    }

    // MARK: IOSAccessibilityElementHost

    public func accessibilityActivate(node: String) -> Bool {
        guard let request = adapter.activateAction(node) else { return false }
        adapter.queue(request)
        return true
    }

    public func accessibilityIncrement(node: String) {
        if let request = adapter.incrementAction(node) { adapter.queue(request) }
    }

    public func accessibilityDecrement(node: String) {
        if let request = adapter.decrementAction(node) { adapter.queue(request) }
    }

    public func accessibilityShowContextMenu(node: String) -> Bool {
        guard let request = adapter.contextMenu(node) else { return false }
        adapter.queue(request)
        return true
    }

    public func accessibilityCustomAction(node: String, actionID: Int32) -> Bool {
        guard let request = adapter.customAction(node, actionID: actionID) else { return false }
        adapter.queue(request)
        return true
    }

    public func accessibilityPerformMagicTap(node: String?) -> Bool {
        guard container != nil, magicTap.begin(target: node) else { return false }
        let target = node ?? magicTap.voiceOverFocus
        let handled = target.map { runtime.performMagicTapNode($0) } ?? runtime.performMagicTap()
        if handled {
            requestFrame?()
        } else if node != nil {
            let token = magicTap.markDeclined()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.magicTap.clearDecline(token) }
            }
        }
        return handled
    }

    public func accessibilityElementDidLoseFocus(node: String) {
        magicTap.lostFocus(node)
    }

    public func accessibilityElementDidBecomeFocused(node: String) {
        magicTap.voiceOverFocus = node
        for request in adapter.focusActions(node) { adapter.queue(request) }
    }

    /// `dispatch_a11y_scroll`: `node` is nil when UIKit scrolls the host view itself.
    public func accessibilityScroll(node: String?, rawDirection: Int) -> Bool {
        guard let request = adapter.scrollAction(node, rawDirection: rawDirection) else { return false }
        adapter.queue(request)
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }

    /// `dispatch_a11y_escape`: a modal always consumes the gesture.
    public func accessibilityPerformEscape() -> Bool {
        let hadModal = adapter.hasModal
        let sent = sendEscape?() ?? false
        if sent { requestFrame?() }
        return hadModal || sent
    }
}

/// Notification-center tokens removed when the owning host goes away.
private final class ObserverTokens: @unchecked Sendable {
    var tokens: [any NSObjectProtocol] = []
    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
}
#endif
