import Testing
import Rune
@testable import RuneMermaid

@Suite("Mermaid browser integration")
struct MermaidBrowserTests {
    @Test func requestsAreIdempotentAndStaleResultsNeverWin() {
        var loader = MermaidModuleMachine()
        #expect(loader.state == .unloaded)
        #expect(loader.url == "mermaid.wasm")
        #expect(loader.step(.request) == .startFetch(1, "mermaid.wasm"))
        #expect(loader.step(.request) == nil)
        #expect(loader.step(.setURL(" mermaid.wasm\n")) == nil)
        #expect(loader.step(.setURL(" other.wasm ")) == .startFetch(2, "other.wasm"))
        #expect(loader.step(.failed(1)) == nil)
        #expect(loader.step(.loaded(1)) == nil)
        #expect(loader.state == .loading(2))
        #expect(loader.step(.loaded(2)) == .notifyStateChanged)
        #expect(loader.step(.request) == nil)
        #expect(loader.step(.failed(2)) == nil)
        #expect(loader.step(.loaded(2)) == nil)
        #expect(loader.state == .ready)
        #expect(loader.step(.setURL("next.wasm")) == .notifyStateChanged)
        #expect(loader.state == .unloaded)
        #expect(loader.step(.request) == .startFetch(3, "next.wasm"))
    }

    @Test func failureWaitsForAnExplicitURLChange() {
        var loader = MermaidModuleMachine()
        #expect(loader.step(.setURL("\t")) == nil)
        #expect(loader.url == "mermaid.wasm")
        #expect(loader.step(.setURL("/opt/parser.wasm")) == nil)
        #expect(loader.step(.request) == .startFetch(1, "/opt/parser.wasm"))
        #expect(loader.step(.failed(1)) == .notifyStateChanged)
        #expect(loader.step(.request) == nil)
        #expect(loader.step(.setURL("/opt/parser.wasm")) == nil)
        #expect(loader.step(.loaded(1)) == nil)
        #expect(loader.state == .failed)
        #expect(loader.step(.setURL("fallback.wasm")) == .notifyStateChanged)
        #expect(loader.step(.request) == .startFetch(2, "fallback.wasm"))
        #expect(loader.step(.loaded(2)) == .notifyStateChanged)
    }

    @Test func headersSkipDirectivesFrontMatterAndComments() {
        for source in ["", " \n  ", "%% x\n", "%%{ unfinished", "---\ntitle: X\n---", "---\ntitle: Y"] {
            #expect(MermaidParser.headerError(source) == .empty)
            #expect(mayDrawMermaid(source))
        }
        let header = "  %% comment\r\n---\r\ntitle: Class\r\n---\r\n%%{init:\n{}}\n}%% "
        #expect(MermaidParser.headerError(header + "flowchart;A-->B") == nil)
        #expect(MermaidParser.headerError(header + "unknown;title") == .unsupportedDiagram(header: "unknown"))
        #expect(!mayDrawMermaid(header + "kanban"))
        let text = header + "classDiagram-v2\nclass A\n%% classDiagram-v2"
        let guest = MermaidParser.guestSource(text)
        #expect(guest == header + "classDiagram   \nclass A\n%% classDiagram-v2")
        #expect(text.utf8.count == guest.utf8.count)
        #expect(supportedMermaid(text))
        #expect(supportedMermaid(guest))
        #expect(MermaidParser.guestSource("graph TD\nA[classDiagram-v2]") == "graph TD\nA[classDiagram-v2]")
    }

    @Test func generationSeparatesEqualHashes() {
        let source = "graph TD\nA --> B"
        func key(_ generation: UInt64) -> MermaidScenes.Lookup {
            .init(src: source, style: .neutral(dark: false), hover: nil, growing: false,
                  hash: 11, fontEpoch: 42, webGeneration: generation)
        }
        var cache = MermaidScenes.Cache()
        let built = MermaidScenes.Built(result: .failure(.internalError), memory: nil)
        cache.insert(key(0), built)
        #expect(cache.contains(key(0)))
        #expect(!cache.contains(key(1)))
        cache.insert(key(1), built)
        #expect(cache.contains(key(1)))
        #expect(!cache.contains(key(0)))
        #expect(!key(1).sameButSource(key(2)))
    }

    @Test func fontMeasurementsKeepFamilyAndRespectUTF8Boundaries() throws {
        let text = "🐾 tea\nnext"
        var words: [UInt32] = [Float(13).bitPattern, Float(550).bitPattern, Float(18).bitPattern,
                                 1, 1, Float(120).bitPattern]
        var request = words.withUnsafeBytes { Array($0) } + text.utf8
        words = [0, 4, Float(11).bitPattern, 1, 4, Float(9).bitPattern]
        request.append(contentsOf: words.withUnsafeBytes { Array($0) })
        var font = TextStyle()
        font.family = .custom("Test Font")
        let decoded = try #require(MermaidMeasureRequest(request, textLength: text.utf8.count, spanCount: 2, baseFont: font))
        #expect(decoded.text == text)
        #expect(decoded.font.family == font.family)
        #expect(decoded.font.italic && decoded.font.weight == 550)
        #expect(decoded.width == 120)
        #expect(decoded.spans.count == 1)
        let size = decoded.packedSize()
        #expect(Float(bitPattern: UInt32(truncatingIfNeeded: size)) > 0)
        #expect(Float(bitPattern: UInt32(truncatingIfNeeded: size >> 32)) >= 18)
        let lines = decoded.packedLines(capacity: 1)
        #expect(lines.total == 2)
        #expect(lines.bytes.count == 12)
        #expect(decoded.packedLines(capacity: 0).bytes.isEmpty)
        request[24] = 0xff
        #expect(MermaidMeasureRequest(request, textLength: text.utf8.count, spanCount: 2, baseFont: font) == nil)
        #expect(MermaidMeasureRequest(request, textLength: -1, spanCount: 0, baseFont: font) == nil)
        #expect(MermaidMeasureRequest(request, textLength: text.utf8.count, spanCount: Int.max, baseFont: font) == nil)
    }

    #if !os(WASI) || !RUNE_BROWSER_ASSETS
    @Test func nativeHooksAreSafeNoops() {
        let generation = webReadyGeneration()
        setWebMermaidURL("/custom/mermaid.wasm")
        setWebWaker { Issue.record("native hooks should not run") }
        #expect(supportedMermaid("graph TD\n A --> B"))
        #expect(generation == 0)
        #expect(webReadyGeneration() == generation)
    }
    #endif
}
