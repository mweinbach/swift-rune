// crates/rune/src/platform/macos/launch.rs
import Foundation

extension MacOSLaunchPolicy {
    static let foregroundTaskRole: Int32 = 1
    static let defaultTaskRole: Int32 = 7

    static func raises(role: Int32?, takesActivation: Bool) -> Bool {
        takesActivation && role == defaultTaskRole
    }

    static func givesBack(from previous: Int32, active: Bool, current: Int32?) -> Int32? {
        !active && current == foregroundTaskRole ? previous : nil
    }

    static func ignoresSavedWindows(env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        env["RUNE_APPKIT_RESTORES"] == nil
    }

    static func waitsForMenu(activation: MacOSLaunchActivation,
                             env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        activation.policy == .regular && env["RUNE_MENU_BEFORE_WINDOW"] == nil
    }
}

struct MacOSLaunchSchedule: Equatable, Sendable {
    let parallel: Bool
    let promote: Bool

    init?(isBundled: Bool, takesActivation: Bool, graphic: Bool, warmLaunch: Bool,
          plainEnv: Bool, parallelEnv: Bool, checkSession: () -> Bool) {
        parallel = graphic && MacOSLaunchPolicy.shouldParallelLaunchFor(
            isBundled: isBundled, plainEnv: plainEnv, parallelEnv: parallelEnv, warmLaunch: warmLaunch
        )
        // A graphical audit session already proves access. Only a process
        // without that confirmation needs a synchronous WindowServer probe.
        guard graphic || checkSession() else { return nil }
        promote = graphic && MacOSLaunchPolicy.shouldPromoteForeground(
            isBundled: isBundled, takesActivation: takesActivation
        )
    }
}

/// The task and thread may independently admit a promotion. Retain only
/// successfully changed values so a later AppKit policy change wins.
struct MacOSLaunchPromotion: Equatable, Sendable {
    struct QoS: Equatable, Sendable {
        static let standard = Self(level: 0x15, relative: 0)
        static let interactive = Self(level: 0x21, relative: 0)

        let level: UInt32
        let relative: Int32

        init(level: UInt32, relative: Int32) {
            self.level = level == 0 ? 0x15 : level
            self.relative = level == 0 ? 0 : max(-15, min(0, relative))
        }
    }

    private(set) var role: Int32?
    private(set) var qos: QoS?

    var raised: Bool { role != nil || qos != nil }

    static func promote(
        currentQoS: QoS, setQoS: (QoS) -> Bool,
        currentRole: () -> Int32, setRole: (Int32) -> Bool
    ) -> Self {
        var previous = Self()
        if currentQoS.level != QoS.interactive.level && setQoS(.interactive) {
            previous.qos = currentQoS
        }
        let role = currentRole()
        if MacOSLaunchPolicy.raises(role: role, takesActivation: true),
           setRole(MacOSLaunchPolicy.foregroundTaskRole) {
            previous.role = role
        }
        return previous
    }

    func restore(
        active: Bool, currentRole: () -> Int32, setRole: (Int32) -> Bool,
        currentQoS: () -> QoS, setQoS: (QoS) -> Bool
    ) {
        guard !active else { return }
        if let role, let target = MacOSLaunchPolicy.givesBack(from: role, active: false, current: currentRole()) {
            _ = setRole(target)
        }
        if let qos, currentQoS().level == QoS.interactive.level {
            _ = setQoS(qos)
        }
    }
}

/// One state per native window. Hidden and unrenderable windows finish
/// installation on their initial turn. A later first present still flushes.
struct MacOSWindowSetup {
    private(set) var awaitsPresentation = true
    private(set) var needsServices = true

    mutating func advance(presented: Bool) -> (flush: Bool, install: Bool) {
        let effects = (presented && awaitsPresentation, needsServices)
        if presented { awaitsPresentation = false }
        needsServices = false
        return effects
    }
}

/// Shared by explicit early promotion and normal event-loop startup. A
/// caller running off the main thread must never consume the one opportunity.
struct MacOSLaunchPromotionGate {
    private(set) var attempted = false
    private var restoreFrom: MacOSLaunchPromotion?

    mutating func request(eligible: Bool, mainThread: Bool, promote: () -> MacOSLaunchPromotion) {
        guard eligible, mainThread, !attempted else { return }
        attempted = true
        let result = promote()
        if result.raised { restoreFrom = result }
    }

    /// Even a launch that subsequently opts out of activation needs to
    /// balance an early request made before the app policy was available.
    mutating func takeForSettlement() -> MacOSLaunchPromotion? {
        defer { restoreFrom = nil }
        return restoreFrom
    }
}

/// Call at the start of `main` to request foreground scheduling for a bundled
/// macOS app during launch. Safe to repeat. Has no effect off the main thread,
/// on other platforms, for non-graphical sessions or for RUNE_OPEN_INACTIVE.
public func promoteLaunchQoS() {
    #if os(macOS)
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { MacOSLaunch.promoteEarly() }
    #endif
}

/// Swift spelling corresponding to `promote_launch_qos`.
public func promoteLaunchQos() { promoteLaunchQoS() }

#if os(macOS)
import AppKit
import CoreGraphics
import CoreText
import CRuneAppKit

/// The same check applies on the plain startup path and on a bundled
/// application's opt-in parallel path. Check before requesting NSApplication
/// so a process without a GUI login never blocks in AppKit initialization.
@MainActor
final class MacOSLaunch {
    private struct NoSession: LocalizedError, CustomStringConvertible {
        var description: String { "event loop: no window server session (no one is logged in to this Mac)" }
        var errorDescription: String? { description }
    }

    private final class SessionProbe: @unchecked Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private var available = false

        init() {
            DispatchQueue.global(qos: .userInteractive).async { [self] in
                available = rune_app_has_window_server_session() != 0
                ready.signal()
            }
        }

        func check() throws {
            ready.wait()
            guard available else { throw NoSession() }
        }
    }

    private static var promotion = MacOSLaunchPromotionGate()

    static func promoteEarly() {
        guard !promotion.attempted,
              ProcessInfo.processInfo.environment["RUNE_OPEN_INACTIVE"] == nil,
              MacOSLaunchPolicy.isCurrentProcessBundled(),
              rune_app_has_graphic_access() != 0 else { return }
        requestPromotion()
    }

    private static func requestPromotion() {
        promotion.request(eligible: true, mainThread: Thread.isMainThread) {
            MacOSLaunchPromotion.promote(
                currentQoS: threadQoS(), setQoS: setThreadQoS,
                currentRole: rune_app_current_task_role, setRole: { rune_app_set_task_role($0) != 0 }
            )
        }
    }

    private var probe: SessionProbe?
    private var raisedFrom: MacOSLaunchPromotion?
    private var observer: NSObjectProtocol?

    init(config: DesktopLaunchConfig, activation: MacOSLaunchActivation) throws {
        let env = ProcessInfo.processInfo.environment
        if MacOSLaunchPolicy.ignoresSavedWindows(env: env) {
            // A registered default leaves command-line and user preferences in charge.
            UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        }
        guard let schedule = MacOSLaunchSchedule(
            isBundled: MacOSLaunchPolicy.isCurrentProcessBundled(),
            takesActivation: !activation.inactive, graphic: rune_app_has_graphic_access() != 0,
            warmLaunch: config.macOSWarmLaunch,
            plainEnv: env[MacOSLaunchPolicy.plainLaunchEnvVar] != nil,
            parallelEnv: env[MacOSLaunchPolicy.parallelLaunchEnvVar] != nil,
            checkSession: { rune_app_has_window_server_session() != 0 }
        ) else { throw NoSession() }
        if schedule.parallel { probe = SessionProbe() }
        if schedule.promote { Self.requestPromotion() }
        if let previous = Self.promotion.takeForSettlement() {
            raisedFrom = previous
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.settle() }
            }
        }
        guard schedule.parallel else { return }
        let workers = DispatchQueue.global(qos: .userInteractive)
        workers.async { _ = CGMainDisplayID() }
        workers.async { rune_app_warm_symbol_images() }
        workers.async { _ = CTFontCreateUIFontForLanguage(.system, 13, nil) }
        prewarmSystemFonts()
    }

    func application() throws -> NSApplication {
        try probe?.check()
        probe = nil
        let app = NSApplication.shared
        if NSRunningApplication.current.isFinishedLaunching { settle() }
        return app
    }

    private func settle() {
        guard let previous = raisedFrom else { return }
        raisedFrom = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            Self.restore(previous, active: NSRunningApplication.current.isActive)
        }
    }

    /// Balance an early failure before AppKit could finish its launch.
    func finish() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let previous = raisedFrom {
            raisedFrom = nil
            Self.restore(previous, active: probe == nil && NSRunningApplication.current.isActive)
        }
    }

    private static func threadQoS() -> MacOSLaunchPromotion.QoS {
        var relative: Int32 = 0
        let level = rune_app_current_thread_qos(&relative)
        return .init(level: level, relative: relative)
    }

    private static func setThreadQoS(_ qos: MacOSLaunchPromotion.QoS) -> Bool {
        rune_app_set_thread_qos(qos.level, qos.relative) != 0
    }

    private static func restore(_ previous: MacOSLaunchPromotion, active: Bool) {
        previous.restore(
            active: active,
            currentRole: rune_app_current_task_role, setRole: { rune_app_set_task_role($0) != 0 },
            currentQoS: threadQoS, setQoS: setThreadQoS
        )
    }
}
#endif
