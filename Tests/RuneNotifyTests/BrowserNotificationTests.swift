import Foundation
import Testing
@testable import RuneNotify

@Suite struct BrowserNotificationTests {
    @Test func defaultsStaySilentAndAnonymous() {
        let option = BrowserNotificationMessage(Notification(id: "", title: "Title"))
        #expect(option.title == "Title")
        #expect(option.body == nil)
        #expect(option.tag == nil)
        #expect(option.silent)
        #expect(!option.requireInteraction)
        #expect(option.iconType == nil)
        #expect(option.imageType == nil)
        #expect(option.expiresAfter == nil)
    }

    @Test func tagPrefersExplicitGroupAndInterruptionMatchesTheSystemUrgency() {
        let value = Notification(id: "x", title: "Title", body: "Body", sound: .default)
        let plain = BrowserNotificationMessage(value.group(""))
        #expect(plain.tag == "x")
        #expect(plain.body == "Body")
        #expect(!plain.silent)
        #expect(!plain.requireInteraction)
        let muted = BrowserNotificationMessage(value.urgency(.low))
        #expect(muted.silent)
        #expect(!muted.requireInteraction)
        for urgency in [NotificationUrgency.timeSensitive, .critical] {
            let urgent = BrowserNotificationMessage(value.urgency(urgency).group("bundle"))
            #expect(urgent.tag == "bundle")
            #expect(urgent.requireInteraction)
            #expect(!urgent.silent)
        }
    }

    @Test func exactClickPairsSurviveEncodingWithoutDictionaryCoalescing() throws {
        let info = [("dup", "e\u{301}"), ("dup", "é"), ("", "🦊")]
        let value = Notification(id: "a\u{0}b", title: "Title", info: info)
        let encoded = try JSONEncoder().encode(BrowserNotificationMessage(value))
        let clicked = try #require(BrowserNotificationMessage.click(encoded))
        #expect(clicked.id == value.id)
        #expect(clicked.info.count == info.count)
        for (pair, original) in zip(clicked.info, info) {
            #expect(pair.0.utf8.elementsEqual(original.0.utf8))
            #expect(pair.1.utf8.elementsEqual(original.1.utf8))
        }
        #expect(BrowserNotificationMessage.click(Data(#"{"id":"x","info":[["short"]]}"#.utf8)) == nil)
    }

    @Test func millisecondsAndPermissionBounds() {
        let value = Notification(id: "n", title: "Title")
        #expect(BrowserNotificationMessage(value.expiresAfter(Duration.zero)).expiresAfter == nil)
        #expect(BrowserNotificationMessage(value.expiresAfter(.nanoseconds(1))).expiresAfter == 1)
        #expect(BrowserNotificationMessage(value.expiresAfter(.milliseconds(120))).expiresAfter == 120)
        #expect(BrowserNotificationMessage(value.expiresAfter(.seconds(Int64.max))).expiresAfter == UInt32.max)
        #expect(BrowserNotificationMessage.permission(1) == .allowed)
        #expect(BrowserNotificationMessage.permission(2) == .denied)
        #expect(BrowserNotificationMessage.permission(3) == .notDetermined)
        #expect(BrowserNotificationMessage.permission(4) == .unavailable)
    }
}
