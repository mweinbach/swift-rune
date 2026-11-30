import Foundation
import Testing
@testable import RuneNotify
#if canImport(UserNotifications)
import ObjectiveC
import UserNotifications
#endif

@Suite("RuneNotify Tests")
struct RuneNotifyTests {
    #if canImport(UserNotifications)
    @Test func unbundledTestBinaryCannotPostToUserNotifications() {
        #expect(!UserNotificationsBackend.isBundledApp)
        #expect(!RuneNotify.isAvailable)
        let posted = RuneNotify.post(
            Notification(id: "n-1", title: "Response ready")
                .body("Fix the build")
        )
        #expect(!posted)
        RuneNotify.remove(ids: ["n-1"])
    }
    #endif

    @Test func notificationBuilderSetsAllFields() {
        let n = Notification(id: "build-1", title: "Build Finished")
            .subtitle("swift-rune")
            .body("All targets passed")
            .info("session", "ses_42")
            .info("workspace", "/tmp/proj")
            .action(id: "open", label: "Open")
            .reply(id: "reply", placeholder: "Type a message", label: "Send")
            .sound(.default)
            .urgency(.timeSensitive)
            .category("custom.cat")

        #expect(n.id == "build-1")
        #expect(n.title == "Build Finished")
        #expect(n.subtitle == "swift-rune")
        #expect(n.body == "All targets passed")
        #expect(n.info.count == 2)
        #expect(n.actions.count == 2)
        #expect(n.sound == .default)
        #expect(n.urgency == .timeSensitive)
        #expect(n.categoryIdentifier == "custom.cat")
    }

    @Test func mockBackendPostsReplacesRemovesAndDeliversClicks() {
        let mock = MockNotificationBackend()
        let service = NotificationService(backend: mock)

        let receivedClicks = NotifyLock(initialState: [NotificationClick]())
        service.onClick { click in
            receivedClicks.withLock { $0.append(click) }
        }

        let first = Notification(id: "n-1", title: "First")
            .body("Body 1")
            .info("session", "ses_1")
            .action(id: "view", label: "View")
            .reply(id: "reply", placeholder: "Reply...", label: "Send")

        #expect(service.post(first))
        #expect(mock.activeNotifications.count == 1)
        #expect(mock.registeredCategories.count == 1)

        // Posting with same ID replaces the active notification.
        let replacement = Notification(id: "n-1", title: "Updated")
            .body("Body 2")
            .info("session", "ses_2")
            .action(id: "view", label: "View")
            .reply(id: "reply", placeholder: "Reply...", label: "Send")

        #expect(service.post(replacement))
        #expect(mock.activeNotifications.count == 1)
        #expect(mock.activeNotifications[0].title == "Updated")
        #expect(mock.postedHistory.count == 2)

        // Default click
        let defaultClick = mock.simulateClick(notificationId: "n-1")
        #expect(defaultClick.id == "n-1")
        #expect(defaultClick.get("session") == "ses_2")
        #expect(defaultClick.action == nil)

        // Button + reply click
        let replyClick = mock.simulateClick(
            notificationId: "n-1",
            actionId: "reply",
            inputText: "Looks good!"
        )
        #expect(replyClick.action == "reply")
        #expect(replyClick.input(for: "reply") == "Looks good!")
        #expect(receivedClicks.withLock { $0.count } == 2)

        service.remove(ids: ["n-1"])
        #expect(mock.activeNotifications.isEmpty)
        #expect(mock.removedIds == ["n-1"])

        service.clearClickHandler()
        _ = mock.simulateClick(notificationId: "n-1")
        #expect(receivedClicks.withLock { $0.count } == 2)
    }

    @Test func mockBackendUnavailableAndFocusAndBringToFront() {
        let mock = MockNotificationBackend(available: false, appFocused: true)
        let service = NotificationService(backend: mock)

        #expect(!service.isAvailable)
        #expect(service.isAppFocused)
        #expect(!service.post(Notification(id: "x", title: "Should drop")))
        #expect(mock.activeNotifications.isEmpty)

        mock.setAvailable(true)
        mock.setAppFocused(false)
        #expect(service.isAvailable)
        #expect(!service.isAppFocused)

        service.bringToFront()
        #expect(mock.bringToFrontCount == 1)
    }

    @Test func categoryHasherIsDeterministicAndOrderSensitive() {
        let a1: [NotificationAction] = [.button(id: "ok", label: "OK")]
        let a2: [NotificationAction] = [.button(id: "ok", label: "OK")]
        let a3: [NotificationAction] = [.button(id: "cancel", label: "Cancel")]

        let h1 = NotificationCategoryHasher.identifier(for: a1)
        let h2 = NotificationCategoryHasher.identifier(for: a2)
        let h3 = NotificationCategoryHasher.identifier(for: a3)

        #expect(h1 == h2)
        #expect(h1 != h3)
        #expect(h1.hasPrefix("rune."))
    }

    #if canImport(UserNotifications)
    @Test func parseClickFiltersSystemActionsAndExtractsReplyText() {
        let defaultTap = UserNotificationsBackend.parseClick(
            identifier: "n-7",
            userInfo: ["session": "ses_7", "count": 42],
            actionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier",
            userText: nil
        )
        #expect(defaultTap.id == "n-7")
        #expect(defaultTap.get("session") == "ses_7")
        #expect(defaultTap.get("count") == nil)
        #expect(defaultTap.action == nil)

        let replyTap = UserNotificationsBackend.parseClick(
            identifier: "n-8",
            userInfo: ["session": "ses_8"],
            actionIdentifier: "reply-btn",
            userText: "Ship it"
        )
        #expect(replyTap.action == "reply-btn")
        #expect(replyTap.input(for: "reply-btn") == "Ship it")
    }

    @Test func aClickReachesTheHandlerAndCompletes() {
        let fakeClass: AnyClass = {
            if let existing = objc_getClass("RuneMacFakeNotificationResponse") as? AnyClass {
                return existing
            }
            let cls: AnyClass = objc_allocateClassPair(NSObject.self, "RuneMacFakeNotificationResponse", 0)!
            let selfImp: @convention(c) (AnyObject, Selector) -> AnyObject = { obj, _ in obj }
            let idImp: @convention(c) (AnyObject, Selector) -> AnyObject = { _, _ in "n-7" as NSString }
            let infoImp: @convention(c) (AnyObject, Selector) -> AnyObject = { _, _ in
                ["session": "ses_7", "server": "http://127.0.0.1:4096"] as NSDictionary
            }
            let actionImp: @convention(c) (AnyObject, Selector) -> AnyObject = { _, _ in
                "com.apple.UNNotificationDefaultActionIdentifier" as NSString
            }
            class_addMethod(cls, NSSelectorFromString("notification"), unsafeBitCast(selfImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("request"), unsafeBitCast(selfImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("content"), unsafeBitCast(selfImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("identifier"), unsafeBitCast(idImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("userInfo"), unsafeBitCast(infoImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("actionIdentifier"), unsafeBitCast(actionImp, to: IMP.self), "@@:")
            objc_registerClassPair(cls)
            return cls
        }()

        let got = NotifyLock(initialState: [NotificationClick]())
        let completed = NotifyLock(initialState: false)
        let backend = UserNotificationsBackend()
        backend.setClickHandler { click in
            got.withLock { $0.append(click) }
        }
        defer { backend.setClickHandler(nil) }

        let responseObject: NSObject = (fakeClass as! NSObject.Type).init()
        let centerObject = NSObject()
        let fakeResponse = Unmanaged<UNNotificationResponse>.fromOpaque(
            Unmanaged.passUnretained(responseObject).toOpaque()
        ).takeUnretainedValue()
        let fakeCenter = Unmanaged<UNUserNotificationCenter>.fromOpaque(
            Unmanaged.passUnretained(centerObject).toOpaque()
        ).takeUnretainedValue()
        backend.userNotificationCenter(fakeCenter, didReceive: fakeResponse) {
            completed.withLock { $0 = true }
        }

        let clicks = got.withLock { $0 }
        #expect(clicks.count == 1)
        #expect(clicks[0].id == "n-7")
        #expect(clicks[0].get("session") == "ses_7")
        #expect(clicks[0].info.count == 2)
        #expect(completed.withLock { $0 })
    }
    #endif

    @Test func registrationActivationAndCriticalUrgencyParity() throws {
        let mock = MockNotificationBackend()
        let service = NotificationService(backend: mock)
        let identity = NotificationIdentity(id: "dev.rune.test", name: "Rune Test")
            .icon("/tmp/rune.png")
            .activation("rune-notify")
        #expect(identity.iconPath == "/tmp/rune.png")

        service.register(identity)
        service.adopt(identity)
        try service.registerWithResult(identity).get()
        try service.adoptWithResult(identity).get()
        #expect(mock.registeredIdentity == identity)
        try service.serveActivations("{12345678-1234-1234-1234-1234567890ab}").get()
        #expect(service.waitActivation("{12345678-1234-1234-1234-1234567890ab}", timeout: 0.01) == nil)

        let click = service.clickFromURL("rune-notify://notification/n-99?session=ses_9&rune.action=open")
        #expect(click?.id == "n-99")
        #expect(click?.get("session") == "ses_9")
        #expect(click?.action == "open")
        #expect(service.clickFromURL("other-scheme://notification/n-99") == nil)

        let critical = Notification(id: "crit-1", title: "Urgent").urgency(.critical)
        #expect(service.post(critical))
        #expect(mock.activeNotifications.first?.urgency == .critical)

        #if !os(Windows)
        // Other hosts have no Windows COM activation class.
        #expect(RuneNotify.clickFromURL("rune-notify://notification/n-1") == nil)
        try RuneNotify.serveActivations("{00000000-0000-0000-0000-000000000000}").get()
        #expect(RuneNotify.waitActivation("{00000000-0000-0000-0000-000000000000}", timeout: 0) == nil)
        #endif
    }

    @Test func topLevelRuneNotifyWrappersAndLiveFocusCheckDoNotCrash() throws {
        #if os(Windows)
        // Full registration, shell activation and toast delivery run in a separate test process.
        #expect(RuneNotify.clickFromURL("https://example.com/") == nil)
        if case .success = RuneNotify.registerWithResult(NotificationIdentity(id: "invalid\\id", name: "")) {
            Issue.record("Windows accepted an invalid application identity")
        }
        #expect(RuneNotify.waitActivation("invalid class", timeout: 0) == nil)
        #else
        let identity = NotificationIdentity(id: "dev.rune.wrapper-test", name: "Rune Wrapper")
            .icon("/tmp/rune.png")
            .activation("rune-wrapper")

        RuneNotify.register(identity)
        try RuneNotify.registerWithResult(identity).get()
        RuneNotify.adopt(identity)
        try RuneNotify.adoptWithResult(identity).get()

        let liveService = NotificationService()
        #expect(liveService.isAppFocused == RuneNotify.isAppFocused)
        #expect(RuneNotify.isAppFocused == false || RuneNotify.isAppFocused == true)

        RuneNotify.onClick { _ in }
        defer { RuneNotify.shared.clearClickHandler() }

        let note = Notification(id: "wrap-1", title: "Wrapper").body("Body")
        _ = RuneNotify.post(note)
        RuneNotify.remove(ids: ["wrap-1"])
        RuneNotify.bringToFront()
        #expect(RuneNotify.clickFromURL("rune-wrapper://notification/wrap-1") == nil)
        try RuneNotify.serveActivations("{12345678-1234-1234-1234-1234567890ab}").get()
        #expect(RuneNotify.waitActivation("{12345678-1234-1234-1234-1234567890ab}", timeout: 0) == nil)
        #endif
    }

    @Test func linuxNotifySendBackendCliArgsAndErrorPaths() throws {
        struct RecordedCall: Sendable {
            let executable: String
            let arguments: [String]
        }
        enum StubError: Error { case failed }

        let calls = NotifyLock(initialState: [RecordedCall]())
        let backend = LinuxNotifySendBackend(isAvailable: true) { exe, args in
            calls.withLock { $0.append(RecordedCall(executable: exe.path, arguments: args)) }
        }

        // Empty app id fails validation.
        switch backend.register(NotificationIdentity(id: "", name: "Bad")) {
        case .success:
            Issue.record("Expected empty identity id to fail")
        case .failure:
            break
        }

        try backend.register(
            NotificationIdentity(id: "dev.rune.linux", name: "Rune Linux")
                .icon("/usr/share/icons/rune.png")
        ).get()

        let critical = Notification(id: "build-1", title: "Build Ready")
            .body("All green")
            .urgency(.critical)
            .action(id: "open", label: "Open App")
            .reply(id: "reply", placeholder: "Type...", label: "Reply")

        #expect(backend.post(critical))
        #expect(backend.post(critical))

        let recorded = calls.withLock { $0 }
        #expect(recorded.count == 2)
        #expect(recorded[0].executable == "/usr/bin/env")
        let args = recorded[0].arguments
        #expect(args.first == "notify-send")
        #expect(args.contains("--urgency=critical"))
        #expect(args.contains("--app-name=Rune Linux"))
        #expect(args.contains("--icon=/usr/share/icons/rune.png"))
        #expect(args.contains("--action=open=Open App"))
        #expect(args.contains("--action=reply=Reply"))
        let replaceArgs = args.filter { $0.hasPrefix("--replace-id=") }
        #expect(replaceArgs.count == 1)
        // Same notification id produces deterministic replace-id across posts.
        #expect(recorded[1].arguments.filter { $0.hasPrefix("--replace-id=") } == replaceArgs)
        let sepIndex = try #require(args.firstIndex(of: "--"))
        #expect(Array(args[(sepIndex + 1)...]) == ["Build Ready", "All green"])

        // Low and normal urgency mapping
        #expect(backend.buildArguments(for: Notification(id: "p", title: "Passive").urgency(.passive)).contains("--urgency=low"))
        #expect(backend.buildArguments(for: Notification(id: "a", title: "Active").urgency(.active)).contains("--urgency=normal"))

        // Unavailable backend drops without invoking runner.
        let unavailableCalls = NotifyLock(initialState: 0)
        let unavailable = LinuxNotifySendBackend(isAvailable: false) { _, _ in
            unavailableCalls.withLock { $0 += 1 }
        }
        #expect(!unavailable.post(critical))
        #expect(unavailableCalls.withLock { $0 } == 0)

        // Runner failure returns false.
        let failing = LinuxNotifySendBackend(isAvailable: true) { _, _ in
            throw StubError.failed
        }
        #expect(!failing.post(critical))
    }

    @Test func windowsToastBackendInvocationValidationAndErrorPaths() throws {
        struct RecordedCall: Sendable {
            let executable: String
            let arguments: [String]
        }
        enum StubError: Error { case powershellMissing }

        let calls = NotifyLock(initialState: [RecordedCall]())
        let backend = WindowsToastBackend(isAvailable: true) { exe, args in
            calls.withLock { $0.append(RecordedCall(executable: exe.lastPathComponent, arguments: args)) }
        }

        // Validation error paths matching upstream windows.rs.
        if case .success = backend.register(NotificationIdentity(id: "bad\\id", name: "Bad")) {
            Issue.record("Expected backslash in app id to fail")
        }
        if case .success = backend.adopt(NotificationIdentity(id: "dev.rune.win", name: "Win").activation("1bad")) {
            Issue.record("Expected invalid URL scheme to fail")
        }

        try backend.register(
            NotificationIdentity(id: "dev.rune.win", name: "Rune Win")
                .activation("RuneNotify")
        ).get()

        let click = backend.clickFromURL("runenotify://notification/n-5?session=s1&rune.action=view")
        #expect(click?.id == "n-5")
        #expect(click?.get("session") == "s1")
        #expect(click?.action == "view")
        #expect(backend.clickFromURL("other://notification/n-5") == nil)

        let note = Notification(id: "win-1", title: "Hi <User> & 'Co'")
            .body("Line '1' & 2")
        #expect(backend.post(note))

        let recorded = calls.withLock { $0 }
        #expect(recorded.count == 1)
        #expect(recorded[0].executable == "powershell.exe")
        #expect(recorded[0].arguments.prefix(3) == ["-NoProfile", "-NonInteractive", "-Command"])
        let script = recorded[0].arguments[3]
        #expect(script.contains("CreateToastNotifier('dev.rune.win')"))
        #expect(script.contains("Hi &lt;User&gt; &amp; &apos;Co&apos;"))
        #expect(script.contains("Line &apos;1&apos; &amp; 2"))

        // Error path: unavailable or runner throws -> post returns false.
        let unavailable = WindowsToastBackend(isAvailable: false) { _, _ in
            Issue.record("Unavailable backend should not run powershell.exe")
        }
        #expect(!unavailable.post(note))

        let failing = WindowsToastBackend(isAvailable: true) { _, _ in
            throw StubError.powershellMissing
        }
        #expect(!failing.post(note))
    }

    @Test func notificationSoundDefaultsFalseAndCanOptIn() {
        let silent = Notification(id: "n-1", title: "Quiet")
        #expect(!silent.isSoundEnabled)
        #expect(silent.sound == .none)

        let loud = silent.sound(true)
        #expect(loud.isSoundEnabled)
        #expect(loud.sound == .default)

        let mutedAgain = loud.sound(false)
        #expect(!mutedAgain.isSoundEnabled)
        #expect(mutedAgain.sound == .none)
    }

    @Test func permissionIsAllowedCoversAllowedAndProvisional() {
        #expect(NotificationPermission.allowed.isAllowed)
        #expect(NotificationPermission.provisional.isAllowed)
        #expect(!NotificationPermission.notDetermined.isAllowed)
        #expect(!NotificationPermission.denied.isAllowed)
        #expect(!NotificationPermission.unavailable.isAllowed)
    }

    @Test func unAuthorizationStatusMapsToPermission() {
        #expect(NotificationPermission.fromUNAuthorizationStatus(0) == .notDetermined)
        #expect(NotificationPermission.fromUNAuthorizationStatus(1) == .denied)
        #expect(NotificationPermission.fromUNAuthorizationStatus(2) == .allowed)
        #expect(NotificationPermission.fromUNAuthorizationStatus(3) == .provisional)
        #expect(NotificationPermission.fromUNAuthorizationStatus(4) == .allowed)
        #expect(NotificationPermission.fromUNAuthorizationStatus(-1) == .unavailable)
        #expect(NotificationPermission.fromUNAuthorizationStatus(99) == .unavailable)
    }

    #if !os(Linux)
    @Test func unavailableProcessReportsUnavailablePermission() async {
        let permResult = NotifyLock<NotificationPermission?>(initialState: nil)
        RuneNotify.permission { p in
            permResult.withLock { $0 = p }
        }
        #expect(permResult.withLock { $0 } == .unavailable)
        #expect(await RuneNotify.permission() == .unavailable)

        let reqResult = NotifyLock<NotificationPermission?>(initialState: nil)
        RuneNotify.requestPermission { p in
            reqResult.withLock { $0 = p }
        }
        #expect(reqResult.withLock { $0 } == .unavailable)
        #expect(await RuneNotify.requestPermission() == .unavailable)
    }
    #endif

    @Test func mockBackendPermissionAndActivationToken() async {
        let mock = MockNotificationBackend(available: true)
        let service = NotificationService(backend: mock)

        #expect(await service.permission() == .allowed)
        mock.setPermission(.notDetermined)
        #expect(await service.permission() == .notDetermined)
        mock.setRequestPermissionResult(.allowed)
        #expect(await service.requestPermission() == .allowed)
        #expect(mock.requestPermissionCount == 1)
        #expect(await service.permission() == .allowed)

        mock.setAvailable(false)
        #expect(await service.permission() == .unavailable)
        #expect(await service.requestPermission() == .unavailable)

        mock.setAvailable(true)
        _ = service.post(Notification(id: "tok-1", title: "Token"))
        let click = mock.simulateClick(notificationId: "tok-1", actionId: "open", activationToken: "xdg-token-42")
        #expect(click.activationToken == "xdg-token-42")
        #expect(click.action == "open")
    }

    #if canImport(UserNotifications)
    @Test func macosAuthOptionsIncludeSoundOnlyWhenRequested() {
        let badge: UInt = 1 << 0
        let sound: UInt = 1 << 1
        let alert: UInt = 1 << 2
        #expect(UserNotificationsBackend.authorizationOptions(sound: false).rawValue == (badge | alert))
        #expect(UserNotificationsBackend.authorizationOptions(sound: true).rawValue == (badge | alert | sound))
        #expect(UserNotificationsBackend.presentationOptions(hasSound: false) == [.list, .banner])
        #expect(UserNotificationsBackend.presentationOptions(hasSound: true) == [.list, .banner, .sound])
    }

    @Test func authorizationRequestsAlertAndBadgeWithoutSound() {
        final class SeenBox: @unchecked Sendable {
            static let shared = SeenBox()
            let lock = NSLock()
            var options: UInt = 0
        }

        let fakeClass: AnyClass = {
            if let existing = objc_getClass("RuneMacFakeCenter") as? AnyClass {
                return existing
            }
            let cls: AnyClass = objc_allocateClassPair(NSObject.self, "RuneMacFakeCenter", 0)!
            let imp: @convention(c) (AnyObject, Selector, UInt, @convention(block) (ObjCBool, AnyObject?) -> Void) -> Void = {
                _, _, options, done in
                SeenBox.shared.lock.lock()
                SeenBox.shared.options = options
                SeenBox.shared.lock.unlock()
                done(ObjCBool(false), nil)
            }
            class_addMethod(
                cls,
                NSSelectorFromString("requestAuthorizationWithOptions:completionHandler:"),
                unsafeBitCast(imp, to: IMP.self),
                "v@:Q@?"
            )
            objc_registerClassPair(cls)
            return cls
        }()

        SeenBox.shared.lock.lock()
        SeenBox.shared.options = 0
        SeenBox.shared.lock.unlock()

        let completed = NotifyLock(initialState: false)
        let center: NSObject = (fakeClass as! NSObject.Type).init()
        UserNotificationsBackend.requestAuthorization(on: center) { _, _ in
            completed.withLock { $0 = true }
        }

        let badge: UInt = 1 << 0
        let sound: UInt = 1 << 1
        let alert: UInt = 1 << 2
        SeenBox.shared.lock.lock()
        let options = SeenBox.shared.options
        SeenBox.shared.lock.unlock()

        #expect(completed.withLock { $0 })
        #expect((options & badge) != 0)
        #expect((options & alert) != 0)
        #expect((options & sound) == 0)
        #expect(options == (badge | alert))
    }

    @Test func macosPermissionReadsAuthorizationStatusFromCenter() {
        final class FakeSettingsState: @unchecked Sendable {
            static let shared = FakeSettingsState()
            let lock = NSLock()
            var status: Int = 0
            var passNull: Bool = false
        }

        let settingsClass: AnyClass = {
            if let existing = objc_getClass("RuneMacFakeNotificationSettings") as? AnyClass {
                return existing
            }
            let cls: AnyClass = objc_allocateClassPair(NSObject.self, "RuneMacFakeNotificationSettings", 0)!
            let statusImp: @convention(c) (AnyObject, Selector) -> Int = { _, _ in
                FakeSettingsState.shared.lock.lock()
                defer { FakeSettingsState.shared.lock.unlock() }
                return FakeSettingsState.shared.status
            }
            class_addMethod(
                cls,
                NSSelectorFromString("authorizationStatus"),
                unsafeBitCast(statusImp, to: IMP.self),
                "q@:"
            )
            objc_registerClassPair(cls)
            return cls
        }()

        let centerClass: AnyClass = {
            if let existing = objc_getClass("RuneMacFakeSettingsCenter") as? AnyClass {
                return existing
            }
            let cls: AnyClass = objc_allocateClassPair(NSObject.self, "RuneMacFakeSettingsCenter", 0)!
            let getImp: @convention(c) (AnyObject, Selector, @convention(block) (AnyObject?) -> Void) -> Void = {
                _, _, done in
                FakeSettingsState.shared.lock.lock()
                let isNull = FakeSettingsState.shared.passNull
                FakeSettingsState.shared.lock.unlock()
                if isNull {
                    done(nil)
                    return
                }
                let cls = objc_getClass("RuneMacFakeNotificationSettings") as! NSObject.Type
                done(cls.init())
            }
            class_addMethod(
                cls,
                NSSelectorFromString("getNotificationSettingsWithCompletionHandler:"),
                unsafeBitCast(getImp, to: IMP.self),
                "v@:@?"
            )
            objc_registerClassPair(cls)
            return cls
        }()
        _ = settingsClass

        let cases: [(Int, Bool, NotificationPermission)] = [
            (0, false, .notDetermined),
            (1, false, .denied),
            (2, false, .allowed),
            (3, false, .provisional),
            (4, false, .allowed),
            (0, true, .unavailable),
        ]
        for (raw, passNull, expected) in cases {
            FakeSettingsState.shared.lock.lock()
            FakeSettingsState.shared.status = raw
            FakeSettingsState.shared.passNull = passNull
            FakeSettingsState.shared.lock.unlock()

            let got = NotifyLock<NotificationPermission?>(initialState: nil)
            let center: NSObject = (centerClass as! NSObject.Type).init()
            UserNotificationsBackend.readPermission(on: center) { perm in
                got.withLock { $0 = perm }
            }
            #expect(got.withLock { $0 } == expected)
        }
    }

    @Test func macosRequestPermissionRequestsAlertAndBadgeAndMapsResult() {
        final class FakeReqState: @unchecked Sendable {
            static let shared = FakeReqState()
            let lock = NSLock()
            var seenOptions: UInt = 0
            var grant: Bool = false
        }

        let centerClass: AnyClass = {
            if let existing = objc_getClass("RuneMacFakeRequestPermCenter") as? AnyClass {
                return existing
            }
            let cls: AnyClass = objc_allocateClassPair(NSObject.self, "RuneMacFakeRequestPermCenter", 0)!
            let reqImp: @convention(c) (AnyObject, Selector, UInt, @convention(block) (ObjCBool, AnyObject?) -> Void) -> Void = {
                _, _, options, done in
                FakeReqState.shared.lock.lock()
                FakeReqState.shared.seenOptions = options
                let grant = FakeReqState.shared.grant
                FakeReqState.shared.lock.unlock()
                done(ObjCBool(grant), nil)
            }
            class_addMethod(
                cls,
                NSSelectorFromString("requestAuthorizationWithOptions:completionHandler:"),
                unsafeBitCast(reqImp, to: IMP.self),
                "v@:Q@?"
            )
            objc_registerClassPair(cls)
            return cls
        }()

        for (grant, expected) in [(true, NotificationPermission.allowed), (false, NotificationPermission.denied)] {
            FakeReqState.shared.lock.lock()
            FakeReqState.shared.seenOptions = 0
            FakeReqState.shared.grant = grant
            FakeReqState.shared.lock.unlock()

            let got = NotifyLock<NotificationPermission?>(initialState: nil)
            let center: NSObject = (centerClass as! NSObject.Type).init()
            UserNotificationsBackend.requestPermission(on: center) { perm in
                got.withLock { $0 = perm }
            }

            FakeReqState.shared.lock.lock()
            let seen = FakeReqState.shared.seenOptions
            FakeReqState.shared.lock.unlock()

            #expect(got.withLock { $0 } == expected)
            #expect(seen == UserNotificationsBackend.authorizationOptions(sound: false).rawValue)
        }
    }

    @Test("a_handler_that_installs_another_completes_and_installs_it (UserNotificationsBackend)")
    func userNotificationsReentrantOnClickReplacementCompletes() {
        let fakeClass: AnyClass = {
            if let existing = objc_getClass("RuneMacFakeReentrantNotificationResponse") as? AnyClass {
                return existing
            }
            let cls: AnyClass = objc_allocateClassPair(NSObject.self, "RuneMacFakeReentrantNotificationResponse", 0)!
            let selfImp: @convention(c) (AnyObject, Selector) -> AnyObject = { obj, _ in obj }
            let idImp: @convention(c) (AnyObject, Selector) -> AnyObject = { _, _ in "n-reentrant" as NSString }
            let infoImp: @convention(c) (AnyObject, Selector) -> AnyObject = { _, _ in NSDictionary() }
            let actionImp: @convention(c) (AnyObject, Selector) -> AnyObject = { _, _ in
                "com.apple.UNNotificationDefaultActionIdentifier" as NSString
            }
            class_addMethod(cls, NSSelectorFromString("notification"), unsafeBitCast(selfImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("request"), unsafeBitCast(selfImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("content"), unsafeBitCast(selfImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("identifier"), unsafeBitCast(idImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("userInfo"), unsafeBitCast(infoImp, to: IMP.self), "@@:")
            class_addMethod(cls, NSSelectorFromString("actionIdentifier"), unsafeBitCast(actionImp, to: IMP.self), "@@:")
            objc_registerClassPair(cls)
            return cls
        }()

        let backend = UserNotificationsBackend()
        let seen = NotifyLock(initialState: [String]())
        backend.setClickHandler { _ in
            backend.setClickHandler { click in
                seen.withLock { $0.append(click.id) }
            }
        }
        defer { backend.setClickHandler(nil) }

        let responseObject: NSObject = (fakeClass as! NSObject.Type).init()
        let centerObject = NSObject()
        let fakeResponse = Unmanaged<UNNotificationResponse>.fromOpaque(
            Unmanaged.passUnretained(responseObject).toOpaque()
        ).takeUnretainedValue()
        let fakeCenter = Unmanaged<UNUserNotificationCenter>.fromOpaque(
            Unmanaged.passUnretained(centerObject).toOpaque()
        ).takeUnretainedValue()

        let firstDone = NotifyLock(initialState: false)
        backend.userNotificationCenter(fakeCenter, didReceive: fakeResponse) {
            firstDone.withLock { $0 = true }
        }
        #expect(firstDone.withLock { $0 })
        #expect(seen.withLock { $0 }.isEmpty)

        let secondDone = NotifyLock(initialState: false)
        backend.userNotificationCenter(fakeCenter, didReceive: fakeResponse) {
            secondDone.withLock { $0 = true }
        }
        #expect(secondDone.withLock { $0 })
        #expect(seen.withLock { $0 } == ["n-reentrant"])
    }

    @Test("throwing_completion_callbacks_are_caught_inside_objc_blocks_and_post_on_dispatches_once")
    func throwingCompletionCallbacksAreCaughtInsideObjCBlocksAndPostOnDispatchesOnce() {
        enum CallbackFailure: Error { case boom }

        let centerClass: AnyClass = {
            if let existing = objc_getClass("RuneMacCatchingCompletionCenter") as? AnyClass {
                return existing
            }
            let cls: AnyClass = objc_allocateClassPair(NSObject.self, "RuneMacCatchingCompletionCenter", 0)!
            let getSettingsImp: @convention(c) (AnyObject, Selector, @convention(block) (AnyObject?) -> Void) -> Void = { _, _, done in
                done(nil)
            }
            let requestAuthImp: @convention(c) (AnyObject, Selector, UInt, @convention(block) (ObjCBool, AnyObject?) -> Void) -> Void = { _, _, _, done in
                done(ObjCBool(true), nil)
                done(ObjCBool(true), nil)
            }
            class_addMethod(
                cls,
                NSSelectorFromString("getNotificationSettingsWithCompletionHandler:"),
                unsafeBitCast(getSettingsImp, to: IMP.self),
                "v@:@?"
            )
            class_addMethod(
                cls,
                NSSelectorFromString("requestAuthorizationWithOptions:completionHandler:"),
                unsafeBitCast(requestAuthImp, to: IMP.self),
                "v@:Q@?"
            )
            objc_registerClassPair(cls)
            return cls
        }()

        let center = (centerClass as! NSObject.Type).init()

        let readStatus = NotifyLock<NotificationPermission?>(initialState: nil)
        UserNotificationsBackend.readPermission(on: center) { status in
            readStatus.withLock { $0 = status }
            throw CallbackFailure.boom
        }
        #expect(readStatus.withLock { $0 } == .unavailable)

        let reqStatus = NotifyLock<NotificationPermission?>(initialState: nil)
        UserNotificationsBackend.requestPermission(on: center) { status in
            reqStatus.withLock { $0 = status }
            throw CallbackFailure.boom
        }
        #expect(reqStatus.withLock { $0 } == .allowed)

        let added = NotifyLock<[String]>(initialState: [])
        UserNotificationsBackend.postOn(
            center: center,
            notification: Notification(id: "n-throw", title: "Title")
        ) { note in
            added.withLock { $0.append(note.id) }
            throw CallbackFailure.boom
        }
        #expect(added.withLock { $0 } == ["n-throw"], "postOn invokes add once when authorized and catches thrown errors")
    }
    #endif

    @Test("a_handler_that_installs_another_completes_and_installs_it")
    func aHandlerThatInstallsAnotherCompletesAndInstallsIt() {
        let mock = MockNotificationBackend()
        let service = NotificationService(backend: mock)
        let seen = NotifyLock(initialState: [String]())

        service.onClick { _ in
            service.onClick { click in
                seen.withLock { $0.append(click.id) }
            }
        }

        _ = mock.simulateClick(notificationId: "n-1")
        #expect(seen.withLock { $0 }.isEmpty)

        _ = mock.simulateClick(notificationId: "n-2")
        #expect(seen.withLock { $0 } == ["n-2"])
    }

    @Test("bounded_category_store_caps_at_64_and_evicts_oldest")
    func boundedCategoryStoreCapsAt64AndEvictsOldest() {
        let store = BoundedCategoryStore<String>(limit: BoundedCategoryStore<String>.defaultLimit)
        #expect(BoundedCategoryStore<String>.defaultLimit == 64)

        var appliedCounts: [Int] = []
        for i in 0..<64 {
            let inserted = store.registerIfNeeded(
                id: "cat-\(i)",
                make: { "val-\(i)" },
                apply: { appliedCounts.append($0.count) }
            )
            #expect(inserted)
        }
        #expect(store.count == 64)
        #expect(appliedCounts.last == 64)

        // Duplicate registration is a no-op and does not invoke apply or evict.
        let dup = store.registerIfNeeded(
            id: "cat-10",
            make: { "dup" },
            apply: { _ in Issue.record("Duplicate category should not re-apply") }
        )
        #expect(!dup)
        #expect(store.count == 64)

        // Adding a 65th evicts the oldest ("cat-0") and retains 64 items ending in "cat-64".
        let inserted65 = store.registerIfNeeded(
            id: "cat-64",
            make: { "val-64" },
            apply: { all in
                #expect(all.count == 64)
                #expect(all.first == "val-1")
                #expect(all.last == "val-64")
            }
        )
        #expect(inserted65)
        #expect(store.ids.first == "cat-1")
        #expect(store.ids.last == "cat-64")
        #expect(store.count == 64)
    }
}
