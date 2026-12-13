import Foundation
import Testing
@testable import RunePreview

struct PreviewPolicyTests {
    @Test func slugAndCrossPlatformPathRules() {
        #expect(sanitizeSlug(" A☆Tool / 42 ") == "a-tool-42")
        #expect(sanitizeSlug("CON") == "item")
        #expect(hashedAssetRelativePath(digest: "BEEF!", slug: " Tool / 1", ext: ".CSS") ==
                "assets/beef000000000000-tool-1.css")
        #expect(isSafeRelativeAssetPath("assets/abc-interactive/snippets/rune-F00/Bridge.js"))
        for path in ["assets/", "/assets/abc", "assets/../x", "assets/White.CSS", "assets/abc//b.js",
                     "assets/abc/.hidden", "assets/abc/AUX.txt", "assets/lpt1.js", "assets/a\\b", "assets/x..y"] {
            #expect(!isSafeRelativeAssetPath(path))
        }
    }

    @Test func fixedPointPreservesInertContentAndStripsActiveTags() {
        let dirty = """
        <div><scr<script></script>ipt>nested_xss()</script>
        <iframe src='https://example.invalid'></iframe>
        <object data='javascript:alert(1)'></object><embed src='evil.swf'>
        <meta http-equiv='refresh' content='0;url=https://example.invalid'>
        <base href='https://example.invalid/'><style>body{background:url(https://example.invalid)}</style>
        <a href='java&#x09;script:alert(1)' onclick='steal()'>bad1</a>
        <a href='&#106avascript:alert(2)' ONMOUSEOVER=steal()>bad2</a>
        <img src='data:text/html,<script>alert(3)</script>' onerror='x()'>
        <span style='color:#4fd18b;background:url(https://example.invalid)'>keep-color</span>
        <svg:script>steal()</svg:script><p title='A&quot;B'>safe 🌴</p></div>
        """
        let clean = sanitizeHTMLFragment(dirty)
        #expect(clean == sanitizeHTMLFragment(clean))
        for token in ["<script", "<iframe", "<object", "<embed", "<meta", "<base", "<style", "onclick", "onmouseover",
                      "onerror", "javascript:", "data:text/html", "url(", "steal()"] {
            #expect(!clean.lowercased().contains(token))
        }
        #expect(clean.contains("style=\"color:#4fd18b\">keep-color"))
        #expect(clean.contains("<p title=\"A&quot;B\">safe 🌴</p>"))
        #expect(sanitizeHTMLFragment("<p a\">b\">") == "<p>b\">")
        let truncated = sanitizeHTMLFragment("<img src=x onerror=alert(1) <b>hi</b>")
        #expect(truncated.hasPrefix("&lt;img ") && truncated.contains("<b>hi</b>"))
        let closing = sanitizeHTMLFragment("<p>a</p \"><script>alert(1)</script>\">")
        #expect(closing.hasPrefix("<p>a</p>") && !closing.contains("alert(1)"))
        #expect(escapeStyleText("a{content:'</ST\0YLE>'}") == "a{content:'<\\/STYLE>'}")
    }

    @Test func svgDisallowsActiveXML() throws {
        for svg in ["<svg><rect width='10'/></svg>", "<?xml version=\"1.0\"?><svg/>", "<svg a\">b\">"] {
            try validateSVGStill(Array(svg.utf8))
        }
        for svg in ["<svg><script>alert(1)</script></svg>", "<svg onload='x()'/>",
                    "<?xml-stylesheet type='text/xsl' href='evil.xsl'?><svg/>", "<!DOCTYPE svg><svg/>",
                    "<svg><foreignObject><div/></foreignObject></svg>", "<svg><svg:script>evil()</svg:script></svg>",
                    "<svg><a xlink:href='j&#x61;vascript&colon;foo()'/></svg>", "<svg><!--", "<svg style='url(x)'/>"] {
            #expect(throws: PreviewError.self) { try validateSVGStill(Array(svg.utf8)) }
        }
        #expect(throws: PreviewError.self) { try validateSVGStill([0xff]) }
    }

    @Test func splitExtractAndDiffVisibleContent() {
        let full = "<html><head><style>p{}</style><style type='text/css'> a{} </style></head>" +
            "<body role='main'><p>A &amp; B</p><script>evil()</script><!--x--><p>new</p></body></html>"
        let result = splitExportedHTML(full)
        #expect(result.html == "<p>A &amp; B</p><p>new</p>")
        #expect(result.css == "p{}\na{}")
        #expect(extractVisibleTextTokens(full) == ["A & B", "new"])
        #expect(countHTMLElements(result.html) == 2)
        let stats = computeViewportDiff(ViewportDiffInput(
            widthPx: 360, headHTML: result.html, headCSS: result.css, headNodes: 2,
            baselineHTML: "<p>old</p><p>old</p>", baselineCSS: result.css
        ))
        #expect(stats.cssIdentical && !stats.htmlIdentical)
        #expect(stats.textAdded == 2 && stats.textRemoved == 2)
        #expect(stats.sampleChanges == ["+ A & B", "+ new", "- old"])
        #expect(stats.addedLines == 2 && stats.removedLines == 2)
    }

    @Test func actionSummaryAlignsWithScriptTapAndKeyRules() throws {
        let actions = try parseActionScriptJSON("""
        [{"t":0,"mark":"ready"},{"t":0.1,"key":"submit"},{"type":"key","name":"Enter"},
         {"t":0.5,"x":120,"y":48}, {"t":null,"text":"ok","nested":[{"n":3}]}]
        """)
        #expect(actions.map(\.kind) == ["mark", "tap", "key", "tap", "text"])
        #expect(actions[1].target == "submit")
        #expect(actions[2].detail == "key: Enter")
        #expect(actions[3].detail == "(120, 48)")
        #expect(actions[4].detail == "text: \"ok\"")
        let long = String(repeating: "🌵", count: 2000)
        let event = try parseActionScriptJSON("{\"events\":[{\"target\":\"\(long)\"}]}")[0]
        #expect(event.target?.utf8.count == PreviewLimits.maxTextFieldBytes)
        for raw in ["[{\"t\":-1}]", "[{\"t\":true}]", "{\"nope\":[]}", "[42]", "[{\"t\":86401}]"] {
            #expect(throws: PreviewError.self) { try parseActionScriptJSON(raw) }
        }
    }

    @Test func boundsRespectNulRemovalAndUnicodeScalarCuts() throws {
        let prefix = String(repeating: "a", count: PreviewLimits.maxTextFieldBytes - 2)
        let body = try JSONSerialization.data(withJSONObject: [
            ["target": prefix + "\0éX"], ["target": prefix + "\0🌵Z"],
        ])
        let steps = try parseActionScriptJSON(String(decoding: body, as: UTF8.self))
        #expect(steps.map(\.target) == [prefix + "é", prefix])

        let full = String(repeating: "🌵", count: 160)
        let over = String(repeating: "a", count: 159) + "e\u{301}"
        let diff = computeViewportDiff(ViewportDiffInput(
            widthPx: 40, headHTML: "<p>\(full)</p><p>\(over)</p>", headCSS: "",
            headNodes: 2, baselineHTML: "", baselineCSS: ""
        ))
        #expect(diff.sampleChanges == ["+ " + String(repeating: "a", count: 159) + "e…", "+ " + full])
    }

    @Test func capabilityClickGatingAndDisposal() {
        let live = InteractiveSpec(entryJS: "story.js", wasmAsset: "entry.wasm", loaderJS: "loader.js",
                                   totalBytes: 42, requiresJSPI: true, requiresWebGPU: true,
                                   supportsWebGL2: true, oversizedWarning: false, mountID: "story")
        var caps = BrowserCapabilities(javascriptEnabled: true, isFileOrigin: false, webassembly: true,
                                       jspi: false, webgpu: false, webgl2: true)
        var state = PreviewMode.staticComparison(hasBaseline: true)
        func apply(_ event: PreviewEvent) -> [PreviewEffect] {
            stepPreviewMode(&state, spec: live, hasBaseline: true, event: event)
        }
        #expect(apply(.probeCapabilities(caps)) == [.renderStatic, .showFallbackBanner(.missingJSPI)])
        #expect(apply(.requestInteractive) == [.showFallbackBanner(.missingJSPI)])
        caps.jspi = true
        #expect(apply(.probeCapabilities(caps)) == [.renderStatic])
        #expect(apply(.requestInteractive) == [.fetchInteractiveEntry("story.js")])
        #expect(apply(.requestInteractive).isEmpty)
        #expect(apply(.returnToStatic) == [.disposeInteractiveCanvas, .renderStatic])
        #expect(apply(.interactiveLoaded(handoffMs: 9)).isEmpty)
        #expect(apply(.requestInteractive) == [.fetchInteractiveEntry("story.js")])
        #expect(apply(.interactiveLoaded(handoffMs: 10)) == [.mountInteractiveCanvas])
        #expect(apply(.interactiveFailed) == [.disposeInteractiveCanvas, .renderStatic, .showFallbackBanner(.loadFailed)])
    }
}
