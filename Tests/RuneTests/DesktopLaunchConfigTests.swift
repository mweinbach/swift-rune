import Testing
import RuneMotion
@testable import Rune

@Suite("Desktop startup surfaces and activation")
struct DesktopLaunchConfigTests {
    private func application() -> App<Int> {
        App(title: "Window", state: 0) { _, _ in El() }
    }

    @Test func visibleAndInactiveWindowsWarmTheGPU() {
        let normal = DesktopLaunchConfig(app: application())
        #expect(normal.prewarm && normal.opensAtLaunch && normal.macOSWarmLaunch)
        #expect(!normal.accessory && !normal.openInactive)
        let active = normal.activation(inspectBackground: false, env: [:])
        #expect(active.policy == .regular && !active.inactive)
        let app = DesktopLaunchConfig(app: application().openInactive())
        #expect(app.openInactive && app.prewarm && app.opensAtLaunch && app.macOSWarmLaunch)
        let inactive = app.activation(inspectBackground: false, env: [:])
        #expect(inactive.policy == .regular && inactive.inactive)
        #expect(normal.activation(inspectBackground: false, env: ["RUNE_OPEN_INACTIVE": ""]) == inactive)
    }

    @Test func accessoryAndWindowlessAppsHaveDistinctWarmupNeeds() {
        let accessory = DesktopLaunchConfig(app: application().accessory())
        #expect(accessory.prewarm && accessory.opensAtLaunch && !accessory.macOSWarmLaunch)
        let activation = accessory.activation(inspectBackground: false, env: [:])
        #expect(activation.policy == .accessory && activation.inactive)
        for app in [application().windowless(), application().windowless().accessory()] {
            let config = DesktopLaunchConfig(app: app)
            #expect(!config.prewarm && !config.opensAtLaunch && !config.macOSWarmLaunch)
        }
        var hidden = application()
        hidden.windowOptionsValue.visible = false
        #expect(!DesktopLaunchConfig(app: hidden).opensAtLaunch)
        for app in [application(), application().accessory()] {
            let locked = DesktopLaunchConfig(app: app).activation(inspectBackground: true, env: [:])
            #expect(locked.policy == .prohibited && locked.inactive)
        }
    }

    @Test func factoryPolicyUsesRunOptions() {
        let windows = DesktopLaunchConfig(options: RunOptions())
        #expect(windows == DesktopLaunchConfig(app: application()))
        let accessory = DesktopLaunchConfig(options: RunOptions(accessory: true))
        #expect(accessory.accessory && !accessory.openInactive)
        #expect(!accessory.prewarm && !accessory.opensAtLaunch && !accessory.macOSWarmLaunch)
    }

    @Test func aVisibleDescendantOpensAtLaunch() {
        var root = application().windowless()
        _ = root.window(.fromApp("hidden", application().windowless()))
        #expect(!DesktopLaunchConfig(app: root).opensAtLaunch)
        var child = application().windowless()
        _ = child.window(.fromApp("leaf", App(title: "Leaf", state: "shown") { _, _ in El() }))
        _ = root.window(.fromApp("parent", child))
        let config = DesktopLaunchConfig(app: root)
        #expect(config.opensAtLaunch && config.prewarm && config.macOSWarmLaunch)
    }

    @Test func overlayPrewarmIsInspectedWithoutBuildingOrDeliveringReceivers() {
        var calls = 0
        let overlay = OverlaySpec(name: "test", size: Vec2(20, 30), makeState: { calls += 1; return 7 }) { _, _ in El() }
        let lazy = application().windowless().overlay(overlay) { _ in calls += 1 }
        #expect(!DesktopLaunchConfig(app: lazy).opensAtLaunch)
        var warm = overlay
        warm.options.prewarm = true
        let visible = lazy.overlay(warm) { _ in calls += 1 }
        #expect(DesktopLaunchConfig(app: visible).prewarm)

        let card = OverlaySpec(name: "card", size: Vec2(30, 40), makeState: { calls += 1; return "" }) { _, _ in El() }
        let configured = ConfiguredOverlay(spec: card)
        let child = application().windowless().overlay(configured) { _ in calls += 1 }
        #expect(!DesktopLaunchConfig(app: child).opensAtLaunch)
        var parent = application().windowless()
        _ = parent.window(.fromApp("overlay", child.overlay(configured.prewarm()) { _ in calls += 1 }))
        #expect(DesktopLaunchConfig(app: parent).opensAtLaunch)
        #expect(calls == 0)
    }

    @Test func optInParallelLaunchRequiresAVisibleRegularBundledApp() {
        for bundled in [false, true] {
            for plain in [false, true] {
                for parallel in [false, true] {
                    for warm in [false, true] {
                        let enabled = MacOSLaunchPolicy.shouldParallelLaunchFor(
                            isBundled: bundled, plainEnv: plain, parallelEnv: parallel, warmLaunch: warm)
                        #expect(enabled == (bundled && !plain && parallel && warm))
                    }
                }
            }
        }
    }

    @Test func activationPolicyIncludesBackgroundInspectionOverride() {
        for accessory in [false, true] {
            for option in [false, true] {
                for environment in [false, true] {
                    let config = DesktopLaunchConfig(app: application().accessory(accessory).openInactive(option))
                    let env = environment ? ["RUNE_OPEN_INACTIVE": "0"] : [:]
                    let resolved = config.activation(inspectBackground: false, env: env)
                    #expect(resolved.inactive == (accessory || option || environment))
                    #expect(resolved.policy == (accessory ? .accessory : .regular))
                    let locked = config.activation(inspectBackground: true, env: env)
                    #expect(locked.policy == .prohibited && locked.inactive)
                }
            }
        }
    }

    @Test func onlyTheDefaultRoleOfAnActivatingProcessIsRaisedAndReturned() {
        for role: Int32? in [nil, 0, 1, 2, 7] {
            #expect(MacOSLaunchPolicy.raises(role: role, takesActivation: true) == (role == 7))
            #expect(!MacOSLaunchPolicy.raises(role: role, takesActivation: false))
            #expect(MacOSLaunchPolicy.givesBack(from: 7, active: true, current: role) == nil)
            let returned = MacOSLaunchPolicy.givesBack(from: 7, active: false, current: role)
            #expect(returned == (role == 1 ? 7 : nil))
        }
    }

    @Test func aWaitingBarIsClaimedOnceAndRemembersAnyOptIn() {
        var wait = MenuBarWait()
        #expect(wait.standard(true) == false)
        #expect(wait.end() == nil)
        wait.begin()
        #expect(wait.waits)
        #expect(wait.end() == .init(standard: nil))
        wait.begin()
        #expect(wait.standard(false) == true)
        #expect(wait.end() == .init(standard: false))
        wait.begin()
        #expect(wait.standard(false) == true)
        #expect(wait.standard(true) == true)
        #expect(wait.standard(false) == true)
        #expect(wait.end() == .init(standard: true))
        #expect(!wait.waits)
        #expect(wait.end() == nil)
        #expect(wait.standard(true) == false)
    }

    @Test func regularLaunchDefersOnlyWhenNoMenuOverrideWasGiven() {
        let normal = DesktopLaunchConfig(app: application())
        for locked in [false, true] {
            let activation = normal.activation(inspectBackground: locked, env: [:])
            #expect(MacOSLaunchPolicy.waitsForMenu(activation: activation, env: [:]) == !locked)
            let override = ["RUNE_MENU_BEFORE_WINDOW": ""]
            #expect(!MacOSLaunchPolicy.waitsForMenu(activation: activation, env: override))
        }
        let accessory = DesktopLaunchConfig(app: application().accessory())
        #expect(!MacOSLaunchPolicy.waitsForMenu(activation: accessory.activation(inspectBackground: false), env: [:]))
    }

    @Test func resumeOptInLeavesAppKitRestorationAlone() {
        #expect(MacOSLaunchPolicy.ignoresSavedWindows(env: [:]))
        #expect(!MacOSLaunchPolicy.ignoresSavedWindows(env: ["RUNE_APPKIT_RESTORES": ""]))
    }
}
