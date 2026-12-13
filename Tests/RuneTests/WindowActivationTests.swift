import Foundation
import Testing
import RuneMotion
@testable import Rune
#if os(Linux)
import CRuneLinux
#endif

@Suite("Window activation and single-instance tokens")
struct WindowActivationTests {
    @Test func explicitThenEnvironmentThenOneHandedToken() {
        let launches = InstanceLaunches()
        launches.keepToken("forwarded")
        func resolve(_ token: String?, _ environment: String?) -> String? {
            WindowOpenActivation.resolve(explicit: token, environment: environment) { launches.takeToken() }
        }
        #expect(resolve("explicit", "environment") == "explicit")
        #expect(launches.tokenWaiting)
        #expect(resolve("", "environment") == "environment")
        #expect(launches.tokenWaiting)
        #expect(resolve(nil, "") == "forwarded")
        #expect(!launches.tokenWaiting)
        #expect(resolve(nil, nil) == nil)
    }

    private final class Clock: @unchecked Sendable { var time: TimeInterval = 0 }

    @Test func mostRecentNonemptyHandedTokenExpiresAtTwentySeconds() {
        let clock = Clock()
        let launches = InstanceLaunches(now: { clock.time }, quitting: { false }, restartHandoff: { _ in })
        launches.keepToken("old")
        clock.time = 1
        launches.receive(InstanceHandoff(args: ["app://open"], token: "new")) { _ in
            #expect(launches.tokenWaiting)
            return true
        }
        launches.served()
        launches.keepToken("")
        launches.keepToken(nil)
        clock.time = 20.999
        #expect(launches.tokenWaiting)
        #expect(launches.takeToken() == "new")
        #expect(launches.takeToken() == nil)
        launches.keepToken("expires")
        clock.time += 20
        #expect(!launches.tokenWaiting)
        #expect(launches.takeToken() == nil)
    }

    @Test func visibleInitialOpenConsumesOnlyItsActivation() {
        let shared = AppShared<Int>()
        shared.requestActivate("from-app")
        shared.requestPosition(Vec2(40, 50))
        #expect(WindowOpenActivation.queued(visible: false, shared: shared, handle: nil) == nil)
        var requests = shared.drain()
        #expect(requests.window == .open)
        #expect(requests.openToken == "from-app")
        #expect(requests.position == Vec2(40, 50))

        shared.requestActivate("from-app")
        shared.requestPosition(Vec2(60, 70))
        #expect(WindowOpenActivation.queued(visible: true, shared: shared, handle: "from-window") == "from-window")
        #expect(shared.takeActivationToken() == nil)
        requests = shared.drain()
        #expect(requests.window == .none && requests.activation == .none)
        #expect(requests.position == Vec2(60, 70))

        shared.requestActivate("replaced")
        shared.requestOpen()
        #expect(shared.takeActivationToken() == nil)
        #expect(shared.drain().window == .open)
        shared.requestActivate("unused")
        shared.requestHide()
        #expect(shared.takeActivationToken() == nil)
        #expect(shared.drain().window == .hide)
    }

    private final class Requests: @unchecked Sendable {
        let lock = NSLock()
        var calls: [WindowHandleRequest] = []
        var tokens: [String?] = []
        func send(_ slot: Int, _ request: WindowHandleRequest, _ token: String?) {
            lock.withLock {
                calls.append(request)
                tokens.append(token)
            }
        }
    }

    @Test func prebindTokensArePairedWithExactlyOneOpen() {
        for visible in [true, false] {
            let handle = WindowHandle(key: "window")
            let events = Requests()
            handle.activate("one")
            handle.hide()
            handle.open()
            handle.activate("two")
            let initial = handle.bindNative(slot: 3, extractStartupToken: visible, dispatch: events.send)
            #expect(initial == (visible ? "two" : nil))
            handle.activate()
            handle.activate("live")
            if visible {
                #expect(events.calls == [.hide, .open, .open, .open])
                #expect(events.tokens == [nil, nil, nil, "live"])
            } else {
                #expect(events.calls == [.open, .hide, .open, .open, .open, .open])
                #expect(events.tokens == ["one", nil, nil, "two", nil, "live"])
            }
        }
    }

    @Test func headlessAndCallbackHostsKeepTheirOrdinaryOpen() {
        let ordinary = WindowHandle(key: "callback")
        let events = Requests()
        ordinary.activate("before")
        ordinary.bind(slot: 1, dispatch: { slot, request in events.send(slot, request, nil) })
        ordinary.activate("after")
        #expect(events.calls == [.open, .open])
        let headless = WindowHandle(key: "headless")
        headless.activate("headless")
        #expect(headless.takeHeadless().map(\.request) == [.open])
    }

    #if os(Linux)
    @MainActor @Test func latestPressFollowsInputWindowUntilItHides() {
        var event = RuneLinuxEvent()
        event.kind = RuneLinuxButton
        event.active = true
        event.windowID = 91
        LinuxWindowActivation.press(event)
        defer { LinuxWindowActivation.forget(91); LinuxWindowActivation.forget(92) }
        #expect(LinuxWindowActivation.source == 91)
        event.windowID = 92
        event.kind = RuneLinuxKey
        event.repeated = true
        LinuxWindowActivation.press(event)
        #expect(LinuxWindowActivation.source == 91)
        event.repeated = false
        LinuxWindowActivation.press(event)
        LinuxWindowActivation.forget(91)
        #expect(LinuxWindowActivation.source == 92)
        LinuxWindowActivation.forget(92)
        #expect(LinuxWindowActivation.source == nil)
    }
    #endif
}
