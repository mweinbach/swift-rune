import Foundation
import Testing
@testable import Rune

@Suite("Middle scroll, content growth and browser input")
struct MiddleAutoscrollTests {
    @Test func browserPlatformHints() {
        let hints: [(String, String, String, Bool, Bool)] = [
            ("Windows", "Win32", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)", false, true),
            ("Linux", "Linux x86_64", "Mozilla/5.0 (X11; Linux x86_64)", false, true),
            ("Chrome OS", "Linux x86_64", "Mozilla/5.0 (X11; CrOS x86_64)", false, true),
            ("ChromeOS", "Linux x86_64", "", false, true),
            ("Chromium OS", "Linux x86_64", "", false, true),
            ("macOS", "MacIntel", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", false, false),
            ("macOS", "Win32", "", false, false),
            ("Android", "Linux armv8l", "Mozilla/5.0 (Linux; Android 15)", true, false),
            ("Android", "Linux armv8l", "Mozilla/5.0 (Linux; Android 15)", false, false),
            ("iOS", "iPhone", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", true, false),
            ("Linux", "Linux aarch64", "", true, false),
            ("Windows", "Linux armv8l", "Mozilla/5.0 (Linux; Android 14)", false, true),
            ("Unknown", "Linux x86_64", "Mozilla/5.0 (X11; Linux x86_64)", false, true),
            ("Unknown", "MacIntel", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", false, false),
            ("", "Win32", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:130.0)", false, true),
            ("", "Win64", "", false, true),
            ("", "Linux x86_64", "Mozilla/5.0 (X11; Linux x86_64; rv:130.0)", false, true),
            ("", "Linux aarch64", "Mozilla/5.0 (X11; Linux aarch64; rv:130.0)", false, true),
            ("", "CrOS x86_64", "", false, true),
            ("", "Linux armv8l", "Mozilla/5.0 (Android 14; Mobile; rv:130.0) Gecko/130.0 Firefox/130.0", false, false),
            ("", "Linux aarch64", "Mozilla/5.0 (Android 14; Tablet; rv:130.0)", false, false),
            ("", "MacIntel", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", false, false),
            ("", "iPhone", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", false, false),
            ("", "iPad", "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X)", false, false),
            ("Darwin", "Darwin", "", false, false),
            ("", "Darwin", "", false, false),
            ("Windows Phone", "Win32", "", false, false),
            ("", "WinCE", "", false, false),
            ("", "", "Mozilla/5.0 (X11; Linux x86_64)", false, true),
            ("", "", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)", false, true),
            ("", "", "Mozilla/5.0 (X11; CrOS x86_64)", false, true),
            ("", "", "Mozilla/5.0 (Linux; Android 15)", false, false),
            ("", "FreeBSD amd64", "", false, false),
            ("", "", "", false, false),
        ]
        for (structured, platform, agent, mobile, expected) in hints {
            let value = WebMath.webAutoscrollEnabled(
                userAgentDataPlatform: structured, platform: platform, userAgent: agent, mobile: mobile)
            let packet = [structured, platform, agent, mobile ? "1" : "0"].joined(separator: "\u{1f}")
            #expect(value == expected, "Platform hint \(packet.debugDescription)")
            #expect(WebMath.webAutoscrollEnabled(fromHint: packet) == expected)
        }
        #expect(!WebMath.webAutoscrollEnabled(fromHint: ""))
    }

    private func latch<S>(_ runtime: Runtime<S>, _ origin: Vec2, _ point: Vec2) {
        runtime.setAutoscrollEnabled(true)
        runtime.pointerDown(at: origin, button: .middle, at: 0.01)
        runtime.pointerUp(at: origin, button: .middle, at: 0.02)
        runtime.pointerMove(to: point, at: 0.03)
        #expect(runtime.autoscrollActive && !runtime.autoscrollHeld)
    }

    private func settle<S>(_ runtime: Runtime<S>, from start: Double) {
        for frame in 1...300 {
            _ = runtime.frame(at: start + Double(frame) / 60)
            if !runtime.slice2State.autoscroll.wantsFrame { break }
        }
        #expect(!runtime.slice2State.autoscroll.wantsFrame)
        #expect(runtime.autoscrollActive)
    }

    @Test func platformOverrideAndRemoval() {
        let rt = Runtime<Bool>(state: true, viewport: Vec2(200, 120), pixelScale: 1) { model, _ in
            model ? col().key("scroll").size(200, 120).scroll(stickBottom: false)
                .child(col().wFull().h(500).shrink(0)) : el()
        }
        _ = rt.frame(at: 0)
        rt.setAutoscrollEnabled(false)
        let point = Vec2(50, 60)
        rt.pointerDown(at: point, button: .middle, at: 0.001)
        rt.pointerUp(at: point, button: .middle, at: 0.002)
        #expect(!rt.autoscrollActive)
        latch(rt, point, Vec2(50, 100))
        rt.setAutoscrollEnabled(false)
        #expect(!rt.autoscrollActive)
        rt.setAutoscrollEnabled(true)
        rt.pointerDown(at: point, button: .middle, at: 0.1)
        #expect(rt.autoscrollHeld)
        rt.pointerUp(at: point, button: .middle, at: 0.2)
        rt.update { model, _ in model = false }
        _ = rt.frame(at: 0.3)
        #expect(!rt.autoscrollActive)
    }

    @Test func horizontalDirectionAndNewRoom() {
        for direction in [Direction.ltr, .rtl] {
            let rt = Runtime<Float>(state: 500, viewport: Vec2(200, 100), pixelScale: 1) { width, _ in
                row().key("strip").dir(direction).size(200, 100).scrollX()
                    .child(el().key("wide").w(width).hFull().shrink(0))
            }
            _ = rt.frame(at: 0)
            let end = Vec2(direction == .ltr ? 180 : 20, 50)
            let start = Vec2(direction == .ltr ? 20 : 180, 50)
            latch(rt, Vec2(100, 50), start)
            let initialCursor = rt.currentCursor()
            settle(rt, from: 0.03)
            #expect(rt.scrollOffset64(forKey: "strip").x == 0)
            rt.pointerMove(to: end, at: 6)
            #expect(rt.currentCursor() != initialCursor)
            settle(rt, from: 6)
            #expect(rt.scrollOffset64(forKey: "strip").x == 300)
            rt.update { width, _ in width = 900 }
            _ = rt.frame(at: 13)
            #expect(rt.slice2State.autoscroll.wantsFrame)
            #expect(rt.scrollOffset64(forKey: "strip").x == 300)
            settle(rt, from: 13)
            #expect(rt.scrollOffset64(forKey: "strip").x == 700)
            rt.pointerMove(to: start, at: 19)
            settle(rt, from: 19)
            #expect(rt.scrollOffset64(forKey: "strip").x == 0)
        }
    }

    @Test func appendingContentAndReturningToDeadZone() {
        let rt = Runtime<Float>(state: 400, viewport: Vec2(200, 200), pixelScale: 1) { height, _ in
            col().key("root").size(200, 200).scroll(stickBottom: false)
                .child(el().wFull().h(height).shrink(0))
        }
        _ = rt.frame(at: 0)
        latch(rt, Vec2(100, 50), Vec2(100, 160))
        settle(rt, from: 0.03)
        #expect(rt.scrollOffset64(forKey: "root").y == 200)
        rt.update { height, _ in height = 800 }
        _ = rt.frame(at: 10)
        #expect(rt.slice2State.autoscroll.wantsFrame)
        settle(rt, from: 10)
        #expect(rt.scrollOffset64(forKey: "root").y == 600)
        rt.pointerMove(to: Vec2(100, 55), at: 16)
        rt.update { height, _ in height = 1000 }
        _ = rt.frame(at: 16.1)
        #expect(!rt.slice2State.autoscroll.wantsFrame)
        #expect(rt.scrollOffset64(forKey: "root").y == 600)
    }

    @Test func prependingVirtualHistoryResumesWithoutPointerMotion() {
        let rt = Runtime<Int>(state: 40, viewport: Vec2(200, 200), pixelScale: 1) { first, _ in
            col().key("scroll").size(200, 200).scroll(stickBottom: true)
                .child(col().key("rows").wFull().growth().virtualRows(
                    count: 80 - first, estimatedRowHeight: 40,
                    key: { value, i in "row-\(value + i)" },
                    build: { value, i in el().key("row-\(value + i)").wFull().h(40) }))
        }
        _ = rt.frame(at: 0)
        #expect(rt.scrollOffset64(forKey: "scroll").y == 1400)
        latch(rt, Vec2(100, 150), Vec2(100, 30))
        settle(rt, from: 0.03)
        #expect(rt.scrollOffset64(forKey: "scroll").y == 0)
        rt.update { first, _ in first = 20 }
        _ = rt.frame(at: 6)
        #expect(rt.scrollOffset64(forKey: "scroll").y > 400)
        #expect(rt.slice2State.autoscroll.wantsFrame)
        settle(rt, from: 6)
        #expect(rt.scrollOffset64(forKey: "scroll").y == 0)
    }

    @MainActor @Test func webCancellationAndTextEditing() throws {
        struct Model { var field = TextEdit("hello") }
        let spec = AppSpec(title: "Form", size: Vec2(200, 200), state: Model()) { _, _ in
            col().key("vp").size(200, 200).scroll(stickBottom: false)
                .child(textInput(key: "msg", \Model.field).size(160, 30).autofocus())
                .child(el().wFull().h(800).shrink(0))
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0)
        let rt = host.runtime
        @discardableResult func deliver(_ message: String, _ now: Double) -> Bool {
            session.send(Data(message.utf8), at: now)
        }
        let key = #"{"kind":"key","key":"a","code":"KeyA","field":true}"#
        let down = #"{"kind":"pointerdown","x":100,"y":120,"button":"middle","pointerType":"mouse","pointerId":1}"#
        let up = #"{"kind":"pointerup","x":100,"y":120,"button":"middle","pointerType":"mouse","pointerId":1}"#
        let lost = #"{"kind":"pointercancel","pointerType":"mouse","pointerId":1,"lostCapture":true}"#
        deliver(#"{"kind":"preferences","platformHint":"macOS\u001fWin32\u001f\u001f0"}"#, 0.01)
        #expect(!rt.autoscrollEnabled)
        deliver(#"{"kind":"preferences","platformHint":"Windows\u001f\u001f\u001f0"}"#, 0.02)
        #expect(rt.autoscrollEnabled)
        #expect(!deliver(key, 0.03))
        #expect(rt.state.field.text == "hello")
        deliver(down, 0.04)
        #expect(rt.autoscrollHeld)
        #expect(deliver(lost, 0.05))
        #expect(!session.autoscrollActive())
        deliver(down, 0.06)
        deliver(up, 0.07)
        #expect(!rt.autoscrollHeld && session.autoscrollActive())
        #expect(!deliver(lost, 0.08))
        #expect(session.autoscrollActive())
        #expect(deliver(key, 0.09))
        _ = try session.renderFrame(at: 0.10)
        #expect(!session.autoscrollActive())
        #expect(rt.state.field.text == "hello")
        deliver(down, 0.11)
        deliver(up, 0.12)
        #expect(session.autoscrollActive())
        #expect(deliver(#"{"kind":"pointercancel","pointerType":"mouse","pointerId":1}"#, 0.13))
        #expect(!session.autoscrollActive())
    }
}
