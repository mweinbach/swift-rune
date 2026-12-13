import Foundation

/// Exactly one application delegate or primary scene may consume a pending
/// app. External displays and reconnects leave it available to the main scene.
struct IOSApplicationLaunch<Payload> {
    enum Step {
        case deferToScene
        case legacyWindow(Payload?)
    }

    private(set) var pending: Payload?

    init(_ payload: Payload? = nil) { pending = payload }

    mutating func takeForAppLaunch(hasSceneManifest: Bool) -> Step {
        if hasSceneManifest { return .deferToScene }
        defer { pending = nil }
        return .legacyWindow(pending)
    }

    mutating func takeForSceneConnect(isWindowScene: Bool, alreadyHasWindow: Bool) -> Payload? {
        guard isWindowScene, !alreadyHasWindow else { return nil }
        defer { pending = nil }
        return pending
    }

    static func shouldAssignDefaultSceneDelegate(hasDelegateClass: Bool, role: String?) -> Bool {
        !hasDelegateClass && role == "UIWindowSceneSessionRoleApplication"
    }

    static func shouldAutoPrewarm(cpuFirst: CpuFirst, envCPUFirst: String?, hasGPU: Bool) -> Bool {
        cpuFirst.resolve(envCPUFirst).mobileAutoPrewarm(hasGPU: hasGPU)
    }
}

#if os(iOS) && canImport(UIKit)
import UIKit
import ObjectiveC
#if canImport(Metal)
import Metal
#endif

@MainActor
enum IOSStandaloneApp {
    typealias MakeController = @MainActor () throws -> UIViewController
    typealias Launch = IOSApplicationLaunch<MakeController>
    static var launch = Launch()
    static var failure: (any Error)?

    // UIApplication.shared is imported as non-optional but the Objective-C
    // method returns nil before UIApplicationMain constructs the application.
    // Preserve that distinction when this code is called from @main.
    static var runningApplication: UIApplication? {
        let selector = #selector(getter: UIApplication.shared)
        guard let method = class_getClassMethod(UIApplication.self, selector) else { return nil }
        typealias Accessor = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let shared = unsafeBitCast(method_getImplementation(method), to: Accessor.self)
        return shared(UIApplication.self, selector)?.takeUnretainedValue() as? UIApplication
    }

    static func start(cpuFirst: CpuFirst, backend: GpuBackend, srgbBlend: Bool,
                      make: @escaping MakeController) throws {
        #if canImport(Metal) && canImport(QuartzCore)
        if Launch.shouldAutoPrewarm(cpuFirst: cpuFirst,
                                    envCPUFirst: ProcessInfo.processInfo.environment["RUNE_CPU_FIRST"],
                                    hasGPU: false), GpuBackendPolicy.windowBackend(backend) == .metal {
            WarmGpuCoordinator.shared.warmGpu(
                pixelFormat: srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb, emitEvents: false)
        }
        #endif
        IncomingURLInbox.shared.prepare(glue: IOSIncomingURLGlue())
        launch = Launch(make)
        failure = nil
        defer {
            launch = Launch()
            failure = nil
            settleIncoming()
        }
        let status = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil,
                                       NSStringFromClass(RuneIOSStandaloneDelegate.self))
        if let failure { throw failure }
        if status != 0 {
            throw NSError(domain: "Rune.UIKit", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "UIApplicationMain exited with status \(status)"])
        }
    }

    static func settleIncoming() {
        IncomingURLInbox.shared.settle(glue: IOSIncomingURLGlue())
        RemoteNotificationInbox.shared.settle()
    }

    static func install(_ make: MakeController, in window: UIWindow) -> Bool {
        do {
            window.rootViewController = try make()
            return true
        } catch {
            failure = error
            settleIncoming()
            NSLog("Rune could not attach its initial window: %@", String(describing: error))
            return false
        }
    }
}

@objc(RuneIosAppDelegate)
@objcMembers
@MainActor
final class RuneIOSStandaloneDelegate: RuneIOSAppDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let manifest = Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") is NSDictionary
        switch IOSStandaloneApp.launch.takeForAppLaunch(hasSceneManifest: manifest) {
        case .deferToScene:
            return true
        case .legacyWindow(nil):
            IOSStandaloneApp.settleIncoming()
            return true
        case let .legacyWindow(make?):
            let root = UIWindow(frame: UIScreen.main.bounds)
            guard IOSStandaloneApp.install(make, in: root) else { return false }
            window = root
            root.makeKeyAndVisible()
            return true
        }
    }

    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = session.configuration
        if IOSStandaloneApp.Launch.shouldAssignDefaultSceneDelegate(
            hasDelegateClass: configuration.delegateClass != nil, role: session.role.rawValue
        ) {
            configuration.delegateClass = RuneIOSSceneDelegate.self
        }
        return configuration
    }

    func application(_ application: UIApplication, open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        IOSLinks.handleOpenURL(url.absoluteString)
    }

    func application(_ application: UIApplication, continue activity: NSUserActivity,
                     restorationHandler: @escaping ([any UIUserActivityRestoring]?) -> Void) -> Bool {
        IOSLinks.handle(userActivity: activity)
    }
}

/// Default delegate for a standalone Rune app with UIApplicationSceneManifest.
/// Custom delegates can use IOSApp.makeViewController and IOSLinks directly.
@objc(RuneIosSceneDelegate)
@MainActor
public final class RuneIOSSceneDelegate: UIResponder, UIWindowSceneDelegate {
    public var window: UIWindow?

    public func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene,
              let make = IOSStandaloneApp.launch.takeForSceneConnect(
                  isWindowScene: session.role == .windowApplication, alreadyHasWindow: window != nil)
        else { return }
        let root = UIWindow(windowScene: windowScene)
        guard IOSStandaloneApp.install(make, in: root) else { return }
        window = root
        root.makeKeyAndVisible()
        IOSLinks.handle(connectionOptions: connectionOptions)
    }

    public func sceneDidDisconnect(_ scene: UIScene) {
        if window?.windowScene === scene { window = nil }
    }

    public func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        _ = IOSLinks.handle(urlContexts: contexts)
    }

    public func scene(_ scene: UIScene, continue activity: NSUserActivity) {
        _ = IOSLinks.handle(userActivity: activity)
    }
}
#endif
