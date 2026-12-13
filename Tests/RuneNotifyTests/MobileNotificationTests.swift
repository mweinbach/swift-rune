import Testing
@testable import RuneNotify
#if canImport(Dispatch)
import Dispatch
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

@Suite("Mobile notification delivery and permission changes")
struct MobileNotificationTests {
    @Test func permissionsAreSnapshotsAndReentrantObserversOnlySeeChanges() {
        let backend = MockNotificationBackend()
        let service = NotificationService(backend: backend)
        let changes = NotifyLock(initialState: [NotificationPermission]())
        service.onPermissionChange { status in
            changes.withLock { $0.append(status) }
            service.permission { #expect($0 == status) }
            if status == .denied {
                service.onPermissionChange { next in changes.withLock { $0.append(next) } }
            }
        }
        service.prepare()
        backend.setPermission(.allowed)
        backend.setPermission(.denied)
        backend.setPermission(.denied)
        backend.setAvailable(false)
        backend.setPermission(.provisional)
        backend.setAvailable(true)
        backend.setRequestPermissionResult(.allowed)
        service.requestPermission { #expect($0 == .allowed) }
        service.clearPermissionChangeHandler()
        backend.setPermission(.denied)
        #expect(changes.withLock { $0 } == [.denied, .unavailable, .provisional, .allowed])
        #expect(!service.setBadge(13))
        #expect(!service.clearBadge())
        #expect(service.setClickRetention(20) == 0)
        #expect(NotificationPermission.fromUNAuthorizationStatus(4) == .allowed)
        #expect(NotificationPermission.fromUNAuthorizationStatus(5) == .unavailable)
    }

    @Test func bundleSanitizationAndCategoryIdentity() {
        #expect(IOSNotificationFormat.bundled(id: "org.example", path: "/Test.app"))
        #expect(!IOSNotificationFormat.bundled(id: "", path: "/Test.app"))
        #expect(!IOSNotificationFormat.bundled(id: "org.example", path: "/Test.appex"))
        let buttons: [NotificationAction] = [.button(id: "answer", label: "Answer"),
            .reply(id: "text", placeholder: "Say hi", label: "Send")]
        #expect(IOSNotificationFormat.categoryID([]) == nil)
        #expect(IOSNotificationFormat.categoryID(buttons) == "rune.252cbbcb889e6d6d")
        let ten = Array(repeating: buttons, count: 5).flatMap { $0 }
        #expect(IOSNotificationFormat.categoryID(ten) == IOSNotificationFormat.categoryID(ten + buttons))
        let note = Notification(id: "id\0x", title: "he\0llo")
            .subtitle("be\0ta").body("\0🎶\0").info("a\0", "\0b")
            .reply(id: "re\0ply", placeholder: "\0say", label: "s\0end")
            .sound(.named("sound\0name"))
        let clean = IOSNotificationFormat.clean(note)
        #expect(clean.id == "idx" && clean.title == "hello" && clean.subtitle == "beta")
        #expect(clean.body == "🎶" && clean.info.first?.0 == "a" && clean.info.first?.1 == "b")
        #expect(clean.actions == [.reply(id: "reply", placeholder: "say", label: "send")])
        #expect(clean.sound == .named("soundname"))
        #expect(clean.categoryIdentifier == IOSNotificationFormat.categoryID(note.actions))
    }

    @Test func actionAndReplyFilterSystemResponses() throws {
        let info = [("z", "2"), ("a", "1")]
        let tap = IOSNotificationFormat.click(id: "id", info: info,
            action: "com.apple.UNNotificationDefaultActionIdentifier", text: "ignored")
        #expect(tap == NotificationClick(id: "id", info: info.reversed()))
        #expect(IOSNotificationFormat.click(id: "id", info: info,
            action: IOSNotificationFormat.dismissAction, text: nil) == nil)
        let reply = try #require(IOSNotificationFormat.click(id: "id", info: info, action: "go", text: "√"))
        #expect(reply.action == "go" && reply.input(for: "go") == "√")
        #expect(reply.info.map(\.0) == ["a", "z", "rune.input.go", "rune.action"])
    }

    @Test func finiteDateAndActionArePartOfResponseIdentity() {
        func key(_ seconds: Double?, _ action: String? = nil) -> String? {
            IOSNotificationFormat.responseKey(id: "n", action: action, seconds: seconds)
        }
        #expect(key(nil) == nil && key(.nan) == nil && key(-.infinity) == nil)
        #expect(key(0) == key(-0.0))
        #expect(key(1) != key(1, "go"))
        #expect(key(1) != key(1.nextUp))
        #expect(key(1, "go") == "n\0go\u{0}3ff0000000000000")
    }

    @Test func coldClicksDrainOnceAndSeeHandlerReplacement() {
        let inbox = NotificationClickInbox(maxPending: 3)
        let got = NotifyLock(initialState: [String]())
        for id in ["expired", "a", "a", "b", "c"] {
            inbox.receive(.init(id: id), key: id)
        }
        inbox.setHandler { click in
            got.withLock { $0.append("original:" + click.id) }
            inbox.setHandler { click in got.withLock { $0.append("replacement:" + click.id) } }
        }
        inbox.receive(.init(id: "c"), key: "c")
        inbox.receive(.init(id: "c"), key: "new")
        inbox.setHandler { _ in Issue.record("Replacing the handler must not replay pending taps") }
        #expect(got.withLock { $0 } == ["original:a", "replacement:b", "replacement:c", "replacement:c"])
    }

    @Test func zeroCapacityDisablesStorageAndDeduplication() {
        let inbox = NotificationClickInbox(maxPending: 0)
        inbox.receive(.init(id: "old"), key: "dup")
        let got = NotifyLock(initialState: [String]())
        inbox.setHandler { click in got.withLock { $0.append(click.id) } }
        inbox.receive(.init(id: "a"), key: "dup")
        inbox.receive(.init(id: "b"), key: "dup")
        #expect(got.withLock { $0 } == ["a", "b"])
    }

    #if canImport(Dispatch)
    @Test func concurrentRegistrationAndDeliveryAreLossless() {
        let inbox = NotificationClickInbox(maxPending: 512)
        let got = NotifyLock(initialState: [String]())
        DispatchQueue.concurrentPerform(iterations: 512) { index in
            if index.isMultiple(of: 16) {
                inbox.setHandler { click in got.withLock { $0.append(click.id) } }
            }
            inbox.receive(.init(id: String(index)), key: String(index))
            inbox.receive(.init(id: String(index)), key: String(index))
        }
        #expect(got.withLock { $0.count } == 512)
        #expect(got.withLock { Set($0) } == Set((0..<512).map(String.init)))
    }
    #endif

    #if canImport(UserNotifications)
    @Test func foregroundPresentationRespectsSoundAndBadge() {
        for sound in [true, false] {
            for badge in [true, false] {
                let options = UserNotificationsBackend.presentationOptions(hasSound: sound, hasBadge: badge)
                #expect(options.contains([.list, .banner]))
                #expect(options.contains(.sound) == sound)
                #expect(options.contains(.badge) == badge)
            }
        }
    }
    #endif
}
