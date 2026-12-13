import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if os(macOS)
import AppKit
#endif

// =============================================================================
// macOS Launch Policy & Deferred App Icon Application
// (`platform/macos/launch_policy.rs`, `platform/app_icon.rs`,
//  `platform/app_icon/mac.rs`, commit `5bcecda42`)
// =============================================================================

/// Process launch policy is read before windows begin accepting messages.
/// A factory launch only knows RunOptions at this point. An app launch can
/// inspect its nested visible windows and prewarmed overlays without running them.
struct DesktopLaunchConfig: Equatable {
    let accessory: Bool
    let openInactive: Bool
    let opensAtLaunch: Bool
    let prewarm: Bool

    var macOSWarmLaunch: Bool { opensAtLaunch && !accessory }

    init<State>(app: App<State>) {
        accessory = app.isAccessory || app.runOptions.accessory
        openInactive = app.isOpenInactive
        opensAtLaunch = app.opensAtLaunch
        #if canImport(Metal)
        prewarm = opensAtLaunch && app.externalGpuValue == nil
        #else
        prewarm = opensAtLaunch
        #endif
    }

    init(options: RunOptions) {
        self.init(options: options, prewarmHandled: false)
    }

    init(options: RunOptions, prewarmHandled: Bool) {
        accessory = options.accessory
        openInactive = false
        opensAtLaunch = !accessory
        prewarm = opensAtLaunch && !prewarmHandled
    }

    func activation(inspectBackground: Bool, env: [String: String] = ProcessInfo.processInfo.environment)
        -> MacOSLaunchActivation {
        MacOSLaunchActivation(
            accessory: accessory,
            openInactive: OpenInactiveLaunch.openInactive(app: openInactive, env: env),
            inspectBackground: inspectBackground)
    }
}

struct MacOSLaunchActivation: Equatable {
    enum Policy: Equatable { case regular, accessory, prohibited }
    let policy: Policy
    let inactive: Bool

    init(accessory: Bool, openInactive: Bool, inspectBackground: Bool) {
        policy = inspectBackground ? .prohibited : accessory ? .accessory : .regular
        inactive = accessory || openInactive || inspectBackground
    }

    #if os(macOS)
    var activationPolicy: NSApplication.ActivationPolicy {
        switch policy {
        case .regular: .regular
        case .accessory: .accessory
        case .prohibited: .prohibited
        }
    }
    #endif
}

/// Pure macOS launch-policy decisions: `.app` bundle detection from an executable path and
/// whether pre-`NSApplication.shared` parallel launch warm-up may run.
public enum MacOSLaunchPolicy {
    /// Environment variable that forces the plain main-thread launch path even for `.app` bundles.
    public static let plainLaunchEnvVar = "RUNE_LAUNCH_PLAIN"
    /// Environment variable opting bundled `.app` launches back into parallel warm-up (`657ec3e90`).
    public static let parallelLaunchEnvVar = "RUNE_LAUNCH_PARALLEL"
    /// Environment variable that always keeps first-window creation after `finishLaunching`.
    public static let windowAfterLaunchEnvVar = "RUNE_WINDOW_AFTER_LAUNCH"
    /// Environment variable opting back into first-window creation before `finishLaunching`.
    public static let windowBeforeLaunchEnvVar = "RUNE_WINDOW_BEFORE_LAUNCH"

    /// Returns the `.app` bundle path an executable at `<bundle>.app/Contents/MacOS/<exe>` belongs
    /// to, or `nil` for bare executables and malformed paths.
    ///
    /// Inspects `executablePath` lexically without dereferencing symlinks, matches `.app`
    /// case-insensitively (for APFS/HFS+ volumes), preserves non-ASCII paths, and rejects a
    /// bare dotfile named `".app"`.
    public static func bundlePath(forExecutable executablePath: String) -> String? {
        var trimmed = executablePath
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty, trimmed != "/" else { return nil }

        guard let (macosDir, exeName) = splitParentAndName(trimmed),
              !exeName.isEmpty, exeName != ".", exeName != ".."
        else {
            return nil
        }

        guard let (contentsDir, macosName) = splitParentAndName(macosDir),
              macosName == "MacOS"
        else {
            return nil
        }

        guard let (bundleDir, contentsName) = splitParentAndName(contentsDir),
              contentsName == "Contents"
        else {
            return nil
        }

        let bundleName: String
        if let (_, name) = splitParentAndName(bundleDir) {
            bundleName = name
        } else {
            bundleName = bundleDir
        }

        // Match Rust `Path::extension`: a leading dot with no stem (e.g. `/.app`) has no extension.
        guard let dot = bundleName.lastIndex(of: "."),
              dot != bundleName.startIndex
        else {
            return nil
        }
        let ext = bundleName[bundleName.index(after: dot)...]
        guard ext.count == 3, ext.lowercased() == "app" else {
            return nil
        }
        return bundleDir
    }

    /// URL convenience wrapper around `bundlePath(forExecutable:)`.
    public static func bundleURL(forExecutable executableURL: URL) -> URL? {
        guard let bundle = bundlePath(forExecutable: executableURL.path) else {
            return nil
        }
        return URL(fileURLWithPath: bundle)
    }

    /// Whether pre-`NSApplication.shared` parallel launch work (background
    /// CoreGraphics/AppKit/CoreText warm-up threads) should run
    /// (`launch_policy::should_parallel_launch`, `657ec3e90`).
    ///
    /// Plain main-thread launch is the default for **both** bundled `.app` apps and bare
    /// executables: racing `CGMainDisplayID`, `NSImage(systemSymbolName:)`,
    /// and `CTFontCreateUIFontForLanguage` with `NSApplication.shared` can
    /// permanently break Dock communication on macOS 27 (generic Dock icons on bare executables,
    /// "Application Not Responding" with missing `applicationDockMenu:` items on bundled apps).
    ///
    /// - `plainEnv` (`RUNE_LAUNCH_PLAIN` set) always forces the plain main-thread path.
    /// - `parallelEnv` (`RUNE_LAUNCH_PARALLEL` set) explicitly opts bundled `.app` launches back
    ///   into parallel warm-up for benchmarking or bisection; bare executables always stay plain.
    public static func shouldParallelLaunch(
        isBundled: Bool,
        plainEnv: Bool,
        parallelEnv: Bool
    ) -> Bool {
        !plainEnv && parallelEnv && isBundled
    }

    /// Parallel work only pays for itself when a regular app opens a launch surface.
    public static func shouldParallelLaunchFor(
        isBundled: Bool, plainEnv: Bool, parallelEnv: Bool, warmLaunch: Bool
    ) -> Bool {
        warmLaunch && shouldParallelLaunch(isBundled: isBundled, plainEnv: plainEnv, parallelEnv: parallelEnv)
    }

    /// Foreground scheduling uses only pthread and Mach calls and is safe
    /// on the default main-thread launch path after session validation.
    public static func shouldPromoteForeground(isBundled: Bool, takesActivation: Bool) -> Bool {
        isBundled && takesActivation
    }

    /// Pre-`657ec3e90` signature kept for source compatibility. `hasAppIcon` never mattered;
    /// without `RUNE_LAUNCH_PARALLEL` this now always selects the plain path.
    public static func shouldParallelLaunch(
        isBundled: Bool,
        hasAppIcon: Bool,
        plainEnv: Bool
    ) -> Bool {
        _ = hasAppIcon
        return shouldParallelLaunch(isBundled: isBundled, plainEnv: plainEnv, parallelEnv: false)
    }

    /// Whether the first window is created/shown inside `applicationWillFinishLaunching:` (or,
    /// in this AppKit host, before `NSApplication.run()`) instead of waiting for
    /// `applicationDidFinishLaunching:` (`launch_policy::should_init_before_finish_launching`,
    /// `657ec3e90`).
    ///
    /// Waiting for `applicationDidFinishLaunching:` is the default so the first window, Metal
    /// surface, Core Animation flush, and delegate hooks begin only after
    /// `-[NSApplication finishLaunching]` completes Launch Services and Dock handoff.
    ///
    /// - Accessory apps never initialize before `finishLaunching`.
    /// - `afterLaunchEnv` (`RUNE_WINDOW_AFTER_LAUNCH` set) always keeps post-launch init.
    /// - `beforeLaunchEnv` (`RUNE_WINDOW_BEFORE_LAUNCH` set) opts non-accessory launches back
    ///   into early init for benchmarking or bisection.
    public static func shouldInitBeforeFinishLaunching(
        accessory: Bool,
        afterLaunchEnv: Bool,
        beforeLaunchEnv: Bool
    ) -> Bool {
        !accessory && !afterLaunchEnv && beforeLaunchEnv
    }

    /// Returns whether the current process executable resides inside a `<name>.app/Contents/MacOS/`
    /// bundle (`quit/relaunch.rs::bundled`).
    public static func isCurrentProcessBundled() -> Bool {
        #if os(macOS)
        if let path = Bundle.main.executablePath, bundlePath(forExecutable: path) != nil {
            return true
        }
        if let arg0 = CommandLine.arguments.first, bundlePath(forExecutable: arg0) != nil {
            return true
        }
        return false
        #else
        return false
        #endif
    }

    /// Evaluates `shouldParallelLaunch` for the current process environment
    /// (`RUNE_LAUNCH_PLAIN`, `RUNE_LAUNCH_PARALLEL`). `hasAppIcon` is ignored (`657ec3e90`).
    public static func shouldParallelLaunchCurrentProcess(
        hasAppIcon: Bool = MacOSDeferredAppIconGate.shared.hasCustomIcon
    ) -> Bool {
        _ = hasAppIcon
        let env = ProcessInfo.processInfo.environment
        return shouldParallelLaunch(
            isBundled: isCurrentProcessBundled(),
            plainEnv: env[plainLaunchEnvVar] != nil,
            parallelEnv: env[parallelLaunchEnvVar] != nil
        )
    }

    /// Evaluates `shouldInitBeforeFinishLaunching` for the current process environment
    /// (`RUNE_WINDOW_AFTER_LAUNCH`, `RUNE_WINDOW_BEFORE_LAUNCH`).
    public static func shouldInitBeforeFinishLaunchingCurrentProcess(accessory: Bool) -> Bool {
        let env = ProcessInfo.processInfo.environment
        return shouldInitBeforeFinishLaunching(
            accessory: accessory,
            afterLaunchEnv: env[windowAfterLaunchEnvVar] != nil,
            beforeLaunchEnv: env[windowBeforeLaunchEnvVar] != nil
        )
    }

    private static func splitParentAndName(_ path: String) -> (parent: String, name: String)? {
        guard let slash = path.lastIndex(of: "/") else {
            return nil
        }
        let name = String(path[path.index(after: slash)...])
        let parent: String
        if slash == path.startIndex {
            parent = "/"
        } else {
            var p = String(path[..<slash])
            while p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            parent = p
        }
        return (parent, name)
    }
}

/// Coordinates deferring pre-`run` macOS app-icon application (`setApplicationIconImage`) until
/// `NSApplicationDidFinishLaunchingNotification` has fired so it never races
/// `-[NSApplication finishLaunching]` (`platform/app_icon.rs` & `app_icon/mac.rs`, `5bcecda42`).
public final class MacOSDeferredAppIconGate: @unchecked Sendable {
    public static let shared = MacOSDeferredAppIconGate()

    private let lock = NSLock()
    private var launchedFlag = false
    private var hasPendingIcon = false
    private var customIconFlag = false
    private var pendingApply: (@Sendable () -> Void)?
    #if os(macOS)
    private var launchObserverToken: NSObjectProtocol?
    #endif

    public init() {}

    /// True once `NSApplicationDidFinishLaunchingNotification` (or `settle`) has completed.
    public var isLaunched: Bool {
        lock.withLock { launchedFlag }
    }

    /// Whether the app has requested a custom icon (`AppIcon.image` / `AppIcon.pair`) rather than
    /// leaving the bundle/executable default icon (`app_icon::has_custom_icon`).
    public var hasCustomIcon: Bool {
        lock.withLock { customIconFlag }
    }

    /// Records a `set_app_icon` / `set_app_icon_choice` request. If launch has already finished,
    /// invokes `apply` via `dispatchOnMain`; otherwise stores `apply` to run after
    /// `finishLaunch()`.
    public func recordIconRequest(
        isCustom: Bool,
        apply: @escaping @Sendable () -> Void,
        dispatchOnMain: (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) {
        let shouldRunNow: Bool = lock.withLock {
            customIconFlag = isCustom
            hasPendingIcon = true
            pendingApply = apply
            return launchedFlag
        }
        if shouldRunNow {
            dispatchOnMain(apply)
        }
    }

    /// Registers a one-shot `NSApplicationDidFinishLaunchingNotification` observer on macOS so a
    /// pre-`run` icon waits until AppKit finishes launching (`app_icon::launched`). If already
    /// launched, dispatches any pending apply immediately.
    public func observeLaunch(
        dispatchOnMain: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) {
        let alreadyLaunchedApply: (@Sendable () -> Void)? = lock.withLock {
            guard launchedFlag else { return nil }
            return hasPendingIcon ? pendingApply : nil
        }
        if let apply = alreadyLaunchedApply {
            dispatchOnMain(apply)
            return
        }
        #if os(macOS)
        lock.withLock {
            if let existing = launchObserverToken {
                NotificationCenter.default.removeObserver(existing)
                launchObserverToken = nil
            }
            launchObserverToken = NotificationCenter.default.addObserver(
                forName: NSApplication.didFinishLaunchingNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.finishLaunch(dispatchOnMain: dispatchOnMain)
            }
        }
        #endif
    }

    /// Marks launch complete, unregisters any one-shot launch observer, and dispatches any waiting
    /// icon apply closure exactly once (`app_icon/mac.rs::finish_launch`).
    @discardableResult
    public func finishLaunch(
        dispatchOnMain: (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) -> Bool {
        let applyToRun: (@Sendable () -> Void)?
        let didTransition: Bool
        lock.lock()
        if launchedFlag {
            didTransition = false
            applyToRun = nil
        } else {
            launchedFlag = true
            didTransition = true
            applyToRun = hasPendingIcon ? pendingApply : nil
            #if os(macOS)
            if let token = launchObserverToken {
                NotificationCenter.default.removeObserver(token)
                launchObserverToken = nil
            }
            #endif
        }
        lock.unlock()

        if let applyToRun {
            dispatchOnMain(applyToRun)
        }
        return didTransition
    }

    /// Event-loop fallback when AppKit had already finished launching before `observeLaunch`
    /// registered (`app_icon::settle`). Once settled this is a fast no-op.
    @discardableResult
    public func settle(
        isLaunching: Bool,
        dispatchOnMain: (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) -> Bool {
        if isLaunched || isLaunching {
            return false
        }
        return finishLaunch(dispatchOnMain: dispatchOnMain)
    }

    public static func defaultMainDispatch(_ work: @escaping @Sendable () -> Void) {
        #if canImport(Dispatch) && !os(WASI)
        DispatchQueue.main.async(execute: work)
        #else
        work()
        #endif
    }
}

#if os(macOS)
/// Holds first-window show work until `applicationDidFinishLaunching:` so the window, its Metal
/// surface, and delegate hooks never race `-[NSApplication finishLaunching]`'s Launch Services /
/// Dock handoff (`window/event_loop.rs`, `657ec3e90`).
@MainActor
public final class MacOSLaunchShowGate {
    public static let shared = MacOSLaunchShowGate()

    private var pending: [@MainActor () -> Void] = []

    public init() {}

    /// Runs `work` now when `beforeFinishLaunching` is set or AppKit already finished launching;
    /// otherwise queues it for `fire()` from `applicationDidFinishLaunching:`.
    public func schedule(beforeFinishLaunching: Bool, _ work: @escaping @MainActor () -> Void) {
        if beforeFinishLaunching || NSRunningApplication.current.isFinishedLaunching {
            work()
        } else {
            pending.append(work)
        }
    }

    /// Number of queued launch-time show closures.
    public var pendingCount: Int { pending.count }

    /// Runs queued show work in order (called from `applicationDidFinishLaunching:`).
    public func fire() {
        let work = pending
        pending.removeAll()
        for item in work { item() }
    }
}
#endif
