import Foundation
#if os(macOS)
import AppKit
import CoreGraphics

// MARK: - macOS Power & Screen-Lock Observer (`crates/rune/src/power/macos.rs`)

/// Active macOS workspace and distributed notification observers for system sleep, wake, and
/// screen lock and Fast User Switching (`power::macos::MacPowerWatch`).
internal final class MacPowerWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let workspaceCenter: NotificationCenter
    private let distributedCenter: DistributedNotificationCenter?
    private var wakeState: MacWakeState = .awake
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var stopped: Bool = false

    @MainActor
    convenience init?(emit: @escaping @Sendable (PowerEvent) -> Void) {
        self.init(workspaceCenter: NSWorkspace.shared.notificationCenter,
                  distributedCenter: .default(), emit: emit)
    }

    @MainActor
    init?(workspaceCenter: NotificationCenter, distributedCenter: DistributedNotificationCenter?,
          emit: @escaping @Sendable (PowerEvent) -> Void) {
        self.workspaceCenter = workspaceCenter
        self.distributedCenter = distributedCenter

        let handleSignal: @Sendable (MacPowerSignal) -> Void = { [weak self] signal in
            guard let self else { return }
            let event: PowerEvent? = self.lock.withLock {
                guard !self.stopped else { return nil }
                return stepMacPower(state: &self.wakeState, signal: signal)
            }
            if let event {
                emit(event)
            }
        }

        let wsPairs: [(Notification.Name, @Sendable () -> MacPowerSignal)] = [
            (NSWorkspace.willSleepNotification, { .willSleep }),
            (NSWorkspace.didWakeNotification, { .didWake(displayAsleep: Self.isMainDisplayAsleep()) }),
            (NSWorkspace.screensDidWakeNotification, { .screensDidWake }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { .sessionActive }),
            (NSWorkspace.sessionDidResignActiveNotification, { .sessionInactive }),
        ]
        for (name, signalProvider) in wsPairs {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { _ in
                handleSignal(signalProvider())
            }
            workspaceTokens.append(token)
        }

        let distPairs: [(Notification.Name, MacPowerSignal)] = [
            (Notification.Name("com.apple.screenIsLocked"), .screenLocked),
            (Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked),
        ]
        if let distributedCenter {
            for (name, signal) in distPairs {
                let token = distributedCenter.addObserver(forName: name, object: nil, queue: nil) { _ in
                    handleSignal(signal)
                }
                distributedTokens.append(token)
            }
        }
    }

    static func isMainDisplayAsleep() -> Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    func stop() {
        let (wsTokens, distTokens) = lock.withLock { () -> ([NSObjectProtocol], [NSObjectProtocol]) in
            if stopped { return ([], []) }
            stopped = true
            let ws = workspaceTokens
            let dist = distributedTokens
            workspaceTokens.removeAll()
            distributedTokens.removeAll()
            return (ws, dist)
        }
        guard !wsTokens.isEmpty || !distTokens.isEmpty else { return }
        nonisolated(unsafe) let ws = wsTokens
        nonisolated(unsafe) let dist = distTokens
        let workspace = workspaceCenter
        nonisolated(unsafe) let distributed = distributedCenter
        let removeAll: @Sendable () -> Void = {
            for token in ws { workspace.removeObserver(token) }
            for token in dist { distributed?.removeObserver(token) }
        }
        if Thread.isMainThread {
            removeAll()
        } else {
            DispatchQueue.main.async(execute: removeAll)
        }
    }

    deinit {
        stop()
    }
}
#endif
