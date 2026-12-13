import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Android ACTION_VIEW dispatch")
struct AndroidIncomingLinkTests {
    private final class Log: @unchecked Sendable {
        var seen: [String] = []
        var atOpen: [Int] = []
        var frames = 0
        var wakes = 0
    }

    private func page(_ key: String, recording log: Log? = nil) -> AnyWindowSpec {
        var app = App(title: key, size: Vec2(200, 180), state: 0) { _, _ in
            log?.frames += 1
            return el().sizeFull()
        }
        if let log {
            app = app.onOpenUrl { state, url, _ in
                state += 1
                log.seen.append(url)
                log.atOpen.append(log.frames)
            }
        }
        return AppWindowSpec.fromApp(key, app).boxed()
    }

    @Test func coldLaunchDrainsOnceBeforeFirstDrawAndRejectsRecreationAndHistory() {
        let log = Log()
        let host = AndroidHostCoordinator()
        let links = host.pages.links
        let url = "myapp://callback?code=once"
        #expect(links.dispatchViewIntent(source: .create(recreated: false),
                                      action: AndroidLinks.actionView, flags: 0, data: url))
        #expect(!links.dispatchViewIntent(source: .create(recreated: true),
                                       action: AndroidLinks.actionView, flags: 0, data: url))
        #expect(!links.dispatchViewIntent(source: .newIntent, action: AndroidLinks.actionView,
                                       flags: AndroidLinks.launchedFromHistory | 0x1000_0000, data: url))
        #expect(links.dispatchViewIntent(source: .newIntent, action: AndroidLinks.actionView,
                                      flags: 0, data: "  myapp://next "))
        host.pages.setInitial([page("main", recording: log)])
        #expect(log.frames == 0)
        host.handle(.started)
        host.handle(.resumed)
        host.handle(.surfaceCreated(widthPx: 400, heightPx: 360, scale: 2, dark: false))
        host.handle(.frame)
        #expect(log.frames > 0)
        #expect(log.seen == [url, "myapp://next"])
        #expect(log.atOpen == [0, 0])
        _ = host.pages.stepTopFrame()
        #expect(log.seen.count == 2)
    }

    @Test func warmDeliveryWakesAndAllowsSameURLAgain() {
        let log = Log()
        let pages = AndroidPageStack(waker: Waker { log.wakes += 1 })
        pages.setInitial([page("main", recording: log)])
        let view = #"{"action":"android.intent.action.VIEW","flags":-2147483648,"created":false,"recreated":false,"data":"myapp://item/🚀"}"#
        let before = log.wakes
        for expected in 1...2 {
            #expect(pages.links.receive(Data(view.utf8)))
            #expect(log.wakes == before + expected)
            #expect(pages.pump())
            #expect(log.seen == Array(repeating: "myapp://item/🚀", count: expected))
        }
        #expect(!pages.links.receive(Data("{}".utf8)))
    }

    @Test func noListenerDropsOldURLsAndShutdownDisconnectsSecondaryPage() {
        let old = Log(), next = Log()
        let pages = AndroidPageStack()
        func send(_ url: String) -> Bool {
            pages.links.dispatchViewIntent(source: .newIntent, action: AndroidLinks.actionView, flags: 0, data: url)
        }
        #expect(send("myapp://stale"))
        pages.setInitial([page("plain")])
        #expect(!send("myapp://ignored"))
        pages.links.prepare()
        #expect(send("myapp://auth"))
        pages.setInitial([page("main"), page("child", recording: old)])
        #expect(pages.pump())
        #expect(old.seen == ["myapp://auth"])
        let child = pages.topPage
        pages.shutdown()
        #expect(!send("myapp://closed"))
        pages.setInitial([page("main", recording: next)])
        #expect(send("myapp://fresh"))
        #expect(pages.pump())
        #expect(next.seen == ["myapp://fresh"])
        withExtendedLifetime(child) { #expect(old.seen == ["myapp://auth"]) }
    }

    @Test func rejectsOtherActionsAndMalformedURLsAtBothEntryPoints() {
        for source: AndroidLinks.IntentSource in [.create(recreated: false), .newIntent] {
            for action: String? in [nil, "", "android.intent.action.MAIN", "android.intent.action.SEND",
                                    "android.intent.action.view"] {
                #expect(AndroidLinks.extractViewIntentURL(source: source, action: action,
                                                        flags: 0, data: "app://item") == nil)
            }
            for data: String? in [nil, "", " \t\n", "//example.org", "/item", "noscheme", "app:",
                                  "1bad://host", "bad_scheme://host", "app:has space", "app:has\nnewline",
                                  "app:has\0nul"] {
                #expect(AndroidLinks.extractViewIntentURL(source: source, action: AndroidLinks.actionView,
                                                        flags: 0, data: data) == nil)
            }
        }
    }

    @Test func decodingStrictlyChecksSurrogatesUTF8AndByteBudget() {
        for url in ["my.app+v2://auth/done#ok", "https://example.org/links/7", "content://dev.rune/doc/5",
                    "file:///storage/emulated/0/note.md", "mailto:t@example.com", "app://café/🚀"] {
            let raw = "  " + url + "\t"
            #expect(AndroidLinks.decodeUTF16URL(Array(raw.utf16)) == url)
            #expect(AndroidLinks.decodeUTF8URL(Array(raw.utf8)) == url)
        }
        for invalid: [UInt16] in [[], [32, 9, 10, 13], [0xD83D], [0xDC00], [0xD800, 0x20]] {
            #expect(AndroidLinks.decodeUTF16URL(invalid) == nil)
        }
        #expect(AndroidLinks.decodeUTF16URL(Array("app://bad/".utf16) + [0xd83d]) == nil)
        #expect(AndroidLinks.decodeUTF8URL(Array("app://bad/".utf8) + [0xff, 0xfe]) == nil)
        #expect(AndroidLinks.decodeUTF8URL(Array("app://bad/".utf8) + [0xc3, 0x28]) == nil)
        let exact = "abc:" + String(repeating: "é", count: (AndroidLinks.maxIncomingURLLength - 4) / 2)
        #expect(AndroidLinks.decodeUTF16URL(Array(exact.utf16)) == exact)
        #expect(AndroidLinks.decodeUTF16URL(Array((exact + "x").utf16)) == nil)
        #expect(AndroidLinks.decodeUTF8URL(Array((exact + "x").utf8)) == nil)
    }
}
