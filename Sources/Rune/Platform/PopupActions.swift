import Foundation
import RuneMotion

public struct PopupAction: Sendable, Equatable {
    public let popupId: PopupId
    public let id: String
    public let payload: String?

    public init(popupId: PopupId, id: String, payload: String? = nil) {
        self.popupId = popupId
        self.id = id
        self.payload = payload
    }
}

/// Shared by each popup runtime. A sender can outlive the popup, so the queue
/// never owns its parent host or a native surface.
final class PopupActionQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [PopupAction] = []
    private var configurations: [PopupId: PopupConfiguration] = [:]
    let wake = Waker()

    func configure(_ id: PopupId, _ configuration: PopupConfiguration?) {
        lock.withLock { configurations[id] = configuration }
    }

    func configuration(_ id: PopupId) -> PopupConfiguration? {
        lock.withLock { configurations[id] }
    }

    func append(_ action: PopupAction) {
        lock.withLock {
            if actions.count >= 256 { actions.removeFirst() }
            actions.append(action)
        }
        wake.wake()
    }

    func drain() -> [PopupAction] {
        lock.withLock {
            let result = actions
            actions = []
            return result
        }
    }
    var hasPending: Bool { lock.withLock { !actions.isEmpty } }
}

/// Pass a handler to `El.onPressTxAny` for a state-independent action.
public struct PopupActionSender: Sendable {
    public let popupId: PopupId
    let queue: PopupActionQueue

    public func emit(_ id: String, payload: String? = nil) {
        queue.append(PopupAction(popupId: popupId, id: id, payload: payload))
    }

    public func emitAndDismiss(_ id: String, payload: String? = nil, tx: inout Tx) {
        emit(id, payload: payload)
        tx.closeWindow()
    }

    public func onPress(_ id: String, payload: String? = nil) -> (inout Tx) -> Void {
        { _ in emit(id, payload: payload) }
    }

    public func onPressDismiss(_ id: String, payload: String? = nil) -> (inout Tx) -> Void {
        { tx in emitAndDismiss(id, payload: payload, tx: &tx) }
    }

    public func dismissHandler() -> (inout Tx) -> Void { { $0.closeWindow() } }

    func context(viewport: Vec2, scale: Float) -> PopupContext {
        let geometry = queue.configuration(popupId)
        return PopupContext(rect: geometry?.rect ?? .fromXYWH(0, 0, viewport.x, viewport.y),
                            scaleFactor: geometry?.scale ?? scale, sender: self)
    }
}

public struct PopupContext: Sendable {
    public var popupId: PopupId { sender.popupId }
    public let rect: MotionRect
    public let scaleFactor: Float
    public let sender: PopupActionSender

    public func emit(_ id: String, payload: String? = nil) {
        sender.emit(id, payload: payload)
    }

    public func emitAndDismiss(_ id: String, payload: String? = nil, tx: inout Tx) {
        sender.emitAndDismiss(id, payload: payload, tx: &tx)
    }
}

extension PopupHost {
    public func actionSender(_ id: PopupId) -> PopupActionSender? {
        guard state(id)?.isOpen == true else { return nil }
        return PopupActionSender(popupId: id, queue: actions)
    }

    public var hasPendingActions: Bool { actions.hasPending }
    public func drainActions() -> [PopupAction] { actions.drain() }

    private func outcome<State>(_ spec: PopupSpec, make: (PopupActionSender) -> AppSpec<State>) -> PopupOutcome {
        do {
            let id = try openContent(spec, make: make)
            guard let handle = handle(id) else { return .fallbackInWindow(.surfaceFailed) }
            return .native(handle)
        } catch let reason as PopupFallbackReason {
            return .fallbackInWindow(reason)
        } catch {
            return .fallbackInWindow(.backendError)
        }
    }

    /// Prepare an empty runtime for a later `setContent` or `setInteractiveBuilder`.
    public func open(_ spec: PopupSpec) -> PopupOutcome {
        openInteractive(spec) { _ in el() }
    }

    public func openWith(_ spec: PopupSpec, builder: @escaping (MotionRect, Float) -> El<Void>) -> PopupOutcome {
        openInteractive(spec) { builder($0.rect, $0.scaleFactor) }
    }

    public func openInteractive(_ spec: PopupSpec, builder: @escaping (PopupContext) -> El<Void>) -> PopupOutcome {
        outcome(spec) { sender in
            AppSpec(title: sender.popupId.description, size: spec.placement.size, state: ()) { _, cx in
                builder(sender.context(viewport: cx.viewport, scale: cx.pixelScale))
            }
        }
    }

    public func openStateful<State>(_ spec: PopupSpec, makeState: @escaping (PopupActionSender) -> State,
                                    view: @escaping (State, inout Cx<State>) -> El<State>) -> PopupOutcome {
        outcome(spec) { sender in
            AppSpec(title: sender.popupId.description, size: spec.placement.size, state: makeState(sender), view: view)
        }
    }

    @discardableResult
    public func updatePopupState<State>(_ id: PopupId, _ update: (inout State) -> Void) -> Bool {
        guard let surface = surface(id), let runtime = surface.runtimeObject as? Runtime<State> else { return false }
        runtime.update { state, _ in update(&state) }
        return requestRedraw(id)
    }

    @discardableResult
    public func setContent(_ id: PopupId, content: El<Void>) -> Bool {
        setInteractiveBuilder(id) { _ in content }
    }

    @discardableResult
    public func setContentBuilder(_ id: PopupId, builder: @escaping (MotionRect, Float) -> El<Void>) -> Bool {
        setInteractiveBuilder(id) { builder($0.rect, $0.scaleFactor) }
    }

    @discardableResult
    public func setInteractiveBuilder(_ id: PopupId, builder: @escaping (PopupContext) -> El<Void>) -> Bool {
        guard let sender = actionSender(id), let runtime = surface(id)?.runtimeObject as? Runtime<Void> else { return false }
        runtime.view = { _, cx in
            builder(sender.context(viewport: cx.viewport, scale: cx.pixelScale))
        }
        return requestRedraw(id)
    }
}
