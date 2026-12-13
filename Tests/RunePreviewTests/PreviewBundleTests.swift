import Foundation
import Testing
@testable import RunePreview

/// The upstream sample at eb55b61a1 exercises all schema sections. Keep its
/// exact strings so cross-language digests catch wire and renderer drift.
func previewFixture(_ index: Int) -> PreviewBuildInput {
    let baseline = index == 1 || index == 2
    let pack = "inter-4.0+plex-mono"
    let story = ScenarioMetadata(
        story: "transcript/expand-tool-result", title: "Expand tool result in seeded transcript",
        variant: "long-output", fixtureID: "seeded-transcript-v1", fontPackID: pack, seed: 42,
        virtualClock: "2026-06-01T12:00:00Z", theme: .dark, scale: 2, heightPx: 720,
        git: GitMetadata(baselineRev: String(repeating: "1", count: 40), headRev: String(repeating: "2", count: 40),
                         baselineRef: "dev", headRef: "feat/expand-tool")
    )
    let narrow = "<div data-rune-static><p>Same narrow view</p></div>"
    let narrowCSS = ".a0{flex-direction:column}"
    let wideCSS = ".a0{display:flex;color:#fff}"
    let wide = "<div data-rune-static><p><span style=\"color:#6ea8fe;font-weight:600\">Tool output expanded</span></p><p>42 lines shown</p></div>"
    let wideBase = "<div data-rune-static><p>Tool output collapsed</p></div>"
    let jsType = "text/javascript; charset=utf-8"
    let bridge = "snippets/rune-0123abcd/src/platform/web/bridge.js"
    let glue = "import { boot } from './\(bridge)';\nexport default async function init(opts) { return boot(opts); }\nexport async function start_story() {}\n"
    let live = InteractiveInput(
        entryJS: NamedBytes(name: "story.js", mediaType: jsType, bytes: Array(glue.utf8)),
        wasm: NamedBytes(name: "story_bg.wasm", mediaType: "application/wasm",
                         bytes: [0, 97, 115, 109] + Array(repeating: 1, count: index == 3 ? 1196 : 60)),
        supportFiles: [NamedBytes(name: bridge, mediaType: jsType, bytes: Array("export function boot(opts) { return opts; }\n".utf8))],
        requiresJSPI: index != 3, requiresWebGPU: true, supportsWebGL2: true
    )
    var input = PreviewBuildInput(
        scenario: story,
        viewports: [
            ViewportInput(widthPx: 1024, heightPx: 720, headHTML: wide, headCSS: wideCSS, headNodes: 4,
                          baselineHTML: baseline ? wideBase : nil, baselineCSS: baseline ? wideCSS : nil,
                          baselineNodes: baseline ? 2 : nil, omittedInputNodes: 1),
            ViewportInput(widthPx: 360, heightPx: 720, headHTML: narrow, headCSS: narrowCSS, headNodes: 2,
                          baselineHTML: baseline ? narrow : nil, baselineCSS: baseline ? narrowCSS : nil,
                          baselineNodes: baseline ? 2 : nil),
        ],
        actions: [ActionStep(index: 0, tSecs: 0, kind: "mark", detail: "mark: initial"),
                  ActionStep(index: 1, tSecs: 0.25, kind: "tap", target: "tool-card-toggle", detail: "(180, 96)")],
        handoff: [
            HandoffMeasurement(viewportWidthPx: 360, fontPackID: pack, visualDisplacementPx: 0.5, browserCLS: 0,
                               firstPresentMs: 18.4, note: "Measured on desktop Chromium for this viewport and font pack."),
            HandoffMeasurement(viewportWidthPx: 1024, fontPackID: pack, note: "Unmeasured."),
        ],
        interactive: index >= 2 ? live : nil, notes: ["Single-window synthetic fixture; zero network requests."]
    )
    if index == 3 {
        input.scenario.theme = .light
        input.scenario.title = "</script>\"💚 <&>"
        input.scenario.scale = 1.1
        input.scenario.seed = .max
        input.handoff = []
        input.actions = []
        input.viewports[0].headStill = NamedBytes(
            name: "X.SVG", mediaType: "image/svg+xml", bytes: Array("<svg width='4' height='8'><rect width='2'/></svg>".utf8)
        )
    }
    return input
}

struct PreviewBundleTests {
    @Test func structuredExportMatchesTheWireObjectAndCanDescribeInvalidMetadata() throws {
        var manifest = try buildBundle(previewFixture(2)).manifest
        let encoded = try JSONSerialization.jsonObject(with: Data(manifest.jsonPretty().utf8))
        let structured = try #require(manifest.toJSONValue())
        #expect((encoded as? NSDictionary)?.isEqual(to: structured) == true)
        manifest.scenario.scale = .nan
        let diagnostic = try #require(manifest.toJSONValue())
        let scenario = try #require(diagnostic["scenario"] as? [String: Any])
        #expect(scenario["scale"] is NSNull)
        #expect(throws: PreviewError.self) { try manifest.jsonPretty() }
        #expect(formatSigned(.min) == "-9223372036854775808")
        #expect(formatSigned(.max) == "+9223372036854775807")
        #expect(formatSigned(0) == "0")
    }

    @Test func crossLanguageManifestAssetsAndIndex() throws {
        let hashes = [
            ("8e0a1ec8b5c6617e3fb71cc912f3b1bca67276d0cba312ba75487741424c9b8c", "efd2d889ecf516237e2510a9f34dfb310a52b5c69c7fb95a526afec688f30ad5"),
            ("006cd047e807ec0fbf372aaa89abcbeec5c8905973335414111837d26ad0b35b", "71d4fb9cff781ad5f2a107d134a3c96d8279f3538ee8e3c5f73e313e2cb32fc2"),
            ("3829465f5782509245a0392b35db888971967a71c7f9030c4e821fe8df22b3af", "fc96bec8a27ceb1e5ad49d4d1203c73eaa5a794e48c8ee5ba23e1408c470ba42"),
            ("76fdd835385a6abbe1b7528a4ee589aac511336d35654e9fa3451206bc782cf4", "d48b8650f90850208761c93bcfe59d101c089caa86ec031d8024fef5eff4ecc6"),
        ]
        for (index, expected) in hashes.enumerated() {
            let bundle = try buildBundle(previewFixture(index))
            #expect(contentHash(Array(bundle.manifestJSON.utf8)) == expected.0)
            #expect(contentHash(Array(bundle.indexHTML.utf8)) == expected.1)
            let loaded = try PreviewManifest.fromJSON(bundle.manifestJSON)
            #expect(loaded == bundle.manifest)
            #expect(try loaded.jsonPretty() == bundle.manifestJSON)
            #expect(loaded.viewportWidths == [360, 1024])
            for asset in loaded.assets {
                let bytes = try #require(bundle.files[asset.path])
                #expect(asset.blake3 == contentHash(bytes))
                #expect(asset.bytes == UInt64(bytes.count))
            }
        }
    }

    @Test func framesAndDeferredLoaderRespectSandboxPolicy() throws {
        let bundle = try buildBundle(previewFixture(2))
        let manifest = bundle.manifest
        #expect(manifest.diff.identicalViewports == 1)
        #expect(manifest.diff.changedViewports == 1)
        #expect(manifest.diff.reusedAssetCount > 0)
        #expect(manifest.assets.contains { $0.path.hasSuffix("/snippets/rune-0123abcd/src/platform/web/bridge.js") })
        let frame = manifest.viewports[0].headHTML
        #expect(frame == manifest.viewports[0].baselineHTML)
        #expect(bundle.indexHTML.contains("sandbox=\"\" referrerpolicy=\"no-referrer\""))
        #expect(!bundle.indexHTML.contains("href=\"\(frame)\""))
        let html = String(decoding: try #require(bundle.files[frame]), as: UTF8.self)
        #expect(html.contains("<style data-rune-static>.a0{flex-direction:column}</style>"))
        #expect(!html.contains("<script"))
        let loader = renderInteractiveLoaderJS()
        #expect(loader.contains("myAttempt !== attempt"))
        #expect(loader.contains("runepresent"))
        #expect(loader.contains("start_story"))
    }

    @Test func invalidFieldsAndDuplicateTreePathsAreRejected() throws {
        let valid = try buildBundle(previewFixture(2)).manifest
        let corruptions: [(inout PreviewManifest) -> Void] = [
            { $0.assets[0].path = "assets/../escape" },
            { $0.assets[0].blake3 = String(repeating: "A", count: 64) },
            { $0.assets[0].bytes = PreviewLimits.maxSingleAssetBytes + 1 },
            { $0.scenario.scale = .nan }, { $0.scenario.title = "\0" },
            { $0.security.metaCSP += "; img-src *" }, { $0.security.iframeSandbox = "allow-scripts" },
            { $0.security.recommendedHeaders[0].value += "\r\nBad: true" },
            { $0.capabilities.requiresCredentials = true }, { $0.capabilities.requiresNetwork = true },
            { $0.interactive?.mountID = "id onclick" }, { $0.interactive?.requiresJSPI = false },
            { $0.diff.changedViewports = .max }, { $0.diff.viewports[0].widthPx += 1 },
            { $0.viewportWidths.reverse() }, { $0.viewports[0].baselineCSS = nil },
            { $0.notes = Array(repeating: "", count: PreviewLimits.maxNotes + 1) },
        ]
        for corrupt in corruptions {
            var manifest = valid
            corrupt(&manifest)
            #expect(throws: PreviewError.self) { try manifest.validate() }
        }
        var input = previewFixture(2)
        let duplicate = NamedBytes(name: "Story.js", mediaType: "text/javascript", bytes: [])
        input.interactive?.supportFiles.append(duplicate)
        #expect(throws: PreviewError.self) { try buildBundle(input) }
        input = previewFixture(0)
        input.viewports[0].headStill = NamedBytes(name: "bad.svg", mediaType: "image/svg+xml", bytes: Array("<svg onload='x()'/>".utf8))
        #expect(throws: PreviewError.self) { try buildBundle(input) }
    }

    @Test func equalBytesDifferentMIMETypesStaySeparate() throws {
        var input = previewFixture(0)
        input.extraAssets = [
            (.font, NamedBytes(name: "a.woff2", mediaType: "font/woff2", bytes: [])),
            (.font, NamedBytes(name: "b.woff", mediaType: "font/woff", bytes: [])),
            (.font, NamedBytes(name: "c.woff", mediaType: "font/woff", bytes: [])),
        ]
        let bundle = try buildBundle(input)
        let fonts = bundle.manifest.assets.filter { $0.role == .font }
        #expect(fonts.count == 2)
        #expect(bundle.manifest.diff.reusedAssetCount == 1)
    }
}
