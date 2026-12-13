import Testing
@testable import RuneNotify

@Suite("Notification expiry and concurrent replacement")
struct NotificationExpiryTests {
    @Test func timeoutUnitsStayPositiveAndSaturateAtTheNativeBoundary() {
        #expect(NotificationExpiry.milliseconds(nil) == nil)
        #expect(NotificationExpiry.milliseconds(.zero) == nil)
        #expect(NotificationExpiry.milliseconds(.nanoseconds(-1)) == nil)
        #expect(NotificationExpiry.milliseconds(.nanoseconds(1)) == 1)
        #expect(NotificationExpiry.milliseconds(.microseconds(2999)) == 2)
        #expect(NotificationExpiry.nanoseconds(.seconds(3)) == 3_000_000_000)
        #expect(NotificationExpiry.milliseconds32(.seconds(Int64.max)) == Int32.max)
        #expect(NotificationExpiry.milliseconds(.seconds(Int64.max)) == Int64.max)
        #expect(NotificationExpiry.nanoseconds(.seconds(Int64.max)) == Int64.max)
        #expect(NotificationExpiry.expirationFileTime(now: 2000, duration: .nanoseconds(101)) == 2002)
        #expect(NotificationExpiry.expirationFileTime(now: .max - 1, duration: .seconds(2)) == Int64.max)
    }

    @Test func pendingAndTimerTokensCannotRetireNewerPosts() {
        var pending = PendingNotificationGenerations(capacity: 2)
        let older = pending.post("é")
        let second = pending.post("e\u{301}")
        let replacement = pending.post("é")
        #expect({ !pending.complete("é", older) }())
        #expect(pending.isCurrent("e\u{301}", second))
        let third = pending.post("third")
        #expect(!pending.isCurrent("e\u{301}", second))
        #expect({ pending.complete("é", replacement) }())
        #expect({ !pending.complete("é", replacement) }())
        pending.remove("third")
        #expect({ !pending.complete("third", third) }())
        #expect(pending.count == 0)

        var timers = NotificationExpiryTracker()
        let first = timers.arm("alert", nowMS: 1010, ttl: .seconds(10))
        let new = timers.arm("alert", nowMS: 1020, ttl: .seconds(10))
        #expect({ !timers.complete("alert", first.token) }())
        timers.cancel("alert")
        #expect({ !timers.complete("alert", new.token) }())
    }

    @Test func sweepsOnlyExpiredEntriesAndKeepsOverFiveHundredLiveTimers() {
        var timers = NotificationExpiryTracker()
        var posted = [UInt64]()
        for i in 0..<601 {
            let result = timers.arm("a\(i)", nowMS: 1, ttl: .seconds(60))
            #expect(result.expired.isEmpty)
            posted.append(result.token)
        }
        #expect(timers.count == 601)
        for i in posted.indices {
            #expect({ timers.complete("a\(i)", posted[i]) }())
        }
        #expect(timers.count == 0)
        posted.removeAll()
        for i in 0..<522 {
            let ttl: Duration = i < 512 ? .milliseconds(1) : .seconds(60)
            posted.append(timers.arm("a\(i)", nowMS: 2, ttl: ttl).token)
        }
        let replacement = timers.arm("a0", nowMS: 10_002, ttl: .seconds(60))
        #expect(replacement.expired == (1..<512).map { "a\($0)" })
        #expect(timers.count == 11)
        #expect({ !timers.complete("a0", posted[0]) }())
        #expect({ !timers.complete("a1", posted[1]) }())
        #expect({ timers.complete("a0", replacement.token) }())
        #expect(timers.count == 10)
    }
}
