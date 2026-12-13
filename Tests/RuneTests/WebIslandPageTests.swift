import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Web page island ownership and control")
struct WebIslandPageTests {
    private func root() -> App<Int> {
        App(title: "Counter", size: Vec2(120, 80), state: 1) { _, _ in
            el().sizeFull().onPress { value, _ in value += 1 }
        }.canvasId("root")
    }

    private func island(_ name: String) -> WebIsland<Int> {
        WebIsland(name) { _, _ in el().sizeFull().onPress { value, _ in value += 10 } }
            .size(Vec2(140, 100))
    }

    private func click(_ browser: WebBrowserSession, at now: Double) throws {
        for (index, phase) in ["pointerdown", "pointerup"].enumerated() {
            let payload: [String: Any] = ["kind": phase, "pointerType": "mouse", "x": 50, "y": 40, "button": "primary"]
            let data = try JSONSerialization.data(withJSONObject: payload)
            _ = browser.send(data, at: now + Double(index) * 0.001)
        }
    }

    @Test func oneQueueFeedsAllSharedViewsWithSeparateStateForOwnedWindows() throws {
        var app = root()
        var named = app.webIslandWith(island("counter").preserveHostFocus().clickThroughEmpty())
        let other = App(title: "Independent", size: Vec2(110, 100), state: 9) { _, _ in
            el().sizeFull().onPress { value, _ in value = 42 }
        }.canvasId("separate")
        let (appHandle, window) = app.window(.fromApp("aux", other))
        let main = WebAppHost(app: app)
        let primary = WebBrowserSession(main)
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        #expect(main.inCanvas?.hasVisible == false)
        #expect(!named.isMounted)
        let mounts = page.commands()
        #expect(mounts.map(\.canvasId) == ["separate", "counter"])
        let childID = try #require(mounts.last?.slot)
        let ownedID = try #require(mounts.first?.slot)
        let child = try #require(page.session(childID))
        let owned = try #require(page.session(ownedID))
        #expect(child.config.clickThroughEmpty && child.config.preserveHostFocus)
        _ = try primary.renderFrame(at: 0, force: true)
        _ = try owned.renderFrame(at: 0, force: true)
        _ = try child.renderFrame(at: 0, force: true)
        page.didMount(ownedID)
        page.didMount(childID)
        #expect(named.isMounted && window.isReady)
        try click(child, at: 0.01)
        #expect(main.runtime.state == 11)
        #expect(primary.nextDelay(at: 0.02) == 0)
        _ = try primary.renderFrame(at: 0.03)
        try click(owned, at: 0.04)
        #expect(main.runtime.state == 11)
        app.handle().update { value, _ in value += 100 }
        _ = try primary.renderFrame(at: 0.05, force: true)
        _ = try child.renderFrame(at: 0.06)
        try click(child, at: 0.1)
        #expect(main.runtime.state == 121)
        named.unmount()
        let retired = page.commands()
        #expect(retired == [.init(kind: .unmount, slot: childID, canvasId: "counter")])
        #expect(page.session(childID) == nil && !named.isMounted)
        named = app.handle().mountWebIsland(island("counter"))
        let newID = try #require(page.commands().first?.slot)
        #expect(newID != childID)
        page.didMount(childID)
        #expect(!named.isMounted)
        page.didMount(newID)
        #expect(named.isMounted)
        let fresh = try #require(page.session(newID))
        _ = try fresh.renderFrame(at: 0.2, force: true)
        try click(fresh, at: 0.21)
        #expect(main.runtime.state == 131)
        appHandle.close()
        _ = try owned.renderFrame(at: 0.22, force: true)
        #expect(page.commands() == [.init(kind: .unmount, slot: ownedID, canvasId: "separate")])
        #expect(window.isClosed && named.isMounted)
        page.dispose()
        #expect(!named.isMounted && page.count == 0)
    }

    @Test func onlyOwnedCanvasesPersistSnapshotsUsingTheChosenCanvasID() throws {
        var app = root().devState(save: { [UInt8($0)] }, restore: { state, bytes in
            state = Int(bytes.first ?? 0)
        })
        let other = App(title: "Counter", state: 7) { _, _ in el().sizeFull() }
            .devState(save: { [UInt8($0)] }, restore: { state, bytes in
                state = Int(bytes.first ?? 0)
            }).canvasId("separate").setup { value, _ in value += 2 }
        _ = app.webIslandWith(island("shared"))
        _ = app.window(.fromApp("aux", other))
        let primary = WebBrowserSession(WebAppHost(app: app))
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        let mounts = page.commands()
        let sharedID = try #require(mounts.first { $0.canvasId == "shared" }?.slot)
        let ownedID = try #require(mounts.first { $0.canvasId == "separate" }?.slot)
        let shared = try #require(page.session(sharedID))
        let owned = try #require(page.session(ownedID))
        #expect(shared.devStateKey("/docs") == nil)
        #expect(shared.saveDevState() == nil)
        #if DEBUG
        #expect(owned.devStateKey("/docs") ==
            WebDevState.storageKey(title: "Counter", canvasId: "separate", pathname: "/docs"))
        #expect(primary.devStateKey("/docs") != owned.devStateKey("/docs"))
        #expect(owned.saveDevState() == "CQ==")
        #expect(owned.restoreDevState("Kg=="))
        #expect(owned.saveDevState() == "Kg==")
        #expect(primary.saveDevState() == "AQ==")
        #else
        #expect(owned.devStateKey("/docs") == nil)
        #expect(owned.saveDevState() == nil)
        #endif
    }

    @Test func redrawCoalescingFailureAndDuplicateIDsDoNotRetireSiblings() throws {
        var app = root()
        let live = app.webIslandWith(island("a"))
        let duplicate = app.webIslandWith(island("a"))
        let invalid = app.webIslandWith(island("   "))
        let cancelled = app.webIslandWith(island("cancelled"))
        cancelled.unmount()
        let primary = WebBrowserSession(WebAppHost(app: app))
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        var reported: [String] = []
        let mounts = page.commands { _, reason in reported.append(reason) }
        try #require(mounts.count == 1)
        page.didMount(mounts[0].slot)
        #expect(live.isMounted && !duplicate.isMounted && !invalid.isMounted && !cancelled.isMounted)
        #expect(duplicate.mountError == "canvas #a is already mounted by a Rune island")
        #expect(invalid.mountError == "web island canvas_id must not be empty")
        #expect(reported == [duplicate.mountError, invalid.mountError].compactMap { $0 })
        #expect(live.mountError == nil && cancelled.mountError == nil)
        live.requestRedraw()
        live.requestRedraw()
        #expect(page.commands() == [.init(kind: .redraw, slot: mounts[0].slot, canvasId: "a")])
        #expect(page.commands().isEmpty)
        page.didFail(mounts[0].slot, reason: "canvas removed before initialization")
        #expect(!live.isMounted && page.session(mounts[0].slot) == nil)
        #expect(live.mountError == "canvas removed before initialization")
        let next = app.handle().mountWebIsland(island("a"))
        let commands = page.commands()
        #expect(commands.map(\.kind) == [.unmount, .mount])
        let id = try #require(commands.last?.slot)
        page.didMount(id)
        #expect(next.isMounted)
        _ = try primary.renderFrame(at: 0, force: true)
        #expect(page.active)
    }

    @Test func quittingDuringStartupDiscardsStaleSharedAndIndependentAcknowledgements() throws {
        var app = root()
        let shared = app.webIslandWith(island("shared"))
        let other = App(title: "Other", state: 0) { _, _ in el() }.canvasId("other")
        let (owned, window) = app.window(.fromApp("other", other))
        let primary = WebBrowserSession(WebAppHost(app: app))
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        let mounts = page.commands()
        let sharedID = try #require(mounts.first { $0.canvasId == "shared" }?.slot)
        let ownedID = try #require(mounts.first { $0.canvasId == "other" }?.slot)
        owned.quit()
        page.didMount(ownedID)
        #expect(page.commands() == [.init(kind: .unmount, slot: ownedID, canvasId: "other")])
        #expect(window.isClosed && page.count == 1)

        let late = app.handle().mountWebIsland(island("queued"))
        app.handle().quit()
        page.didMount(sharedID)
        #expect(!shared.isMounted)
        #expect(page.commands() == [.init(kind: .unmount, slot: sharedID, canvasId: "shared")])
        #expect(page.count == 0 && shared.inner.unmountRequested && late.inner.unmountRequested)
        #expect(page.commands().isEmpty)
        #expect(app.handle().shared.hasPendingClose)
    }

    @Test func explicitInlineMountChecksOwnershipAndStopsBeforeDispatchingClosedRequests() throws {
        let parent = WebBrowserSession(WebAppHost(app: root()))
        let page = WebIslandPage(parent)
        defer { page.dispose(); parent.closeCanvas() }
        let app = App(title: "Independent", size: Vec2(130, 90), state: 0) { _, _ in el() }
        let first = try page.mount("aux", app: app, inline: true)
        #expect(throws: WebIslandError.self) { try page.mount("aux", app: app, inline: true) }
        #expect(throws: WebIslandError.self) { try page.mount("root", app: app, inline: true) }
        first.unmount()
        #expect(page.commands().isEmpty)
        page.dispose()
        #expect(throws: WebIslandError.self) { try page.mount("detached", app: app) }
    }
}

extension WebIslandPageTests {
    private final class TestCompositor: Compositor {
        typealias State = Int
        var drawsOwnContent = false
        var isAnimating = false
        var features = CompositorFeatures()
        func render(frame: CompositorFrame<Int>) {}
    }

    @Test func unsupportedModesRejectBothPrestartQueuesAndReportLateRequests() throws {
        for appMode in [root().windowless(), root().onWindow { _ in }, root().compositor(TestCompositor()),
                        root().playground(PlaygroundHost<Int>())] {
            var app = appMode
            let first = app.webIslandWith(island("one"))
            let second = app.handle().mountWebIsland(island("two"))
            #expect(first.mountError == nil && second.mountError == nil)
            do {
                try WebAppValidation.validate(app)
                Issue.record("unsupported app mode was accepted")
            } catch let failure as WebAppValidationError {
                #expect(first.mountError == failure.message)
                #expect(second.mountError == failure.message)
                #expect(!first.isMounted && !second.isMounted)
                #expect(app.takeWebIslands().isEmpty)
            }
        }
        let app = root().compositor(TestCompositor())
        try WebAppValidation.validate(app)
        let primary = WebBrowserSession(WebAppHost(app: app))
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        let handle = app.handle().mountWebIsland(island("details"))
        var failures: [String] = []
        let commands = page.commands { id, reason in
            #expect(id == "details")
            failures.append(reason)
        }
        #expect(commands.isEmpty)
        let error = "cannot mount web island #details: web shared-state islands do not support custom compositor"
        #expect(failures == [error])
        #expect(!handle.isMounted && handle.mountError == error)
        #expect(page.commands().isEmpty)
    }

    @Test func aSuccessfulMountClearsAnEarlierFailure() {
        let handle = IslandHandle(canvasId: "board")
        handle.inner.markMounted(true)
        #expect(handle.isMounted)
        handle.inner.fail("adapter")
        #expect(handle.mountError == "adapter" && !handle.isMounted)
        handle.inner.markMounted(false)
        #expect(handle.mountError == "adapter")
        handle.inner.markMounted(true)
        #expect(handle.mountError == nil && handle.isMounted)
    }

    @Test func independentInspectorsSeeTheirOwnTreesAndTheSameUpdatedState() throws {
        var observations: [String] = []
        var active: String?
        var app = App(title: "Scoped", size: Vec2(110, 80), state: 3) { _, cx in
            #expect(cx.windowKey == active)
            return el().key("list").sizeFull()
        }.canvasId("home").turnScopeWithKey(enter: { _, key in
            #expect(active == nil)
            active = key
        }, leave: { _, key in
            #expect(active == key)
            active = nil
        }).onFrameDrawn { rt in
            #expect(active == "main" && rt.windowKey == active)
            #expect(rt.element(byKey: "list") != nil && rt.element(byKey: "board") == nil)
            observations.append("main \(rt.state)")
        }
        let board = WebIsland<Int>("detail") { _, cx in
            #expect(active == "detail" && cx.windowKey == active)
            return el().key("board").sizeFull().onPress { state, tx in
                #expect(active == "detail" && tx.windowKey == active)
                state += 2
            }
        }.size(Vec2(120, 90)).onFrameDrawn { rt in
            #expect(active == "detail" && rt.windowKey == active)
            #expect(rt.element(byKey: "board") != nil && rt.element(byKey: "list") == nil)
            observations.append("detail \(rt.state)")
        }
        let handle = app.webIslandWith(board)
        try WebAppValidation.validate(app)
        let main = WebBrowserSession(WebAppHost(app: app))
        let page = WebIslandPage(main)
        defer { page.dispose(); main.closeCanvas() }
        let id = try #require(page.commands().first?.slot)
        let detail = try #require(page.session(id))
        page.didMount(id)
        #expect(handle.isMounted && handle.mountError == nil)
        _ = try main.renderFrame(at: 0, force: true)
        _ = try detail.renderFrame(at: 0, force: true)
        #expect(observations == ["main 3", "detail 3"])
        observations.removeAll()
        try click(detail, at: 0.1)
        _ = try detail.renderFrame(at: 0.2, force: true)
        _ = try main.renderFrame(at: 0.2, force: true)
        #expect(observations == ["detail 5", "main 5"])
        #expect(active == nil)
    }
}

extension WebIslandPageTests {
    @Test func cpuOnlyIsAvailableToEmbeddedCanvasesButNotDocuments() {
        #expect(WebStart.resolve(cpuFirst: .only, embedded: true, document: false) == .cpuOnly)
        #expect(WebStart.resolve(cpuFirst: .only, embedded: true, document: true) == .gpuFirst)
        #expect(WebStart.resolve(cpuFirst: .only, embedded: true, document: false, gpuLossPolicy: .terminal) == .gpuFirst)
        for mode in [CpuFirst.auto, .off, .gpu] {
            #expect(WebStart.resolve(cpuFirst: mode, embedded: true, document: false) == .gpuFirst)
        }
    }

    @Test func inlineCanvasInheritsOwnerStartupPolicy() throws {
        var app = App(title: "Root", size: Vec2(120, 80), state: 0) { _, _ in
            el().sizeFull()
        }.canvasId("root").cpuFirst(.only)
        let handle = app.webIslandWith(WebIsland<Int>("counter") { _, _ in el().sizeFull() })
        let primary = WebBrowserSession(WebAppHost(app: app))
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        let slot = try #require(page.commands().first?.slot)
        let child = try #require(page.session(slot))
        page.didMount(slot)
        #expect(handle.isMounted)
        #expect(primary.config.cpuFirst == .only)
        #expect(child.config.cpuFirst == .only)
    }
}
