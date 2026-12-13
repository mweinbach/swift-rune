import Testing
@testable import Rune

@Suite("Sealed memo containers and reusable text keys")
struct MemoSealingTests {
    @Test func tightensChildAndSpanStorageAndPreservesValueSemantics() throws {
        var spans: [TextSpan] = []
        spans.reserveCapacity(256)
        spans.append(TextSpan("one"))
        spans.append(TextSpan(" two", italic: true))
        var nested: El<Void> = col()
        nested.children.reserveCapacity(64)
        nested.children.append(rich(spans))
        var root: El<Void> = col()
        root.children.reserveCapacity(32)
        root.children.append(nested)
        let original = root
        let created = root.sealMemo()
        #expect(created)
        let owner = try #require(root.memoLayoutChildren)
        #expect(owner.children.capacity < 8)
        #expect(owner.children[0].children.capacity < 8)
        let stored = try #require(owner.children[0].children[0].richSpans)
        #expect(stored.capacity < 8)
        #expect(stored == spans)
        #expect(original.children.capacity >= 32)
        #expect(original.children[0].children.capacity >= 64)
        #expect(original.children[0].children[0].richSpans!.capacity >= 256)
        #expect(owner.labels[1]?.authText == "one two")
        #expect(owner.matches(root.children))
        root.children.append(el().key("extra"))
        #expect(!owner.matches(root.children))
        #expect(root.children.count == 2)
        #expect(owner.children.count == 1)
        let extended = root.sealMemo()
        #expect(extended)
        #expect(root.memoLayoutChildren?.children.count == 2)
    }

    @Test func privateTextIsExcludedAndSharedKeysRebindToTheirWindow() throws {
        let cache = MemoCache()
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 200), pixelScale: 2) { _, _ in
            memo("root", 0, cache: cache) {
                col()
                    .child(text("hello").key("first"))
                    .child(text("private").secure().key("hidden"))
                    .child(text("world").key("last"))
            }
        }
        _ = rt.frame(at: 0)
        let owner = try #require(rt.flatNodes.first { $0.key == "root" }?.el.memoLayoutChildren)
        #expect(owner.labels.count == 2)
        #expect(owner.labels[1] == nil)
        #expect(owner.footprint.mustDrop)
        let key = try #require(owner.labels[0])
        #expect(key.scale100 == 200)
        #expect(key.authText == "hello")
        let rebound = try #require(key.rebound(text: "hello", style: key.style, spans: nil, pills: [],
                                               scale: 1.25, epoch: 9, language: "es", pretty: false,
                                               smoothing: .platformDefault))
        #expect(rebound.scale100 == 125)
        #expect(rebound.languageTag == "es")
        #expect(rebound.fontEpoch == 9)
        #expect(key.scale100 == 200)
        #expect(key.rebound(text: "HELLO", style: key.style, spans: nil, pills: [],
                            scale: 2, epoch: 0, language: nil, pretty: false,
                            smoothing: .platformDefault) == nil)
    }

    @Test func duplicateDiagnosticsAndPortalResourceFlagsRespectTheirBoundaries() throws {
        let popup: El<Void> = col().child(el().key("duplicate")).child(el().key("duplicate"))
            .child(el().nativeSurface(NativeSurface())).child(pixels(Pixels()))
            .child(el().bindPath { _, _ in })
        var root: El<Void> = col()
            .child(el().portal("target", popup)).child(el().overlayTarget("target"))
        root.sealMemo()
        let traits = try #require(root.memoLayoutChildren?.traits)
        #expect(traits.isSuperset(of: [.portal, .overlayTarget, .pathBinding, .pixels, .surface]))
        #expect(!traits.contains(.duplicateKeys))
        #expect(root.memoLayoutChildren?.footprint.mustDrop == true)
        root.children.append(col().child(el().key("a")).child(el().key("a")))
        root.sealMemo()
        #expect(root.memoLayoutChildren?.traits.contains(.duplicateKeys) == true)
    }

    @Test func wrappingASealedRootReusesItsBufferAndChargesChildrenOnce() throws {
        let cache = MemoCache()
        var innerOwner: MemoLayoutChildren<Void>?
        var firstCharge = 0
        let result: El<Void> = MemoScope.enter(cache: cache, envHash: 0) {
            memo("outer", 0) {
                let inner: El<Void> = cached(1) {
                    col().child(text(String(repeating: "x", count: 16_384)))
                }
                innerOwner = inner.memoLayoutChildren
                firstCharge = cache.liveBytes
                return inner
            }
        }
        let owner = try #require(innerOwner)
        #expect(owner === result.memoLayoutChildren)
        #expect(cache.liveBytes - firstCharge < 16_384)
        #expect(owner.footprint.maximum >= 16_384)
        #expect(cache.len == 2)
    }
}
