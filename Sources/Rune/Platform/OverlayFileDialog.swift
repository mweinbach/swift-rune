// crates/rune/src/overlay/file_dialog.rs, file_dialog/presenter.rs (#6542)
import Foundation

/// Visibility owned by a file dialog is separate from an explicit hide. In
/// particular, closing an already suspended overlay cancels its restoration.
enum OverlayDialogSuspension: Equatable {
    case idle, suspended

    enum Event {
        case sync(active: Bool, policy: Bool, shown: Bool)
        case policyChanged(active: Bool, policy: Bool, shown: Bool)
        case explicitShow(active: Bool, policy: Bool)
        case explicitHide
    }

    enum Effect { case suspendHide, restoreShow, showNow }

    mutating func step(_ event: Event) -> Effect? {
        switch event {
        case let .sync(active, policy, shown), let .policyChanged(active, policy, shown):
            if active && policy {
                guard shown else { return nil }
                self = .suspended
                return .suspendHide
            }
            guard self == .suspended else { return nil }
            self = .idle
            return .restoreShow
        case let .explicitShow(active, policy):
            self = active && policy ? .suspended : .idle
            return self == .idle ? .showNow : nil
        case .explicitHide:
            self = .idle
            return nil
        }
    }
}

extension OverlaySpec {
    /// Temporarily hide this panel while any window or overlay has a file picker open.
    public func suspendDuringFileDialog(_ enabled: Bool) -> Self {
        var copy = self
        copy.suspendForFileDialog = enabled
        return copy
    }
}

extension ConfiguredOverlay {
    /// A suspended overlay can finish the dialog it opened itself.
    public func suspendDuringFileDialog(_ enabled: Bool) -> Self {
        var copy = self
        copy.spec = spec.suspendDuringFileDialog(enabled)
        return copy
    }
}

/// Native presenters register their lifetime, including during cancellation.
/// Each overlay reconciles on its normal thread. A worker never drives another
/// window or calls a user callback while holding the activity lock.
final class DesktopDialogActivity: @unchecked Sendable {
    static let shared = DesktopDialogActivity()

    private let lock = NSLock()
    private var active = Set<UUID>()
    private var watches = [UUID: Waker]()
    var isActive: Bool { lock.withLock { !active.isEmpty } }

    final class Ticket: @unchecked Sendable {
        private let registry: DesktopDialogActivity
        private let id = UUID()
        init(_ registry: DesktopDialogActivity = .shared) {
            self.registry = registry
            registry.update(id, active: true)
        }
        func end() { registry.update(id, active: false) }
        deinit { end() }
    }

    final class Watch {
        private let registry: DesktopDialogActivity
        private let id = UUID()
        init(_ registry: DesktopDialogActivity, wake: Waker) {
            self.registry = registry
            registry.lock.withLock { registry.watches[id] = wake }
        }
        deinit { registry.lock.withLock { registry.watches[id] = nil } }
    }

    private func update(_ id: UUID, active value: Bool) {
        let targets: [Waker] = lock.withLock {
            let wasIdle = active.isEmpty
            if value { active.insert(id) } else { active.remove(id) }
            return wasIdle != active.isEmpty ? Array(watches.values) : []
        }
        for target in targets { target.wake() }
    }
}

/// One standalone operation per overlay. A completion retains only its mailbox
/// and wake handle. An old or cancelled completion cannot answer a later request.
final class OverlayFileDialogs {
    static let hiddenReason = "cannot open a file dialog while the overlay is hidden"
    typealias Answer = @Sendable (RuntimeFileDialogResult) -> Void
    typealias Cancel = @Sendable () -> Void
    typealias Present = @MainActor (FileDialogPending, @escaping Answer) -> Cancel

    private final class Mailbox: @unchecked Sendable {
        let pending: FileDialogPending
        let wake: Waker
        private let lock = NSLock()
        private var answer: RuntimeFileDialogResult?
        init(_ request: FileDialogPending, wake: Waker) {
            pending = request
            self.wake = wake
        }
        func offer(_ result: RuntimeFileDialogResult) {
            let first = lock.withLock {
                guard answer == nil else { return false }
                answer = result
                return true
            }
            if first { wake.wake() }
        }
        var result: RuntimeFileDialogResult? { lock.withLock { answer } }
    }

    var policy: Bool?
    var suspension = OverlayDialogSuspension.idle
    var activity = DesktopDialogActivity.shared
    var watch: DesktopDialogActivity.Watch?
    private var ticket: DesktopDialogActivity.Ticket?
    private var mailbox: Mailbox?
    var awaitingDelivery: (FileDialogPending, RuntimeFileDialogResult)?
    private var dismiss: Cancel?
    var active: Bool { ticket != nil }
    var suspended: Bool { suspension == .suspended }
    var needsService: Bool { active || suspended || (policy == true && activity.isActive) }
    #if os(macOS) || os(Windows) || os(Linux)
    weak var inspector: InspectionWindow?
    #endif

    func virtual(_ requested: Bool) {
        if requested {
            if ticket == nil { ticket = .init(activity) }
        } else if mailbox == nil { ticket = nil }
    }

    /// Synthetic answers must cross the same visibility barrier as native
    /// answers. In particular, the Swift openFiles callback runs synchronously
    /// when resolved, so keep it pending until the host restores the panel.
    func answerFromInspector<State>(_ urls: [URL]?, on runtime: Runtime<State>) -> Bool {
        guard awaitingDelivery == nil,
              let pending = mailbox?.pending ?? runtime.takeHostedFileDialog(at: runtime.currentTime) else {
            return false
        }
        awaitingDelivery = (pending, .success(.urls(urls)))
        dismissPresenter()
        runtime.releaseInputHold()
        return true
    }

    @MainActor func open(_ pending: FileDialogPending, wake: Waker, present: Present) {
        guard mailbox == nil else { return }
        let current = Mailbox(pending, wake: wake)
        mailbox = current
        ticket = .init(activity)
        let cancel = present(pending) { [weak current] result in current?.offer(result) }
        // Opening an AppKit panel can run nested application events.
        if current === mailbox { dismiss = cancel } else { cancel() }
    }

    func takeAnswer() -> (FileDialogPending, RuntimeFileDialogResult)? {
        guard let current = mailbox, let answer = current.result else { return nil }
        mailbox = nil
        dismiss = nil
        ticket = nil
        return (current.pending, answer)
    }

    /// A result already accepted on the host thread waits for restoration
    /// before its callback runs. Teardown drains that result unchanged and
    /// cancels only operations that have not been answered yet.
    func cancel<State>(on runtime: Runtime<State>) {
        let accepted = awaitingDelivery
        awaitingDelivery = nil
        dismissPresenter()
        if let (pending, result) = accepted {
            runtime.answerHostedFileDialog(pending, result, at: runtime.currentTime)
        }
        runtime.cancelFileDialogs(at: runtime.currentTime)
    }

    private func dismissPresenter() {
        let action = dismiss
        mailbox = nil
        dismiss = nil
        action?()
        ticket = nil
    }

    deinit { dismissPresenter() }

    @MainActor static func present(_ pending: FileDialogPending, answer: @escaping Answer) -> Cancel {
        #if os(macOS)
        let presenter = MacOSFileDialogPresenter()
        presenter.presentHosted(pending, in: nil, standalone: true) { answer($0) }
        return {
            if Thread.isMainThread { MainActor.assumeIsolated { presenter.cancel() } }
            else { DispatchQueue.main.async { presenter.cancel() } }
        }
        #elseif os(Linux) || os(Windows)
        return DesktopFileDialogPresenter.presentStandalone(pending, answer: answer)
        #else
        answer(.failure(FileDialogError("native file dialogs are unsupported on this platform")))
        return {}
        #endif
    }
}
