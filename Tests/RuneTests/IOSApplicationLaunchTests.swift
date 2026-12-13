import Testing
@testable import Rune

@Suite("iOS standalone and embedded application launch")
struct IOSApplicationLaunchTests {
    private typealias Launch = IOSApplicationLaunch<String>

    @Test func manifestDefersStartupAndOnlyFirstEmptyPrimarySceneWins() {
        var launch = Launch("app-payload")
        guard case .deferToScene = launch.takeForAppLaunch(hasSceneManifest: true) else {
            Issue.record("The scene delegate should own window installation")
            return
        }
        #expect(launch.pending == "app-payload")
        let external = launch.takeForSceneConnect(isWindowScene: false, alreadyHasWindow: false)
        let occupied = launch.takeForSceneConnect(isWindowScene: true, alreadyHasWindow: true)
        #expect(external == nil && occupied == nil)
        #expect(launch.pending == "app-payload")
        let root = launch.takeForSceneConnect(isWindowScene: true, alreadyHasWindow: false)
        #expect(root == "app-payload" && launch.pending == nil)
        let reconnect = launch.takeForSceneConnect(isWindowScene: true, alreadyHasWindow: false)
        #expect(reconnect == nil)
    }

    @Test func legacyWindowConsumesThePendingApplicationBeforeAnySceneCanConnect() {
        var launch = Launch("legacy")
        guard case let .legacyWindow(payload) = launch.takeForAppLaunch(hasSceneManifest: false) else {
            Issue.record("Expected legacy app-delegate ownership")
            return
        }
        #expect(payload == "legacy")
        let later = launch.takeForSceneConnect(isWindowScene: true, alreadyHasWindow: false)
        #expect(later == nil)
    }

    @Test func configuredClassesAndNonApplicationSceneRolesArePreserved() {
        let app = "UIWindowSceneSessionRoleApplication"
        #expect(Launch.shouldAssignDefaultSceneDelegate(hasDelegateClass: false, role: app))
        #expect(!Launch.shouldAssignDefaultSceneDelegate(hasDelegateClass: true, role: app))
        for role in [nil, "UIWindowSceneSessionRoleExternalDisplay", "CPTemplateApplicationSceneSessionRoleApplication"] {
            #expect(!Launch.shouldAssignDefaultSceneDelegate(hasDelegateClass: false, role: role))
        }
    }

    @Test func prewarmHonorsExplicitDeviceAndCpuOnlyOverridesBeforeLaunch() {
        let cases: [(CpuFirst, String?, Bool, Bool)] = [
            (.auto, nil, false, true), (.off, nil, false, true), (.only, nil, false, false),
            (.auto, "only", false, false), (.off, "ONLY", false, false),
            (.only, "auto", false, true), (.only, "off", false, true), (.only, "0", false, true),
            (.only, "bogus", false, false), (.auto, "bogus", false, true),
            (.auto, nil, true, false), (.off, "0", true, false)
        ]
        for (mode, environment, gpu, expected) in cases {
            #expect(Launch.shouldAutoPrewarm(cpuFirst: mode, envCPUFirst: environment, hasGPU: gpu) == expected)
        }
    }
}
