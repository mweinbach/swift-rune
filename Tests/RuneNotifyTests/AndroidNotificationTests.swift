import Foundation
import Testing
@testable import RuneNotify

@Suite("Android notification taps and POST_NOTIFICATIONS")
struct AndroidNotificationTests {
    typealias Format = AndroidNotificationFormat

    @Test func urgencyAndSoundMapToDistinctChannelsAndLegacyPriority() {
        #expect(Format.channelID(sound: true, urgency: .passive) == "rune.notifications.silent")
        #expect(Format.channelID(sound: false, urgency: .active) == "rune.notifications.silent")
        #expect(Format.channelID(sound: true, urgency: .active) == "rune.notifications.default")
        #expect(Format.priority(sound: true, urgency: .passive) == -1)
        #expect(Format.priority(sound: false, urgency: .active) == -1)
        #expect(Format.priority(sound: true, urgency: .active) == 0)
        for urgency in [NotificationUrgency.timeSensitive, .critical] {
            #expect(Format.priority(sound: false, urgency: urgency) == 1)
            #expect(Format.channelID(sound: false, urgency: urgency) == "rune.notifications.urgent.silent")
            #expect(Format.channelID(sound: true, urgency: urgency) == "rune.notifications.urgent")
        }
    }

    #if !os(WASI)
    @Test func bitmapsAreRejectedBeforeCrossingTheAndroidBridge() {
        let image = NotificationImage.rgba(width: 1, height: 1, pixels: [255, 0, 0, 255])
        var bytes = Format.media(image)
        #expect(!bytes.isEmpty)
        guard bytes.count >= 24 else { return }
        #expect(Format.media(.jpeg(bytes)).isEmpty)
        bytes[17] = 1
        #expect(Format.media(.png(bytes)).isEmpty)
        #expect(Format.media(.png([])).isEmpty)
        #expect(Format.media(nil).isEmpty)
    }
    #endif

    @Test func channelNamesIconsAndStablePendingIntents() {
        #expect(Format.silentChannel == "rune.notifications.silent")
        #expect(Format.defaultChannel == "rune.notifications.default")
        #expect(Format.channelName(nil) == "Notifications")
        #expect(Format.channelName("\0  \r\n") == "Notifications")
        #expect(Format.channelName("  Me\0ssage\ns ") == "Messages")
        #expect(Format.channelName(String(repeating: "é", count: 81)).count == 80)
        #expect(Format.smallIcon(override: 42, application: 10, fallback: 20) == 42)
        #expect(Format.smallIcon(override: 0, application: 10, fallback: 20) == 10)
        #expect(Format.smallIcon(override: 0, application: 0, fallback: 20) == 20)
        #expect(Format.smallIcon(override: -1, application: 0, fallback: 0) == 0x0108_0093)
        #expect(Format.requestCode(for: "session-1") == 1_936_347_597)
        #expect(Format.requestCode(for: "session-2") == 1_886_014_740)
        #expect(Format.requestCode(for: "🚀\0") == 1_321_178_414)
        #expect(Set([Format.clickAction, Format.notificationID, Format.payloadExtra,
                     Format.actionExtra, Format.nonceExtra]).count == 5)
    }

    @Test func byteCountsPreserveSupplementaryUnicodeAndEmbeddedNULs() throws {
        let id = "ü:\n🚀\0"
        let info = [(":", "\0"), ("", ""), ("é", "🍎"), ("é", "二")]
        let payload = try #require(Format.encodePayload(id: id, info: info))
        #expect(payload == "rn1:9:ü:\n🚀\04:1::1:\00:0:2:é4:🍎2:é3:二")
        #expect(Format.decodePayload(payload) == NotificationClick(id: id, info: info))
        #expect(Format.decodePayload("rn1:0:0:") == NotificationClick(id: ""))
        #expect(Format.decodePayload("rn1:1:a1:1:k0:") == NotificationClick(id: "a", info: [("k", "")]))
    }

    @Test func boundsRejectOversizeAndMalformedDataBeforeAllocating() throws {
        let id = String(repeating: "x", count: Format.payloadLimit - 12)
        let exact = try #require(Format.encodePayload(id: id, info: []))
        #expect(exact.utf8.count == 65_536)
        #expect(Format.decodePayload(exact)?.id == id)
        #expect(Format.encodePayload(id: id + "!", info: []) == nil)
        #expect(Format.decodePayload(exact + "!") == nil)
        let info = Array(repeating: ("k", "v"), count: 256)
        let full = try #require(Format.encodePayload(id: "a", info: info))
        #expect(Format.decodePayload(full)?.info.count == 256)
        #expect(Format.encodePayload(id: "a", info: info + [("x", "y")]) == nil)
        for invalid in ["", "rn2:1:a0:", "rn1:-1:a0:", "rn1:+1:a0:", "rn1::a0:", "rn1:1:a",
                        "rn1:5:abc0:", "rn1:1:a0:trailing", "rn1:1:a1:1:k", "rn1:2:🚀0:",
                        "rn1:1:a257:", "rn1:" + String(repeating: "9", count: 300) + ":a0:"] {
            #expect(Format.decodePayload(invalid) == nil)
        }
    }

    @Test func tapExtractionHonorsIntentHistoryRecreationAndPayloadAuthority() throws {
        let raw = try #require(Format.encodePayload(id: "first", info: [("rune.action", "keep")]))
        var tap = Format.IntentTap(payload: raw, id: "second", action: "new", nonce: "abc")
        let (click, key) = try #require(tap.extract())
        #expect(click.id == "first")
        #expect(click.action == "keep")
        #expect(key == "first\0keep\0abc")
        tap.recreated = true
        #expect(tap.extract() == nil)
        tap.recreated = false
        tap.flags = 0x0010_0000 | 0x2000_0000
        #expect(tap.extract() == nil)
        tap.flags = 0x2000_0000
        tap.payload = "bad"
        #expect(tap.extract() == nil)
        tap.payload = nil
        #expect(tap.extract()?.0.action == "new")
        #expect(tap.extract()?.1 == "second\0new\0abc")
        tap.nonce = ""
        #expect(tap.extract()?.1 == nil)
        tap.id = ""
        #expect(tap.extract() == nil)
    }

    @Test func tapInboxQueuesLatestAndRemembersTwiceTheCapacity() {
        let inbox = NotificationClickInbox(maxPending: 2)
        let clicks = NotifyLock(initialState: [String]())
        for id in ["a", "b", "c", "d"] {
            #expect(inbox.receive(NotificationClick(id: id), key: id))
        }
        #expect(!inbox.receive(NotificationClick(id: "a"), key: "a"))
        inbox.setHandler { click in clicks.withLock { $0.append(click.id) } }
        #expect(clicks.withLock { $0 } == ["c", "d"])
        #expect(inbox.receive(NotificationClick(id: "e"), key: "e"))
        #expect(inbox.receive(NotificationClick(id: "a"), key: "a"))
        #expect(inbox.receive(NotificationClick(id: "e"), key: nil))
        #expect(clicks.withLock { $0 } == ["c", "d", "e", "a", "e"])
    }

    @Test func permissionMatrixAndPromptPolicy() throws {
        #expect(Format.PermissionProbe(packed: -1) == nil)
        for level: Int32 in [23, 24, 32, 33, 35] {
            for bits: Int32 in 0..<32 {
                let probe = try #require(Format.PermissionProbe(packed: (level << 5) | bits))
                let allowed = bits & 1 != 0 && (level < 33 || bits & 2 != 0)
                let fresh = level >= 33 && bits & 14 == 0
                #expect(probe.status == (allowed ? .allowed : fresh ? .notDetermined : .denied))
                let prompt = level >= 33 && bits & 18 == 16 && (bits & 8 == 0 || bits & 4 != 0)
                #expect(probe.shouldPrompt == prompt)
            }
        }
    }

    @Test func permissionRepliesFilterCodesAndUseMatchingGrantIndex() {
        let names = ["other", Format.permission]
        let code = Format.requestCode
        #expect(Format.permissionResult(code: 0, permissions: names, grants: [0, 0], enabled: true) == nil)
        #expect(Format.permissionResult(code: code, permissions: names, grants: [-1, 0], enabled: true) == .allowed)
        #expect(Format.permissionResult(code: code, permissions: names, grants: [0, 0], enabled: false) == .denied)
        #expect(Format.permissionResult(code: code, permissions: names, grants: [0, -1], enabled: true) == .denied)
        #expect(Format.permissionResult(code: code, permissions: names, grants: [0], enabled: true) == .denied)
    }

    @Test func concurrentRequestsLaunchOnePromptWithBoundedReentrantDelivery() {
        let requests = AndroidPermissionRequests()
        let results = NotifyLock(initialState: [NotificationPermission]())
        var launched = 0
        for _ in 0..<34 {
            requests.request({ answer in results.withLock { $0.append(answer) } }, launch: {
                launched += 1
                return true
            }, fallback: { .notDetermined })
        }
        #expect(launched == 1)
        #expect(results.withLock { $0 } == [.denied, .denied])
        requests.answer(.allowed)
        requests.answer(.denied)
        #expect(results.withLock { $0.filter { $0 == .allowed }.count } == 32)
        requests.request({ reply in
            #expect(reply == .notDetermined)
            requests.request({ second in results.withLock { $0.append(second) } }, launch: { true },
                             fallback: { .unavailable })
        }, launch: { false }, fallback: { .notDetermined })
        requests.answer(.provisional)
        #expect(results.withLock { $0.last } == .provisional)
    }
}
