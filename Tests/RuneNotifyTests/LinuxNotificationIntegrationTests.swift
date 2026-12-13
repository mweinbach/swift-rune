#if os(Linux)
import CRuneNotify
import Dispatch
import Glibc
import class Foundation.ProcessInfo
import Testing
@testable import RuneNotify

/// Run through scripts/test-linux-notifications.py to use a private session bus.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NOTIFICATION_BUS"] == "1"))
struct LinuxNotificationIntegrationTests {
    @Test func actionReplyReplacementAndRemoval() throws {
        let service = NotificationService()
        let changed = DispatchSemaphore(value: 0)
        let changes = NotifyLock(initialState: [NotificationPermission]())
        service.onPermissionChange { current in
            // Reading or replacing a handler from its callback must be safe.
            changes.withLock { $0.append(current) }
            changed.signal()
        }
        defer { service.clearPermissionChangeHandler() }
        service.prepare()
        let ready = DispatchSemaphore(value: 0)
        service.permission { status in
            #expect(status == .allowed)
            ready.signal()
        }
        try #require(ready.wait(timeout: .now() + 5) == .success)
        try #require(changed.wait(timeout: .now() + 5) == .success)
        #expect(service.isAvailable)
        try service.registerWithResult(
            .init(id: "dev.rune.notify.test", name: "Rune Fixture")
            .icon("/usr/lib/rune/icon.ico").iconName("org.example.Rune")
        ).get()
        let event = DispatchSemaphore(value: 0)
        let clicks = NotifyLock(initialState: [NotificationClick]())
        let testWindow: UInt32 = 0x72756E65
        rune_notify_linux_window_opened(testWindow, 1) { _, _ in }
        rune_notify_linux_window_visible(testWindow, 1)
        defer { rune_notify_linux_window_closed(testWindow) }
        service.onClick { click in
            clicks.withLock { $0.append(click) }
            if click.action == "default" { service.bringToFront() }
            event.signal()
        }
        defer { service.clearClickHandler() }
        let note: Notification = Notification(id: "n-🦦", title: "One", body: "A < B")
            .info("thread", "alpha")
            .action(id: "default", label: "Open")
            .reply(id: "compose", placeholder: "Say something", label: "Send")
        #expect(service.post(note))
        #expect(event.wait(timeout: .now() + 5) == .success)
        #expect(clicks.withLock { $0.last?.action } == "default")
        var token: UnsafeMutablePointer<CChar>?
        #expect(rune_notify_linux_take_activation(testWindow, &token) != 0)
        if let token {
            #expect(String(cString: token) == "notification-action-token")
            free(token)
        } else {
            Issue.record("The window did not receive the notification's activation token")
        }
        #expect(rune_notify_linux_take_activation(testWindow, &token) == 0)

        var updated = note
        updated.title = "Two"
        updated.info = [("thread", "β")]
        updated.group = "dev.rune.chat"
        updated.expiresAfter = .milliseconds(3210)
        updated.urgency = .passive
        updated.sound = .default
        updated.image = .rgba(width: 1, height: 1, pixels: [10, 20, 30, 150])
        #expect(service.post(updated))
        #expect(event.wait(timeout: .now() + 5) == .success)
        #expect(clicks.withLock { $0.last?.input(for: "compose") } == "你好 🦦")
        #expect(clicks.withLock { $0.last?.get("thread") } == "β")
        #expect(clicks.withLock { $0.last?.id } == "n-🦦")
        let listed = DispatchSemaphore(value: 0)
        let summaries = NotifyLock(initialState: [DeliveredNotification]())
        service.delivered { values in
            summaries.withLock { $0 = values }
            listed.signal()
        }
        try #require(listed.wait(timeout: .now() + 5) == .success)
        #expect(summaries.withLock { $0 } == [DeliveredNotification(id: note.id, group: "dev.rune.chat", title: "Two")])
        service.removeGroup("dev.rune.chat")
        service.remove(ids: ["unknown"])
        #expect(service.post(note))
        #expect(event.wait(timeout: .now() + 5) == .success)
        #expect(clicks.withLock { $0.last?.action } == nil)
        #expect(clicks.withLock { $0.count } == 3)
        service.remove(ids: ["n-🦦"])
        // The fixture releases the daemon name, reacquires it with explicit
        // denial, then repeats with normal permissions. No polling from the
        // app should be required for any of these transitions.
        for _ in 0..<4 {
            try #require(changed.wait(timeout: .now() + 5) == .success)
        }
        #expect(changes.withLock { $0 } == [.allowed, .unavailable, .denied, .unavailable, .allowed])
        #expect(service.isAvailable)
    }
}
#endif
