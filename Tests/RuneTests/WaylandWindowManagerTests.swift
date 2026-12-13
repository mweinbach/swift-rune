import Foundation
import Testing
import RuneMotion
@testable import Rune
#if os(Linux)
import CRuneLinux
#endif

@Suite("Wayland toplevel configuration", .serialized)
struct WaylandWindowManagerTests {
    typealias WM = LinuxWaylandWmState

    @Test func protocolArraysReplaceEdgesButRetainIndependentCapabilities() {
        for version: UInt32 in 1...6 {
            var report = WM.Report()
            report.configure(version: version, states: [1, 5, 7, 5, .max], capabilities: [1, 4, 4, 0, .max],
                             serverDecorations: nil)
            let first = report.decode(decoration: .unknown, resizable: true, closeable: false)
            #expect(first.decorationMode == .unknown && first.actions.close == false)
            #expect(first.tiledEdges == (version >= 2
                 ? TiledEdges(top: true, right: false, bottom: false, left: true) : nil))
            #expect(first.actions.windowMenu == (version >= 5 ? true : nil))
            #expect(first.actions.minimize == (version >= 5 ? true : nil))
            #expect(first.actions.maximize == (version >= 5 ? false : nil))
            report.configure(version: version, states: [8, 6], capabilities: nil, serverDecorations: true)
            let second = report.decode(decoration: .client, resizable: true, closeable: false)
            #expect(second.actions == first.actions && second.decorationMode == .server)
            #expect(second.tiledEdges == (version >= 2
                ? TiledEdges(top: false, right: true, bottom: true, left: false) : nil))
            report.configure(version: version, states: [], capabilities: [], serverDecorations: nil)
            let empty = report.decode(decoration: .client, resizable: false, closeable: true)
            #expect(empty.decorationMode == .server && empty.actions.close == true)
            #expect(empty.actions.maximize == false)
            #expect(empty.actions.minimize == (version >= 5 ? false : nil))
            #expect(empty.tiledEdges == (version >= 2 ? TiledEdges.none : nil))
            report.configure(version: version, states: [], capabilities: [2, 3], serverDecorations: false)
            let replaced = report.decode(decoration: .server, resizable: true, closeable: false)
            #expect(replaced.decorationMode == .client)
            #expect(replaced.actions.maximize == (version >= 5 ? true : nil))
            #expect(replaced.actions.fullscreen == (version >= 5 ? true : nil))
        }
    }

    #if os(Linux)
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func hiddenRoleDropsForwardedCapabilitiesBeforeReveal() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        guard rune_linux_is_wayland() else { return }
        let app = App(title: "Rune remap", size: Vec2(520, 420), state: 0) { _, _ in
            el().sizeFull()
        }.windowOptions(WindowOptions(borderless: true)).cpuFirst(.only)
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        let old = try #require(session.handle.waylandToplevelReporter())
        #expect(old.configure(states: [5], capabilities: [], serverDecorations: true))
        _ = try session.turn(redraw: true)
        #expect(session.runtime.windowManagerState().decorationMode == .server)
        session.hide(at: 1)
        #expect(session.handle.waylandToplevelReporter() == nil)
        #expect(!old.configure(states: [8]))
        session.reveal(.show)
        let fresh = try #require(session.handle.waylandToplevelReporter())
        #expect(fresh !== old)
        #expect(!old.configure(states: [7]))
        _ = try session.turn(redraw: true)
        let unset = session.runtime.windowManagerState()
        #expect(unset.decorationMode == .client)
        #expect(unset.tiledEdges == nil && unset.actions.minimize == nil)
        #expect(fresh.configure(states: [6], capabilities: [4], serverDecorations: false))
        _ = try session.turn(redraw: true)
        let updated = session.runtime.windowManagerState()
        #expect(updated.tiledEdges?.right == (fresh.version >= 2 ? true : nil))
        #expect(updated.actions.minimize == (fresh.version >= 5 ? true : nil))
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func roleReportsReachLiveChromeAndExpireOnClose() throws {
        var reporter: WaylandToplevelReporter?
        var observed = false
        var control: AppHandle<Int>?
        let app = App(title: "Rune Wayland configure", size: Vec2(520, 420), state: 0) { _, cx in
            let mode = cx.decorationMode(), left = cx.tiledEdges()?.left, minimize = cx.windowActions().minimize
            if let reporter, mode == .server,
               left == (reporter.version >= 2 ? true : nil),
               minimize == (reporter.version >= 5 ? false : nil) {
                observed = true
                control?.quit()
            }
            return el().sizeFull()
        }
        let owner = app.handle()
        control = owner
        var expected = false
        let spec = AppWindowSpec.fromApp("configure", app).onReady { handle in
            if case .wayland? = try? handle.withRawHandle({ $0 }) {
                expected = true
                guard let role = handle.waylandToplevelReporter() else {
                    Issue.record("Mapped Wayland role missing")
                    owner.quit()
                    return
                }
                reporter = role
                #expect(role.version > 0 && handle.waylandToplevelReporter() === role)
                #expect(role.configure(states: [5], capabilities: [1, 2], serverDecorations: true))
            } else {
                #expect(handle.waylandToplevelReporter() == nil)
                owner.quit()
            }
        }
        let watchdog = DispatchWorkItem { owner.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        #expect(observed == expected)
        if let reporter { #expect(!reporter.configure(states: [])) }
    }
    #endif

    @Test func absentConfigureAndOlderVersionsPreserveUnknowns() {
        #expect(WM.decode(nil) == .default)
        for version: UInt32 in 1...6 {
            var raw = WM.gateConfigure(serverDecorations: false, tiledEdges: [true, false, true, true],
                                       capabilitiesBits: WM.capFullscreen, xdgToplevelVersion: version)
            let state = WM.decode(raw)
            #expect(state.decorationMode == .client)
            #expect(state.tiledEdges?.left == (version >= 2 ? true : nil))
            #expect(state.actions.windowMenu == (version >= 5 ? false : nil))
            #expect(state.actions.fullscreen == (version >= 5 ? true : nil))
            #expect(state.actions.minimize == (version >= 5 ? false : nil))
            #expect(state.actions.close == true)
            raw.closeable = false
            raw.resizable = false
            let fixed = WM.decode(raw)
            #expect(fixed.actions.maximize == false && fixed.actions.close == false)
            #expect(fixed.actions.fullscreen == state.actions.fullscreen)
        }
    }

    @Test func protocolCapabilitiesAndTiledEdgesRemainIndependent() {
        for edges in 0..<16 {
            let sides = (0..<4).map { edges & (1 << $0) != 0 }
            for mask: UInt16 in 0..<16 {
                let raw = WM.gateConfigure(serverDecorations: edges % 2 == 0, tiledEdges: sides,
                                           capabilitiesBits: mask, xdgToplevelVersion: 5)
                let state = WM.decode(raw)
                #expect(state.tiledEdges == TiledEdges(top: sides[0], right: sides[1], bottom: sides[2], left: sides[3]))
                #expect(state.actions.windowMenu == (mask & 1 != 0))
                #expect(state.actions.maximize == (mask & 2 != 0))
                #expect(state.actions.fullscreen == (mask & 4 != 0))
                #expect(state.actions.minimize == (mask & 8 != 0))
                #expect(state.decorationMode == (edges % 2 == 0 ? .server : .client))
            }
        }
    }

    @Test func aHalfTiledWindowIsNotInferredToBeMaximized() {
        let half = WM.decode(.init(serverDecorations: false, tiledEdges: [true, false, true, false]))
        #expect(half.tiledEdges == TiledEdges(top: true, right: false, bottom: true, left: false))
        #expect(half.actions.maximize == nil)
        let malformed = WM.decode(.init(serverDecorations: true, tiledEdges: [false, true]))
        #expect(malformed.tiledEdges == nil)
    }

    @Test func transitionsInvalidateTheViewAndItsMemoExactlyOnce() {
        var builds = 0, memoBuilds = 0
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(200, 40)) { _, cx in
            builds += 1
            var width: Float
            switch cx.decorationMode() {
            case .unknown: width = 10
            case .client: width = 20
            case .server: width = 30
            }
            if cx.tiledEdges()?.left == true { width += 5 }
            if cx.windowActions().maximize == false { width += 2 }
            return row().size(200, 40).child(memo("wl-bar", deps: 0) {
                memoBuilds += 1
                return el().size(width, 20)
            })
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.element(byKey: "wl-bar")?.target[2] == 10)
        let all: UInt16 = 15
        let tiled = [true, false, true, true]
        let changes: [(Bool, [Bool], UInt16, Float)] = [
            (false, [false, false, false, false], all, 20),
            (false, tiled, all & ~WM.capMaximize, 27),
            (true, tiled, all & ~WM.capMaximize, 37),
        ]
        for (index, sample) in changes.enumerated() {
            let decoded = WM.decode(.init(serverDecorations: sample.0, tiledEdges: sample.1, capabilities: sample.2))
            let start = Double(index * 6 + 1)
            runtime.setWindowManagerState(decoded)
            _ = runtime.frame(at: start)
            runtime.setWindowManagerState(decoded)
            _ = runtime.frame(at: start + 5)
            #expect(runtime.element(byKey: "wl-bar")?.target[2] == sample.3)
            #expect(builds == index + 2 && memoBuilds == index + 2)
        }
    }
}
