import Foundation
import Testing
@testable import Rune

@Suite("Dock badge and Linux LauncherEntry aggregation")
struct TaskbarAggregationTests {
    private func value(_ count: UInt32, _ progress: TaskbarProgress = .none) -> LauncherEntryState {
        LauncherEntryState(TaskbarState(progress: progress, badgeCount: count))
    }

    @Test func coalescingKeepsOnlyChangedShellChannelsAndResetsOnExplorerRestart() {
        let initial = TaskbarState(progress: .busy, badgeCount: 2)
        var delta = TaskbarDelta(before: nil, state: initial)
        #expect(delta.badgeChanged && delta.progressChanged)
        let clearBadge = initial.badge(0)
        delta.replace(before: initial, state: clearBadge)
        #expect(!delta.badgeChanged && delta.progressChanged)
        let error = initial.progress(.error)
        delta.replace(before: initial, state: error)
        #expect(!delta.badgeChanged && delta.progressChanged)
        delta.replace(before: nil, state: error)
        #expect(delta.before == TaskbarState())
        #expect(delta.badgeChanged && delta.progressChanged)
        delta = TaskbarDelta(before: error, state: error.badge(2, "Updated description"))
        #expect(delta.badgeChanged && !delta.progressChanged)
    }

    @Test func applicationOverrideRetainsLiveWindowCountsIncludingZeroOverride() {
        var dock = DockBadgeState()
        #expect(dock.setWindowCount(7, count: 15) == 15)
        #expect(dock.setWindowCount(8, count: 9) == 24)
        #expect(dock.setAppOverride(0) == 0)
        #expect(dock.setWindowCount(7, count: 22) == nil)
        #expect(dock.removeWindow(8) == nil)
        #expect(dock.effectiveCount == 0)
        #expect(dock.windowAggregate == 22)
        #expect(dock.setAppOverride(19) == 19)
        #expect(dock.setWindowCount(8, count: 6) == nil)
        #expect(dock.setAppOverride(nil) == 28)
        #expect(dock.removeWindow(8) == 22)
        #expect(dock.removeWindow(8) == nil)
        #expect(dock.setWindowCount(7, count: 0) == 0)
        #expect(dock.removeWindow(7) == nil)
        #expect(DockBadgeState.label(for: 0) == nil)
        #expect(DockBadgeState.label(for: 99) == "99")
        #expect(DockBadgeState.label(for: .max) == "4294967295")
    }

    @Test func saturatedAggregateRecoversAfterWindowClose() {
        var dock = DockBadgeState()
        #expect(dock.setWindowCount(1, count: .max) == .max)
        #expect(dock.setWindowCount(2, count: 2) == .max)
        #expect(dock.setWindowCount(3, count: 3) == .max)
        #expect(dock.removeWindow(2) == nil)
        #expect(dock.removeWindow(1) == 3)
        #expect(dock.removeWindow(3) == 0)
    }

    @Test func windowHandleForwardsTaskbarRequestsToItsOwner() {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var values: [TaskbarState] = []
            func push(_ state: TaskbarState) { lock.withLock { values.append(state) } }
            var snapshot: [TaskbarState] { lock.withLock { values } }
        }
        let box = Box()
        let state = Taskbar().badge(45, "unread").progress(.paused)
        let handle = WindowHandle(onTaskbar: { box.push($0) })
        handle.setTaskbar(state)
        #expect(box.snapshot == [state])
        #if !os(macOS) && !os(WASI)
        #expect(throws: AppBadgeError.unsupported) { try setAppBadge(7) }
        #endif
    }

    @Test func normalizedDesktopIDsHaveDistinctStableWireNames() throws {
        let id = try #require(LauncherIdentity("  com.example.App  "))
        #expect(LauncherIdentity("com.example.App") == id)
        #expect(id.uri == "application://com.example.App.desktop")
        let examples = ["com.example.App", "codenomad", "0-leading-digit", "a-b.c_d", "com.example.Other"]
        let identities = examples.compactMap(LauncherIdentity.init)
        #expect(Set(identities.map(\.name)).count == examples.count)
        #expect(Set(identities.map(\.launcherPath)).count == examples.count)
        #expect(Set(identities.map(\.peerPath)).count == examples.count)
        for identity in identities {
            #expect(identity.launcherPath.hasPrefix("/com/canonical/unity/launcherentry/e"))
            #expect(identity.peerPath.hasPrefix("/dev/rune/TaskbarBadge/e"))
            #expect(identity.name.hasPrefix("dev.rune.TaskbarBadge.e"))
            let hexadecimal = identity.name.suffix(16).allSatisfy { $0.isHexDigit }
            #expect(hexadecimal)
        }
        for invalid in ["", "  ", ".desktop", ".hidden", "../escape", "com..example", "com/example/App",
                        "com\\example\\App", "bad id", "bad\tid", "bad\nid", "bad\u{0}id", id.uri] {
            #expect(LauncherIdentity(invalid) == nil)
        }
    }

    @Test func desktopSuffixIsAFileExtensionOnlyForExplicitOverrides() throws {
        for id in ["ai.opencode.desktop", "org.telegram.desktop", "com.example.App.desktop"] {
            let identity = try #require(LauncherIdentity("  " + id + "  "))
            #expect(identity.desktopID == id)
            #expect(identity.uri == "application://" + id + ".desktop")
            #expect(identity.name != LauncherIdentity(String(id.dropLast(8)))?.name)
            #expect(LauncherIdentity.normalizeOverride(id + ".desktop") == id)
        }
        #expect(LauncherIdentity.normalizeOverride("  com.example.App.desktop  ") == "com.example.App")
        #expect(LauncherIdentity.normalizeOverride("opencode-rune") == "opencode-rune")
        for invalid in [" .desktop ", "foo .desktop", "a/dir.desktop", "app..desktop.desktop",
                        "a\\b.desktop", ".desktop.desktop", "a\u{0}b.desktop", "\u{301}..b.desktop"] {
            #expect(LauncherIdentity.normalizeOverride(invalid) == nil)
        }
        var entries = LauncherWindows()
        let id = "ai.opencode.desktop"
        #expect(entries.set(1, state: Taskbar().badge(3), process: id) == [
            LauncherUpdate(desktopID: id, state: value(3))
        ])
        #expect(entries.setDesktopID(id + ".desktop", process: id).isEmpty)
        #expect(entries.set(2, state: Taskbar().badge(4), process: nil) == [
            LauncherUpdate(desktopID: id, state: value(7))
        ])
        #expect(entries.register(2, appID: "org.telegram.desktop", process: nil) == [
            LauncherUpdate(desktopID: id, state: value(3)),
            LauncherUpdate(desktopID: "org.telegram.desktop", state: value(4))
        ])
    }

    @Test func wireRanksClampNegativeCountsSaturateAndKeepUrgencyIndependent() {
        let negative = LauncherEntryState(count: -20, rank: 0, urgent: false)
        #expect(negative.isEmpty)
        let urgent = LauncherEntryState(count: 0, rank: 2, urgent: true)
        #expect(!urgent.isEmpty && urgent.progress == .paused && urgent.urgent)
        let busy = value(2, .busy)
        #expect(busy.progressFields.value == 0 && busy.progressFields.visible)
        #expect(urgent.progressFields.value == 1 && urgent.progressFields.visible)
        #expect(!negative.progressFields.visible)
        let error = LauncherEntryState(count: .max, rank: 255, urgent: false)
        #expect(error.progress == .error && error.urgent && error.rank == 3)
        #expect(error.merged(busy) == error)
        #expect(value(2, .busy).merged(value(3, .paused)) == value(5, .paused))
    }

    @Test func aggregateClosesAndRekeysOnlyTheDirtyIdentities() {
        var entries = LauncherWindows()
        #expect(entries.set(100, state: .init(), process: nil).isEmpty)
        #expect(entries.set(1, state: Taskbar().badge(4), process: nil).isEmpty)
        #expect(entries.setDesktopID("shared.desktop", process: "fallback") == [
            LauncherUpdate(desktopID: "shared", state: value(4)),
        ])
        #expect(entries.set(2, state: Taskbar().progress(.error).badge(2), process: "fallback") == [
            LauncherUpdate(desktopID: "shared", state: value(6, .error)),
        ])
        #expect(entries.set(2, state: Taskbar().progress(.error).badge(2, "description"), process: "fallback").isEmpty)
        #expect(entries.register(1, appID: "own.desktop", process: "fallback") == [
            LauncherUpdate(desktopID: "own.desktop", state: value(4)),
            LauncherUpdate(desktopID: "shared", state: value(2, .error)),
        ])
        #expect(entries.setDesktopID("../invalid", process: "fallback") == [
            LauncherUpdate(desktopID: "fallback", state: value(2, .error)),
            LauncherUpdate(desktopID: "shared", state: .empty),
        ])
        #expect(entries.remove(1, process: "fallback") == [LauncherUpdate(desktopID: "own.desktop", state: .empty)])
        #expect(entries.remove(2, process: "fallback") == [LauncherUpdate(desktopID: "fallback", state: .empty)])
        #expect(entries.remove(2, process: "fallback").isEmpty)
    }

    @Test func publisherFiltersDuplicatesIgnoresItselfAndHandlesPeerDisconnect() {
        var peer = LauncherPeer()
        #expect(peer.setMultiprocess(true) == [.acquire])
        #expect(peer.setLocal(value(2, .busy)) == [])
        #expect(peer.acquired(owner: true) == [.emit(value(2, .busy))])
        #expect(peer.ownerChanged(":1", mine: ":1") == [])
        #expect(peer.receive(value(7), from: ":1", mine: ":1") == [])
        #expect(peer.receive(value(7), from: "", mine: ":1") == [])
        #expect(peer.receive(value(3, .paused), from: ":2", mine: ":1") == [.emit(value(5, .paused))])
        #expect(peer.receive(value(3, .paused), from: ":2", mine: ":1") == [])
        #expect(peer.receive(value(4, .error), from: ":3", mine: ":1") == [.emit(value(9, .error))])
        #expect(peer.vanished(":3") == [.emit(value(5, .paused))])
        #expect(peer.vanished(":3") == [])
        #expect(peer.receive(.empty, from: ":2", mine: ":1") == [.emit(value(2, .busy))])
        #expect(peer.setLocal(.empty) == [.emit(.empty)])
        #expect(peer.setMultiprocess(false) == [.release])
    }

    @Test func promotionForcesARefreshAndPeersRepostToEveryNewOwner() {
        var peer = LauncherPeer()
        #expect(peer.setLocal(value(2)) == [.emit(value(2))])
        #expect(peer.setMultiprocess(true) == [.acquire])
        #expect(peer.acquired(owner: false) == [.report(value(2))])
        #expect(peer.setLocal(value(2)) == [])
        #expect(peer.ownerChanged(":3", mine: ":1") == [.report(value(2))])
        #expect(peer.setLocal(.empty) == [.clear])
        #expect(peer.ownerChanged("", mine: ":1") == [])
        #expect(peer.ownerChanged(":1", mine: ":1") == [.emit(.empty)])
        #expect(peer.mode == .owner)
        #expect(peer.setLocal(value(8)) == [.emit(value(8))])
        #expect(peer.ownerChanged(":4", mine: ":1") == [.report(value(8))])
        #expect(peer.setMultiprocess(false) == [.clear, .release, .emit(value(8))])
        #expect(peer.setMultiprocess(false) == [])
        #expect(peer.setMultiprocess(true) == [.acquire])
        #expect(peer.setMultiprocess(false) == [.release])
        #expect(peer.acquired(owner: true) == [])
        #expect(peer.mode == .single)
    }
}
