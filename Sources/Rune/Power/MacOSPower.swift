import Foundation
#if os(macOS)
import AppKit
import CoreGraphics

// MARK: - macOS Power & Screen-Lock Observer (`crates/rune/src/power/macos.rs`)

/// Active macOS workspace and distributed notification observers for system sleep, wake, and
/// screen lock transitions (`power::macos::MacPowerWatch`).
internal final class MacPowerWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var wakeState: MacWakeState = .awake
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var stopped: Bool = false

    @MainActor
    init?(emit: @escaping @Sendable (PowerEvent) -> Void) {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()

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
        for (name, signal) in distPairs {
            let token = distributedCenter.addObserver(forName: name, object: nil, queue: nil) { _ in
                handleSignal(signal)
            }
            distributedTokens.append(token)
        }

        if workspaceTokens.isEmpty && distributedTokens.isEmpty {
            return nil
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
        let removeAll: @Sendable () -> Void = {
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            let distributedCenter = DistributedNotificationCenter.default()
            for token in ws { workspaceCenter.removeObserver(token) }
            for token in dist { distributedCenter.removeObserver(token) }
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
