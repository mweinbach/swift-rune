#if os(Linux)
import Dispatch
import class Foundation.ProcessInfo
import Testing
@testable import RuneNotify

/// Run through scripts/test-linux-notification-portal.py to use an isolated
/// session bus with two portal owners and an independent FDO service.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NOTIFICATION_PORTAL_BUS"] == "1"))
struct LinuxNotificationPortalTests {
    @Test func explicitDenialOwnerChangesAndActivationTokens() throws {
        let service = NotificationService()
        let changes = NotifyLock(initialState: [NotificationPermission]())
        let changed = DispatchSemaphore(value: 0)
        service.onPermissionChange { status in
            changes.withLock { $0.append(status) }
            changed.signal()
        }
        let clicks = NotifyLock(initialState: [NotificationClick]())
        let clicked = DispatchSemaphore(value: 0)
        service.onClick { click in
            clicks.withLock { $0.append(click) }
            clicked.signal()
        }
        defer {
            service.clearClickHandler()
            service.clearPermissionChangeHandler()
        }
        for version in [2, 1] {
            // Initial portal refusal is authoritative. Removal of the v2
            // owner allows FDO probing, followed by the newly acquired v1.
            try #require(changed.wait(timeout: .now() + 5) == .success)
            try #require(changed.wait(timeout: .now() + 5) == .success)
            #expect(changes.withLock { Array($0.suffix(2)) } == [.denied, .allowed])
            let note = Notification(id: "n-🦦", title: "v\(version)", subtitle: "Inbox", body: "A < B")
                .info("thread", "for-\(version)")
                .group("dev.rune.inbox")
                .urgency(.timeSensitive)
                .action(id: "app.view", label: "Read")
                .reply(id: "compose", placeholder: "Answer", label: "Send")
            try #require(service.post(note))
            try #require(clicked.wait(timeout: .now() + 5) == .success)
            let click = try #require(clicks.withLock { $0.last })
            #expect(click.id == note.id)
            #expect(click.action == "app.view")
            #expect(click.get("thread") == "for-\(version)")
            #expect(click.activationToken == (version == 2 ? "xdg-activation" : nil))
            let listed = DispatchSemaphore(value: 0)
            service.delivered { values in
                #expect(values == [DeliveredNotification(id: note.id, group: "dev.rune.inbox", title: note.title)])
                listed.signal()
            }
            try #require(listed.wait(timeout: .now() + 5) == .success)
            if version == 2 { service.removeGroup("dev.rune.inbox") }
            else { service.remove(ids: [note.id]) }
        }
        try #require(changed.wait(timeout: .now() + 5) == .success)
        #expect(changes.withLock { $0 } == [.denied, .allowed, .denied, .allowed, .denied])
        #expect(!service.isAvailable)
        #expect(!service.post(Notification(id: "refused", title: "Refused")))
        #expect(clicks.withLock { $0.count } == 2)
    }
}
#endif
