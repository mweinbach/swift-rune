import Testing
@testable import RuneNotify

@Suite("Linux notification media and in-process delivery histories")
struct LinuxMediaTests {
    @Test func prioritiesAndSoundAreVersionedWhileGroupingIsOptional() {
        for (urgency, fdo, portal) in [(NotificationUrgency.passive, UInt8(0), "low"),
                                        (.active, 1, "normal"), (.timeSensitive, 2, "high"), (.critical, 2, "urgent")] {
            let note = Notification(id: "one", title: "One").sound(.default).urgency(urgency)
                .group("updates").avatar(.rgba(width: 1, height: 1, pixels: [0, 1, 2, 3]))
            let hints = LinuxNotificationFormat.fdoHints(for: note, desktopEntry: nil)
            #expect(hints["urgency"] == .byte(fdo))
            #expect(hints["suppress-sound"] == (fdo == 0 ? .bool(true) : nil))
            #expect(hints["category"] == .string("updates"))
            #expect(hints["x-canonical-private-synchronous"] == .string("updates"))
            #expect(hints["image-data"] == .imageData(width: 1, height: 1, rowStride: 4,
                                                      alpha: true, bitsPerSample: 8, channels: 4, pixels: [0,1,2,3]))
            for version: UInt32 in [1, 2] {
                let payload = LinuxNotificationFormat.portalVardict(for: note, version: version)
                #expect(payload["priority"] == .string(portal))
                #expect(payload["category"] == (version == 2 ? .string("updates") : nil))
                let sound: LinuxDBusValue = fdo == 0 ? .string("silent") : .string("default")
                #expect(payload["sound"] == (version == 2 ? sound : nil))
            }
        }
        #expect(LinuxNotificationFormat.fdoExpireTimeout(nil) == -1)
        #expect(LinuxNotificationFormat.fdoExpireTimeout(.zero) == -1)
        #expect(LinuxNotificationFormat.fdoExpireTimeout(.nanoseconds(20)) == 1)
        #expect(LinuxNotificationFormat.fdoExpireTimeout(.seconds(Int64.max)) == .max)
    }

    @Test func historyKeepsReplacementsAndFailedClosuresUntilExplicitlyRetired() {
        var fdo = LinuxFdoShown()
        var portal = LinuxPortalShown()
        let server = LinuxNotificationServerID(owner: ":3.1", number: 1)
        let alerts = ["x", "y", "z", "x"].enumerated().map { (i, id) in
            Notification(id: id, title: "Title \(i)").group(i == 2 ? nil : "chat")
        }
        for (i, alert) in alerts.enumerated() {
            let handle = alert.id == "x" ? server : .init(owner: ":3.1", number: UInt32(i + 1))
            fdo.record(alert, server: handle)
            portal.record(id: alert.id, group: alert.group, title: alert.title, info: [])
        }
        #expect(fdo.delivered() == portal.delivered())
        #expect(portal.delivered().map(\.title) == ["Title 1", "Title 2", "Title 3"])
        #expect(fdo.groupMembers("chat").map(\.id) == ["y", "x"])
        #expect(portal.groupIDs("chat") == ["y", "x"])
        #expect(portal.groupIDs("").isEmpty)
        fdo.remove(server)
        portal.remove(id: "x")
        #expect(fdo.delivered() == portal.delivered())
        #expect(fdo.groupMembers("chat").map(\.id) == ["y"])
    }
}
