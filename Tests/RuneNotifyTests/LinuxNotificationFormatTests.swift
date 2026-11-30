import Foundation
import Testing
@testable import RuneNotify

@Suite("Linux Notification Format Tests")
struct LinuxNotificationFormatTests {
    private static let allCaps = LinuxNotificationCaps(actions: true, markup: true)

    @Test func capsComeFromTheServerList() {
        let caps = LinuxNotificationCaps.fromList(["body", "actions", "body-markup"])
        #expect(caps == Self.allCaps)
        #expect(LinuxNotificationCaps.fromList(["body"]) == LinuxNotificationCaps())
    }

    @Test func actionsListTheDefaultThenButtonsButNoTextBoxes() {
        let n = Notification(id: "m-1", title: "New mail")
            .action(id: "archive", label: "Archive")
            .reply(id: "answer", placeholder: "Reply…", label: "Send")
        #expect(LinuxNotificationFormat.actions(for: n, caps: Self.allCaps) == ["default", "", "archive", "Archive"])
        #expect(LinuxNotificationFormat.actions(for: n, caps: LinuxNotificationCaps(actions: false, markup: true)).isEmpty)
    }

    @Test func bodyIsEscapedOnlyForAMarkupServer() {
        #expect(LinuxNotificationFormat.body(for: "a <b> & c", caps: Self.allCaps) == "a &lt;b&gt; &amp; c")
        #expect(LinuxNotificationFormat.body(for: "a <b> & c", caps: LinuxNotificationCaps()) == "a <b> & c")
    }

    @Test func aClickCarriesThePostedInfoItsButtonAndToken() {
        let info = [("message", "42")]
        let defaultClick = LinuxNotificationFormat.click(for: "m-1", info: info, key: "default", token: nil)
        #expect(defaultClick == NotificationClick(id: "m-1", info: info))
        #expect(defaultClick.action == nil)
        #expect(defaultClick.activationToken == nil)

        let buttonClick = LinuxNotificationFormat.click(for: "m-1", info: info, key: "archive", token: "tok")
        #expect(buttonClick.get("message") == "42")
        #expect(buttonClick.action == "archive")
        #expect(buttonClick.activationToken == "tok")
    }

    @Test func linuxPermissionMapsBackendAvailability() {
        #expect(LinuxNotificationFormat.permission(forAvailable: true) == .allowed)
        #expect(LinuxNotificationFormat.permission(forAvailable: false) == .unavailable)
    }

    @Test func flatpakDetectionChecksEnvAndMarkerFile() {
        #expect(!LinuxNotificationFormat.inFlatpak(flatpakID: nil, flatpakInfoExists: false))
        #expect(!LinuxNotificationFormat.inFlatpak(flatpakID: "", flatpakInfoExists: false))
        #expect(LinuxNotificationFormat.inFlatpak(flatpakID: "com.example.App", flatpakInfoExists: false))
        #expect(LinuxNotificationFormat.inFlatpak(flatpakID: nil, flatpakInfoExists: true))
        #expect(LinuxNotificationFormat.inFlatpak(flatpakID: "", flatpakInfoExists: true))
    }

    @Test func fdoSoundDefaultsToSuppressAndOptsIntoSoundName() {
        #expect(LinuxNotificationFormat.fdoSound(false) == .suppress)
        #expect(LinuxNotificationFormat.fdoSound(true) == .name("message-new-instant"))
        #expect(LinuxNotificationFormat.fdoSound(for: .none) == .suppress)
        #expect(LinuxNotificationFormat.fdoSound(for: .default) == .name("message-new-instant"))
        #expect(LinuxNotificationFormat.fdoSound(for: .named("bell")) == .name("bell"))
        #expect(LinuxNotificationFormat.fdoSound(for: .named("")) == .name("message-new-instant"))
    }

    @Test func portalSoundIsGatedOnPortalV2() {
        #expect(LinuxNotificationFormat.portalSound(version: 1, sound: false) == nil)
        #expect(LinuxNotificationFormat.portalSound(version: 1, sound: true) == nil)
        #expect(LinuxNotificationFormat.portalSound(version: 2, sound: false) == "silent")
        #expect(LinuxNotificationFormat.portalSound(version: 2, sound: true) == "default")
        #expect(LinuxNotificationFormat.portalSound(version: 3, sound: true) == "default")
    }

    @Test func portalPayloadCarriesPlainBodyButtonsAndVersionGatedSound() {
        let n = Notification(id: "m-2", title: "New message")
            .body("a <b> & c")
            .action(id: "archive", label: "Archive")
            .action(id: "app.open", label: "Open")
            .reply(id: "answer", placeholder: "Reply…", label: "Send")
            .sound(true)

        let v1 = LinuxNotificationFormat.portalPayload(for: n, version: 1)
        #expect(v1.id == "m-2")
        #expect(v1.title == "New message")
        #expect(v1.body == "a <b> & c")
        #expect(v1.defaultAction == "default")
        #expect(v1.sound == nil)
        #expect(v1.buttons == [
            LinuxPortalButton(label: "Archive", action: "archive"),
            LinuxPortalButton(label: "Open", action: "rune.action.app.open"),
        ])
        #expect(LinuxNotificationFormat.portalActionUnwire(v1.buttons[0].action) == "archive")
        #expect(LinuxNotificationFormat.portalActionUnwire(v1.buttons[1].action) == "app.open")

        let v2 = LinuxNotificationFormat.portalPayload(for: n, version: 2)
        #expect(v2.sound == "default")

        let silent = Notification(id: "m-3", title: "Quiet")
        let v2Silent = LinuxNotificationFormat.portalPayload(for: silent, version: 2)
        #expect(v2Silent.body == nil)
        #expect(v2Silent.buttons.isEmpty)
        #expect(v2Silent.sound == "silent")
    }

    @Test func portalShownReplacesRemovesAndBoundsEntries() {
        var shown = LinuxPortalShown(capacity: 2)
        shown.record(id: "a", info: [("k", "1")])
        shown.record(id: "b", info: [("k", "2")])
        // Updating "a" refreshes it so "b" is evicted next.
        shown.record(id: "a", info: [("k", "1b")])
        shown.record(id: "c", info: [("k", "3")])

        let infoA = shown.info(for: "a")
        #expect(infoA.count == 1 && infoA[0].0 == "k" && infoA[0].1 == "1b")
        #expect(shown.info(for: "b").isEmpty)
        let infoC = shown.info(for: "c")
        #expect(infoC.count == 1 && infoC[0].0 == "k" && infoC[0].1 == "3")

        shown.remove(id: "a")
        #expect(shown.info(for: "a").isEmpty)
    }

    @Test func linuxDBusHintsAndPortalVardictEncodeExpectedKeys() {
        let silent = Notification(id: "n-1", title: "Silent")
        let silentHints = LinuxNotificationFormat.fdoHints(for: silent, desktopEntry: "com.example.App")
        #expect(silentHints["suppress-sound"] == .bool(true))
        #expect(silentHints["sound-name"] == nil)
        #expect(silentHints["desktop-entry"] == .string("com.example.App"))

        let loud = Notification(id: "n-2", title: "Loud")
            .body("Ping")
            .action(id: "open", label: "Open")
            .sound(true)
        let loudHints = LinuxNotificationFormat.fdoHints(for: loud, desktopEntry: nil)
        #expect(loudHints["suppress-sound"] == nil)
        #expect(loudHints["sound-name"] == .string("message-new-instant"))
        #expect(loudHints["desktop-entry"] == nil)

        let v1 = LinuxNotificationFormat.portalVardict(for: loud, version: 1)
        #expect(v1["title"] == .string("Loud"))
        #expect(v1["body"] == .string("Ping"))
        #expect(v1["default-action"] == .string("default"))
        #expect(v1["buttons"] == .array([.dict(["label": .string("Open"), "action": .string("open")])]))
        #expect(v1["sound"] == nil)

        let v2 = LinuxNotificationFormat.portalVardict(for: loud, version: 2)
        #expect(v2["sound"] == .string("default"))

        let v2Silent = LinuxNotificationFormat.portalVardict(for: silent, version: 2)
        #expect(v2Silent["sound"] == .string("silent"))
        #expect(v2Silent["body"] == nil)
        #expect(v2Silent["buttons"] == nil)

        let params: [LinuxDBusValue] = [
            .string("ignored-target"),
            .dict(["activation-token": .string("xdg-tok-1")]),
        ]
        #expect(LinuxNotificationFormat.portalActivationToken(from: params) == "xdg-tok-1")
        #expect(LinuxNotificationFormat.portalActivationToken(from: []) == nil)
        #expect(LinuxNotificationFormat.portalActivationToken(from: [.dict(["activation-token": .string("")])]) == nil)
    }
}
