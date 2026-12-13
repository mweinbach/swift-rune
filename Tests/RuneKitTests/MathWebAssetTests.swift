// rune-kit-core/src/math/web_assets_tests.rs and worker_machine_tests.rs
import Testing
import Rune
@testable import RuneKit

@Suite("Lazy browser math bundle")
struct MathWebAssetTests {
    private typealias Assets = MathAssetMachine
    private typealias Driver = MathBrowserWorker

    private func job(_ source: String) -> MathWaitingJob {
        let key = MathKey(src: source, bodyPt: 14, ink: .white, scale: 1)
        return .init(key: key, emPt: 14, ink: .white, scale: 1)
    }

    private func requests(_ effects: [Assets.Effect], base: String) throws -> [MathWebAsset: AttemptToken] {
        try #require(effects.count == 2)
        var tokens: [MathWebAsset: AttemptToken] = [:]
        for (asset, effect) in zip(MathWebAsset.allCases, effects) {
            guard case let .fetch(kind, token, url) = effect else { continue }
            #expect(kind == asset)
            #expect(url == base + asset.file)
            tokens[asset] = token
        }
        try #require(tokens.count == 2)
        #expect(tokens[.wasm] != tokens[.fonts])
        return tokens
    }

    @Test(arguments: MathWebAsset.allCases)
    func waitsForBothAssetsInEitherOrderAndReleasesCorruptPack(_ first: MathWebAsset) throws {
        var assets = Assets()
        #expect(assets.unloaded && assets.status == .pending)
        #expect(assets.baseURL == "math/" && assets.loadedBytes == 0)
        let tokens = try requests(assets.step(.ensureLoaded), base: "math/")
        #expect(assets.step(.ensureLoaded).isEmpty)
        let second = first.sibling
        #expect(assets.step(.fetched(first, tokens[first]!, [1, 2, 3])).isEmpty)
        #expect(assets.status == .pending && assets.loadedBytes == 3)
        #expect(assets.step(.ensureLoaded).isEmpty)
        #expect(assets.step(.fetched(second, tokens[second]!, [4, 5])) == [.assetsReady])
        #expect(assets.status == .ready && assets.loadedBytes == 5)
        #expect(assets.step(.fetched(first, tokens[first]!, nil)).isEmpty)
        #expect(assets.bytes(first) == [1, 2, 3])
        #expect(assets.step(.decodeFailed(first)) == [.assetsFailed])
        #expect(assets.step(.decodeFailed(first)).isEmpty)
        #expect(assets.status == .failed && assets.loadedBytes == 0)
        #expect(assets.step(.ensureLoaded).isEmpty)
        #expect(assets.step(.setBaseURL("backup")).isEmpty)
        #expect(assets.unloaded)
        _ = try requests(assets.step(.ensureLoaded), base: "backup/")
    }

    @Test func rejectsMissingEmptyAndOversizedPayloadsExactlyOnce() throws {
        for failure: [UInt8]? in [nil, [], [UInt8](repeating: 0, count: Assets.maximumFetchBytes + 1)] {
            for prior in [false, true] {
                var assets = Assets()
                let tokens = try requests(assets.step(.ensureLoaded), base: "math/")
                if prior { #expect(assets.step(.fetched(.fonts, tokens[.fonts]!, [1])).isEmpty) }
                #expect(assets.step(.fetched(.wasm, tokens[.wasm]!, failure)) == [.assetsFailed])
                #expect(assets.status == .failed && assets.loadedBytes == 0)
                #expect(assets.step(.fetched(.fonts, tokens[.fonts]!, [2, 3])).isEmpty)
                #expect(assets.loadedBytes == 0 && assets.status == .failed)
            }
        }
    }

    @Test func configurationIsLazyAndFencesBothStaleReplies() throws {
        for (input, expected) in [
            ("math", "math/"), ("  ./static/math  ", "./static/math/"), ("/", "/"), ("", ""), ("   ", ""),
            ("/assets/math/", "/assets/math/"), ("https://cdn.example.com/math", "https://cdn.example.com/math/")
        ] {
            #expect(Assets.normalize(input) == expected)
        }
        KitMath.setWebMathBaseURL("/custom/math")
        var assets = Assets()
        #expect(assets.step(.setBaseURL("/static")).isEmpty && assets.unloaded)
        let old = try requests(assets.step(.ensureLoaded), base: "/static/")
        #expect(assets.step(.setBaseURL(" /static/ ")).isEmpty)
        let next = try requests(assets.step(.setBaseURL("/new")), base: "/new/")
        #expect(assets.step(.fetched(.wasm, old[.wasm]!, nil)).isEmpty)
        #expect(assets.step(.fetched(.fonts, old[.fonts]!, [1])).isEmpty)
        #expect(assets.step(.fetched(.wasm, AttemptToken(999), [2])).isEmpty)
        #expect(assets.step(.fetched(.wasm, next[.fonts]!, [3])).isEmpty)
        #expect(assets.status == .pending && assets.loadedBytes == 0)
        #expect(assets.step(.fetched(.wasm, next[.wasm]!, [4])).isEmpty)
        #expect(assets.step(.fetched(.fonts, next[.fonts]!, [5])) == [.assetsReady])
        #expect(assets.loadedBytes == 2)
    }

    private func acceptBundle(_ worker: Driver, now: Double) throws -> AttemptToken {
        let guest = try #require(worker.next())
        let fonts = try #require(worker.next())
        #expect(guest.kind == .fetch && guest.worker.rawValue == 1)
        #expect(fonts.kind == .fetch && fonts.worker.rawValue == 2)
        #expect(worker.next() == nil)
        #expect(worker.receive(.fontAsset, token: fonts.attempt, bytes: [1], now: now) == false)
        #expect(worker.receive(.wasmAsset, token: guest.attempt, bytes: [2], now: now))
        let start = try #require(worker.next())
        #expect(start.kind == .spawn && start.bytes == [2])
        #expect(worker.next()?.kind == .timer)
        return start.worker
    }

    @Test func resetRescuesTheBusyJobFirstAndPreservesAttemptIdentity() throws {
        var pumps = 0, failed: [String] = []
        let loader = Driver.AssetLoader(decodeGuest: { $0 }, prepareFonts: { $0 == [1] },
                                        failWaiting: {}, pumpWaiting: { pumps += 1 }, notifyClients: {})
        let worker = Driver(assetLoader: loader) { key, _ in failed.append(key.src) }
        worker.enable()
        #expect(worker.setBaseURL("test", now: 0).changed && worker.next() == nil)
        #expect(worker.enqueue(job("A"), now: 1))
        #expect(worker.enqueue(job("B"), now: 2))
        let first = try acceptBundle(worker, now: 4)
        worker.receive(.ready, token: first, now: 5)
        let old = try #require(worker.next())
        #expect(old.bytes == [65])
        #expect(worker.next()?.kind == .timer)
        #expect(!worker.setBaseURL(" test/ ", now: 6).changed && worker.next() == nil)
        #expect(worker.setBaseURL("/new", now: 7).hadPriorState)
        #expect(worker.next()?.kind == .kill)
        #expect(worker.next()?.kind == .cancelAssets)
        let next = try acceptBundle(worker, now: 8)
        #expect(first != next && pumps == 2)
        #expect(!worker.receive(.initFailed, token: first, now: 9))
        worker.receive(.ready, token: next, now: 10)
        let current = try #require(worker.next())
        #expect(current.bytes == [65] && current.attempt != old.attempt)
        #expect(worker.next()?.kind == .timer)
        #expect(!worker.receive(.answer, token: old.attempt, now: 11))
        #expect(failed.isEmpty)
        #expect(worker.receive(.answer, token: current.attempt, now: 12))
        #expect(failed == ["A"])
        #expect(worker.next()?.bytes == [66])
        #expect(worker.reset().map(\.src) == ["B"])
        #expect(worker.assets.unloaded && !worker.enabled)
    }

    @Test func anActiveInitFailureEndsAllJobsAndWaitsForANewBaseURL() throws {
        var failures = 0, failed: [String] = []
        let loader = Driver.AssetLoader(decodeGuest: { $0 }, prepareFonts: { _ in true },
                                        failWaiting: { failures += 1 }, pumpWaiting: {}, notifyClients: {})
        let worker = Driver(assetLoader: loader) { key, _ in failed.append(key.src) }
        worker.enable()
        for i in 0..<MathWorkerMachine.maxQueued { #expect(worker.enqueue(job(String(i)), now: 1)) }
        #expect(!worker.enqueue(job("limit"), now: 1))
        let token = try acceptBundle(worker, now: 2)
        #expect(worker.receive(.initFailed, token: token, now: 3))
        #expect(worker.assetsFailed && worker.assets.loadedBytes == 0)
        #expect(failed == (0..<MathWorkerMachine.maxQueued).map(String.init))
        #expect(failures == 1)
        #expect(worker.next()?.kind == .kill)
        #expect(worker.next()?.kind == .cancelAssets)
        #expect(worker.enqueue(job("later"), now: 4))
        #expect(failed.last == "later" && worker.next() == nil)
        #expect(worker.setBaseURL("fixed", now: 5).hadPriorState)
        #expect(worker.next()?.kind == .cancelAssets)
        #expect(!worker.assetsFailed && worker.next() == nil)
        #expect(worker.enqueue(job("retry"), now: 6))
        #expect(worker.next()?.bytes == Array("fixed/ratex-math.wasm.deflate".utf8))
    }

    @Test func fontValidationAndURLCacheExpiry() throws {
        let pack = try #require(MathResources.loadResource(name: "katex-fonts.pack", ext: "deflate"))
        #expect(MathRaster.prepareWebFonts(pack))
        #expect(!MathRaster.prepareWebFonts(Array("<html>not a font</html>".utf8)))
        #expect(!MathRaster.prepareWebFonts([0, 1, 2]))
        var cache = MathCache()
        cache.insert(job("stale").key, entry: .failed)
        cache.insert(job("pending").key, entry: .pending)
        #expect(cache.clearFailed() == true)
        #expect(cache.entries[job("stale").key] == nil)
        #expect(cache.entries.count == 1)
        #expect(cache.clearFailed() == false)
    }

    @Test func canvasBatchesPreserveQuadraticsCubicsColorAlphaAndClipping() throws {
        let ink = MathRGBA8(r: 255, g: 127, b: 63, a: 128)
        let display = MathWire.DisplayList(width: 2, height: 2, depth: 1, items: [
            .rect(x: -1, y: -1, width: 2, height: 2, color: ink),
            .path(x: 1, y: 0, fill: false, color: .opaqueBlack, commands: [
                .moveTo(0, 0), .quadTo(1, 1, 2, 2), .cubicTo(1, 0, 1, 1, 2, 1), .close
            ]),
            .line(x: -100, y: 1, width: 1, thickness: 1, color: ink, dashed: true)
        ])
        var commands: [UInt32] = []
        let ok = MathRaster.canvasBatches(display, emPx: 10, marginPx: 1, canvasW: 30, canvasH: 30, ink: .white) {
            commands += $0
            return true
        }
        #expect(ok)
        func f(_ value: Float) -> UInt32 { value.bitPattern }
        let expected: [UInt32] = [
            8, f(0), f(0), f(11), f(11), 0x803f7fff,
            1, f(11), f(1), 3, f(21), f(11), f(31), f(21),
            4, f(21), f(1), f(21), f(11), f(31), f(11), 5, 7, 0xffffffff
        ]
        #expect(commands == expected)
        #expect(MathRaster.canvasBatches(display, emPx: 10, marginPx: 1, canvasW: 30, canvasH: 30, ink: .white) { _ in false } == false)
    }

    @Test func canvasGlyphContoursStayInOneNonzeroFill() throws {
        let glyph = MathWire.DisplayItem.glyph(x: 0, y: 1, scale: 1, charCode: 79, color: .opaqueBlack, font: "Main-Regular")
        let display = MathWire.DisplayList(width: 2, height: 2, depth: 1, items: [glyph])
        var commands: [UInt32] = []
        let ok = MathRaster.canvasBatches(display, emPx: 16, marginPx: 2, canvasW: 36, canvasH: 36, ink: .white) {
            commands += $0
            return true
        }
        try #require(ok && commands.count > 12)
        #expect(commands.suffix(2).elementsEqual([6, 0xffffffff]))
        var at = 0, moves = 0, curves = 0, fills = 0
        while at < commands.count {
            switch commands[at] {
            case 1: moves += 1; at += 3
            case 2: at += 3
            case 3: curves += 1; at += 5
            case 4: curves += 1; at += 7
            case 5: at += 1
            case 6: fills += 1; at += 2
            default:
                Issue.record("Invalid outline opcode")
                return
            }
        }
        #expect(moves == 2 && curves > 0 && fills == 1)
    }
}
