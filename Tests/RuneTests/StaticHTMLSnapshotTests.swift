// crates/rune/src/runtime/web/export/snapshot_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Static HTML first frames")
struct StaticHTMLSnapshotTests {
    private func demo() -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(400, 600)) { _, _ in
            col().role(.main).wFull()
                .child(text("Welcome 🦀").key("welcome"))
                .child(text("Links").link(TextLink(0..<5, id: "docs", href: "https://example.com/?a=1&b=2")))
                .child(el().size(100, 40).webImage("banner.png").label("Hero"))
                .child(text("Invisible").hidden())
        }
        rt.setPageMode()
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func sameBytesAsCLI() throws {
        let rt = demo()
        let snap = try rt.snapshotStaticHTML()
        let cli = HTMLPageExporter.pageWithCount([(400, rt.exportHTMLNodes())])
        #expect(snap.body == cli.body)
        #expect(snap.css == cli.css)
        #expect(snap.elementCount == cli.elementCount)
        #expect(snap.viewport == Vec2(400, 600))
        #expect(snap.scrollY == 0)
        #expect(snap.scrollX.isEmpty)
        #expect(snap.redactedSecureCount == 0)
        #expect(snap.byteLength == snap.toFragment().utf8.count)
        #expect(snap.body.hasPrefix("<main data-rune-static"))
        #expect(snap.toFragment().hasPrefix("<style data-rune-static>"))
        #expect(snap.toFragment().contains("Welcome 🦀"))
        #expect(!snap.toFragment().contains("Invisible"))
        let template = "<head><!-- rune:css --></head><body><!-- rune:body --></body>"
        #expect(snap.intoTemplate(template) == ToolingHTML.fill(template: template, css: cli.css, body: cli.body))
    }

    @Test func secureRedactsWholeVisibleSubtreeEvenWhenRevealed() throws {
        struct Form {
            var password = TextEdit("secret-password")
            var plain = TextEdit("secret-token")
            var revealed = false
        }
        for reveal in [false, true] {
            var model = Form()
            model.password.isSecure = true
            model.password.setRevealed(reveal)
            model.revealed = reveal
            let rt = Runtime(state: model, viewport: Vec2(400, 320)) { state, _ in
                col().role(.main).wFull()
                    .child(text("Sign in"))
                    .child(textInput(key: "pw", \Form.password).singleLine().label("Password").w(200))
                    .child(textInput(key: "token", \Form.plain).singleLine().size(200, 32).secure())
                    .child(text("secret-label").secure().revealed(state.revealed))
                    .child(col().size(160, 40).secure().label("secret-box")
                        .child(text("secret-descendant")))
                    .child(text("secret-hidden").secure().hidden())
            }
            rt.setPageMode()
            _ = rt.frame(at: 0)
            for exclude in [true, false] {
                let snap = try rt.snapshotStaticHTML(.init(excludeSecure: exclude))
                #expect(snap.body.contains("Sign in"))
                #expect(snap.redactedSecureCount == 4)
                #expect(!snap.toFragment().contains("secret-"))
                #expect(!snap.toFragment().contains("•"))
                #expect(snap.body.contains("aria-hidden=\"true\"") == !exclude)
            }
        }
    }

    @Test func escapesHTMLAndCSSAndDropsUnsafeURLs() throws {
        var style = TextStyle.body
        style.family = .custom("Evil\";}\nbody{color:red}</style><script>alert(1)</script>")
        let rt = Runtime(state: (), viewport: Vec2(420, 300)) { _, _ in
            col().role(.main).wFull()
                .child(text("<script>&\"\u{0301}").font(style))
                .child(row().label("\"><img src=x onerror=alert(1)>'&<script>").size(120, 24))
                .child(row().href("javascript:alert(1)").child(text("Bad JS")))
                .child(row().href("data:text/html,<script>alert(1)</script>").child(text("Bad data")))
                .child(row().href("vbscript:msgbox(1)").child(text("Bad VBS")))
                .child(el().size(40, 40).webImage("javascript:alert(1)"))
        }
        _ = rt.frame(at: 0)
        let snap = try rt.snapshotStaticHTML()
        let fragment = snap.toFragment().lowercased()
        for token in ["<script", "<img", "javascript:", "vbscript:", "data:text/html", "body{color:red}"] {
            #expect(!fragment.contains(token))
        }
        #expect(fragment.contains("&lt;script&gt;&amp;&quot;\u{0301}"))
        #expect(!snap.css.contains("\n"))
        let escaped = ToolingHTML.escapeStaticCSS("</STYLE><script>\r\n\0")
        #expect(!escaped.unicodeScalars.contains { "<\r\n\0".unicodeScalars.contains($0) })
    }

    private func checkEarlyAbort(_ rt: Runtime<Void>, cap: Int, full: Int) {
        do {
            _ = try rt.snapshotStaticHTML(.init(maxBytes: cap))
            Issue.record("oversize snapshot accepted")
        } catch let .exceedsMaxBytes(actual, maxBytes) {
            #expect(maxBytes == cap)
            #expect(actual > cap && actual < full)
        } catch {
            Issue.record("unexpected snapshot error \(error)")
        }
    }

    @Test func enforcesMaxBytesAndRejectsEmpty() throws {
        let rt = demo()
        let full = try rt.snapshotStaticHTML()
        let exact = full.byteLength
        #expect(try rt.snapshotStaticHTML(.init(maxBytes: exact)) == full)
        #expect(throws: StaticHTMLError.exceedsMaxBytes(actual: exact, maxBytes: exact - 1)) {
            try rt.snapshotStaticHTML(.init(maxBytes: exact - 1))
        }
        for cap in [0, full.styleTag().utf8.count - 1, full.styleTag().utf8.count + 10] {
            checkEarlyAbort(rt, cap: cap, full: exact)
        }
        let hidden = Runtime(state: (), viewport: Vec2(120, 90)) { _, _ in text("secret").hidden() }
        #expect(throws: StaticHTMLError.empty) { try hidden.snapshotStaticHTML() }
        _ = hidden.frame(at: 0)
        #expect(throws: StaticHTMLError.empty) { try hidden.snapshotStaticHTML(.init(maxBytes: 0)) }
    }

    @Test func boundsLongTextAndSkipsMarkupForImageLeaf() throws {
        let spans = (0..<500).map { TextSpan("item-\($0) ", weight: $0.isMultiple(of: 2) ? 600 : 500) }
        let large: [El<Void>] = [rich(spans), text(String(repeating: "a", count: 20_000)),
                                 text(String(repeating: "<&>\"'", count: 2_000))]
        for content in large {
            let rt = Runtime(state: (), viewport: Vec2(360, 240)) { _, _ in content.size(360, 100) }
            _ = rt.frame(at: 0)
            let full = try rt.snapshotStaticHTML()
            #expect(full.byteLength > 15_000)
            checkEarlyAbort(rt, cap: 2048, full: full.byteLength)
            #expect(try rt.snapshotStaticHTML(.init(maxBytes: full.byteLength)) == full)
        }
        let image = Runtime(state: (), viewport: Vec2(360, 240)) { _, _ in
            col().child(rich(spans).size(100, 32).webImage("banner.png"))
        }
        _ = image.frame(at: 0)
        let snap = try image.snapshotStaticHTML(.init(maxBytes: 2048))
        #expect(snap.body.contains("<img"))
        #expect(!snap.body.contains("item-0"))
    }

    @Test func preservesScrollWithoutMovingPage() throws {
        let rt = Runtime(state: (), viewport: Vec2(360, 240)) { _, _ in
            col().role(.main).wFull()
                .child(row().key("scroll").size(200, 40).shrink(0).scrollX()
                    .child(text("Code sample").size(560, 40).shrink(0)))
                .child(text("Tall page").h(1600).shrink(0))
        }
        rt.setPageMode()
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "scroll")?.path)
        #expect(rt.setPageScrollX(path, x: 70))
        _ = rt.setPageScroll(240)
        _ = rt.frame(at: 0.01)
        let before = rt.pageScrollY, commits = rt.viewCommitCount
        #expect(before == 240)
        for include in [true, false] {
            let snap = try rt.snapshotStaticHTML(.init(includeScrollMetadata: include))
            #expect(snap.body.contains("data-rune-scroll-y=\"240\"") == include)
            #expect(snap.scrollY == before)
            #expect(snap.scrollX.map(\.path) == [path])
            #expect(snap.scrollX.map(\.offset) == [70])
        }
        #expect(rt.pageScrollY == before)
        #expect(rt.viewCommitCount == commits)
    }

    @Test func synchronousReadsAndHandle() throws {
        struct Model {
            var snapshot: StaticHTMLSnapshot?
            var bytes = 0
        }
        let app = App(title: "Resume", size: Vec2(320, 200), state: Model()) { _, _ in
            col().child(text("Instant Resume")).child(text("secret-value").secure())
        }
        let rt = app.makeRuntime()
        _ = rt.frame(at: 0)
        let commits = rt.viewCommitCount
        let stale = rt.updateIf { _, tx in
            tx.snapshotStaticHTML { (state: inout Model, result, tx) in
                state.snapshot = try? result.get()
                tx.liveOnly()
            }
            tx.snapshotStaticHTMLErased { access, result, tx in
                access.downcast(Model.self) { $0.bytes = (try? result.get())?.byteLength ?? 0 }
                tx.liveOnly()
            }
            return false
        }
        #expect(!stale)
        let snap = try #require(rt.state.snapshot)
        #expect(snap.body.contains("Instant Resume"))
        #expect(!snap.body.contains("secret-value"))
        #expect(snap.redactedSecureCount == 1)
        #expect(rt.state.bytes == snap.byteLength)
        app.handle().snapshotStaticHTML(.init(maxBytes: 0)) { state, result, tx in
            if case .failure(.exceedsMaxBytes) = result { state.bytes = -1 }
            tx.liveOnly()
        }
        _ = app.sharedHandle.shared.applyStateUpdates(to: rt, at: 0.01)
        #expect(rt.state.bytes == -1)
        #expect(rt.viewCommitCount == commits)
    }

    @Test func persistsOnlyCompleteFragments() throws {
        let store = MemoryStringStore()
        let snap = try demo().snapshotStaticHTML()
        #expect(WebApp.loadStaticHTML("demo", from: store) == nil)
        try WebApp.storeStaticHTML("demo", snap, in: store)
        #expect(WebApp.loadStaticHTML("demo", from: store) == snap.toFragment())
        #expect(throws: StringStoreError.self) { try WebApp.storeStaticHTML("", snap, in: store) }
        WebApp.clearStaticHTML("demo", from: store)
        #expect(WebApp.loadStaticHTML("demo", from: store) == nil)
    }
}
