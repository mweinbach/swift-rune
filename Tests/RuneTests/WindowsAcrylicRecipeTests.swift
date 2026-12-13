import Testing
import RuneMotion
@testable import Rune

@Suite("Composition brushes and Windows material policy")
struct WindowsAcrylicRecipeTests {
    private func chroma(_ c: [Float]) -> Float { (c.max() ?? 0) - (c.min() ?? 0) }

    @Test func bothThemeGraphsPreserveContrastAndBackdropHue() {
        let white: [Float] = [1, 1, 1], black: [Float] = [0, 0, 0]
        let specs: [(SystemMaterial, Bool, UInt8, Float, Float)] = [
            (.glass, true, 0x2c, 0, 0.85), (.glass, false, 0xfc, 0, 0.78),
            (.popover, true, 0x2c, 0.15, 0.96), (.popover, false, 0xfc, 0, 0.85),
            (.sidebar, true, 0x20, 0.50, 0.96), (.sidebar, false, 0xf3, 0, 0.90)
        ]
        for (material, dark, gray, tint, luminosity) in specs {
            let recipe = AcrylicRecipe.forMaterial(material, dark: dark)
            #expect(recipe.tint == [gray, gray, gray])
            #expect(recipe.tintOpacity == tint)
            #expect(recipe.luminosityOpacity == luminosity)
            #expect(AcrylicRecipe.fromKey(recipe.cacheKey()) == recipe)
            let graph = recipe.graphDesc()
            #expect(graph.luminosityBlendMode == 22)
            #expect(graph.tintBlendMode == 23)
            #expect(graph.luminosityColor.w == luminosity && graph.tintColor.w == tint)
            #expect(graph.saturationMatrix == nil)
            let text = Tok.theme(dark: dark).text
            let themed = [text.r, text.g, text.b].map(Color.extendedSrgbEncode)
            let extreme = dark ? white : black
            for background in [white, black] {
                let actual = simulateAcrylicSRGB(recipe, backdrop: background)
                #expect(wcagContrast(extreme, actual) >= 7)
                #expect(wcagContrast(themed, actual) >= 7)
                let tint = simulateFlatTintSRGB(windowsFlatTintColor(dark: dark), backdrop: background)
                #expect(wcagContrast(extreme, tint) >= (dark ? 7 : 10))
                #expect(wcagContrast(themed, tint) >= (dark ? 6 : 8))
            }
            let vivid = simulateAcrylicSRGB(recipe, backdrop: [0, 0.4, 1])
            #expect(chroma(vivid) > (dark ? 0.08 : 0.05))
            #expect(vivid[2] > vivid[0])
        }
    }

    @Test func saturationRespectsD2DRowOrderAndPerDrawOverrides() throws {
        let params = MaterialParams(tintOpacity: 0.08, luminosityOpacity: 0.65, saturation: 1.8)
        let dark = AcrylicRecipe.resolve(material: .glass, dark: true, params: params)
        let bright = AcrylicRecipe.resolve(material: .glass, dark: false, params: params)
        #expect(dark.tint == [44, 44, 44])
        #expect(bright.tint == [252, 252, 252])
        #expect(dark.tintOpacity == 0.08 && dark.luminosityOpacity == 0.65)
        #expect(dark.graphDesc().saturationMatrix == saturationColorMatrix(1.8))
        let blue = try #require(Color.hex("#2060c0"))
        let tinted = AcrylicRecipe.resolve(material: .glass, dark: true, params: params.tint(blue))
        #expect(tinted.tint == [32, 96, 192])
        let weights: [Float] = [0.2126, 0.7152, 0.0722]
        for i in 0..<3 {
            var channel: [Float] = [0, 0, 0]
            channel[i] = 1
            let gray = applyColorMatrixSRGB(saturationColorMatrix(0), channel)
            #expect(gray.allSatisfy { abs($0 - weights[i]) < 1e-5 })
        }
        func luma(_ c: [Float]) -> Float { zip(c, weights).map(*).reduce(0, +) }
        let muted: [Float] = [0.8, 0.3, 0.3]
        #expect(applyColorMatrixSRGB(saturationColorMatrix(1), muted) == muted)
        let boosted = applyColorMatrixSRGB(saturationColorMatrix(1.5), muted)
        #expect(abs(chroma(boosted) - chroma(muted) * 1.5) < 1e-4)
        #expect(abs(luma(boosted) - luma(muted)) < 1e-4)

        func backdrop(_ saturation: Float) -> [Float] {
            let recipe = AcrylicRecipe.resolve(material: .glass, dark: true, params: .init(saturation: saturation))
            return simulateAcrylicSRGB(recipe, backdrop: [0.4, 0.5, 0.7])
        }
        #expect(chroma(backdrop(1.8)) > chroma(backdrop(1)) * 1.3)
        #expect(chroma(backdrop(0)) < 1e-4)
    }

    @Test func brushPressureOnlyEvictsTheOldestUnusedVisuals() throws {
        let cache = AcrylicBrushCache<Int>(maxEntries: 2)
        var calls = 0
        var closed: [Int] = []
        func key(_ saturation: UInt16) -> AcrylicBrushKey {
            AcrylicBrushKey(tint: [44, 44, 44], tintMilli: 0, luminosityMilli: 850, saturationCenti: saturation)
        }
        func load(_ sat: UInt16) throws -> Int? {
            try cache.getOrCreate(key: key(sat), create: { _ in
                calls += 1
                return .success(calls)
            }, close: { closed.append($0) }).get()
        }
        #expect(try load(100) == 1)
        #expect(try load(150) == 2)
        #expect(try load(100) == 1)
        #expect(try load(200) == 3)
        #expect(cache.count == 3)
        cache.evictUnused(inUse: { $0 == key(200) }, close: { closed.append($0) })
        #expect(closed == [2])
        #expect(try load(250) == 4)
        cache.evictUnused(inUse: { _ in true }, close: { closed.append($0) })
        #expect(cache.count == 3)
        cache.evictUnused(inUse: { $0 == key(250) }, close: { closed.append($0) })
        #expect(closed == [2, 1])
        cache.clear { closed.append($0) }
        #expect(closed.sorted() == [1, 2, 3, 4])
        #expect(cache.count == 0)
    }

    @Test func failedFactoryClosesTheWholeTargetAndNeverRetries() throws {
        let cache = AcrylicBrushCache<Int>()
        var calls = 0
        var closed: [Int] = []
        let keys = ALL_WINDOWS_ACRYLIC_VARIANTS.map { AcrylicRecipe.forMaterial($0.0, dark: $0.1).cacheKey() }
        for (index, key) in (keys + [keys[0]]).enumerated() {
            let value = cache.getOrCreate(key: key, create: { _ in
                calls += 1
                return calls == 4 ? .failure("unavailable") : .success(calls)
            }, close: { closed.append($0) })
            if index < 3 {
                #expect(try value.get() == index + 1)
            } else if index == 3 {
                #expect(value == .failure("unavailable"))
            } else {
                #expect(try value.get() == nil)
            }
        }
        #expect(calls == 4 && cache.isFailed)
        #expect(closed.sorted() == [1, 2, 3])
        #expect(cache.count == 0)
    }
}
