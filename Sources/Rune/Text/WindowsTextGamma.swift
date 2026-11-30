import Foundation
import RuneRef

#if os(Windows)
// The native run serializes access to its DirectWrite analysis. Defer its RGB
// texture read until a device can actually draw subpixel coverage.
final class WindowsGlyphMask: @unchecked Sendable {
    let bounds: SIMD4<Int32>
    let rect: SIMD4<Int>
    let phase: SIMD2<Int>
    let columns: Range<Int>?
    let rgb: (() -> [UInt8]?)?
    init(bounds: SIMD4<Int32>, rect: SIMD4<Int>, phase: SIMD2<Int>, columns: Range<Int>?, rgb: (() -> [UInt8]?)?) {
        self.bounds = bounds
        self.rect = rect
        self.phase = phase
        self.columns = columns
        self.rgb = rgb
    }
}
#endif

/// Skia's Windows grayscale/ClearType mask gamma & contrast correction, plus parameterized
/// per-monitor DirectWrite and OLED halation-safe LUT generation.
enum WindowsTextGamma {
    static func bucket(_ ink: SIMD4<Float>, encoded: Bool) -> UInt8 {
        func byte(_ value: Float) -> Int {
            let v = min(1, max(0, value))
            return Int(((encoded ? v : RefShader.linearToSRGB(v)) * 255).rounded())
        }
        return UInt8((54 * byte(ink.x) + 183 * byte(ink.y) + 19 * byte(ink.z)) >> 13)
    }

    /// Pinned Skia default tables (piecewise sRGB device gamma, contrast 1.0).
    /// Preserved bit-for-bit for `WindowsTextParityTests` parity.
    static let tables: [[UInt8]] = (0..<8).map { bucket in
        let base = bucket << 5
        let src = Float(base | base >> 3 | base >> 6) / 255
        let dst = 1 - src
        let linSrc = RefShader.srgbToLinear(src), linDst = RefShader.srgbToLinear(dst)
        return (0..<256).map { i in
            let raw = Float(i) / 255
            let a = raw + (1 - raw) * linDst * raw
            let out = RefShader.linearToSRGB(linSrc * a + (1 - a) * linDst)
            let v = abs(src - dst) < 1 / 256 ? a : (out - dst) / (src - dst)
            return UInt8(clamping: Int((255 * v + 0.5).rounded(.down)))
        }
    }

    /// Generates 8 ink-luminance-bucketed 256-entry coverage LUTs for explicit display `gamma`
    /// (`1.0...3.0`), enhanced `contrast` (`0.0...1.0`), and optional `oledMode`.
    ///
    /// When `oledMode` is `true`, bright-on-dark ink (`src > 0.5`, buckets `4...7`) smoothly damps
    /// effective gamma toward `1.0` and reduces contrast boost so emissive OLED text avoids
    /// halation/blooming, while dark-on-light text retains full stem contrast.
    static func makeTables(gamma: Float, contrast: Float, oledMode: Bool = false) -> [[UInt8]] {
        let g = gamma.isFinite ? min(3.0, max(1.0, gamma)) : 2.2
        let c = contrast.isFinite ? min(1.0, max(0.0, contrast)) : 1.0
        return (0..<8).map { bucket in
            let base = bucket << 5
            let src = Float(base | base >> 3 | base >> 6) / 255
            let dst = 1 - src
            let brightFactor = max(0, (src - 0.5) * 2)
            let effGamma = oledMode ? (g - (g - 1) * 0.65 * brightFactor) : g
            let effContrast = oledMode ? (c * (1 - 0.5 * brightFactor)) : c
            let invGamma = 1 / effGamma
            let linSrc = powf(src, effGamma)
            let linDst = powf(dst, effGamma)
            let contrastWeight = effContrast * linDst
            return (0..<256).map { i in
                if i == 0 { return 0 }
                if i == 255 { return 255 }
                let raw = Float(i) / 255
                let a = raw + (1 - raw) * contrastWeight * raw
                let linOut = max(0, min(1, linSrc * a + (1 - a) * linDst))
                let out = powf(linOut, invGamma)
                let v = abs(src - dst) < 1 / 256 ? a : (out - dst) / (src - dst)
                return UInt8(clamping: Int((255 * max(0, min(1, v)) + 0.5).rounded(.down)))
            }
        }
    }

    /// Cached lookup of parameterized LUTs keyed by quantized `(gamma, contrast, oledMode)`.
    static func tables(gamma: Float, contrast: Float, oledMode: Bool = false) -> [[UInt8]] {
        let g = gamma.isFinite ? min(3.0, max(1.0, gamma)) : 2.2
        let c = contrast.isFinite ? min(1.0, max(0.0, contrast)) : 1.0
        let key = CacheKey(
            gammaQ: Int((g * 20).rounded()),
            contrastQ: Int((c * 50).rounded()),
            oledMode: oledMode
        )
        return cache.lookup(key) {
            makeTables(gamma: Float(key.gammaQ) / 20, contrast: Float(key.contrastQ) / 50, oledMode: oledMode)
        }
    }

    private struct CacheKey: Hashable, Sendable {
        let gammaQ: Int
        let contrastQ: Int
        let oledMode: Bool
    }

    private final class TableCache: @unchecked Sendable {
        private let lock = NSLock()
        private let capacity = 32
        private var entries: [CacheKey: [[UInt8]]] = [:]
        private var order: [CacheKey] = []

        func lookup(_ key: CacheKey, build: () -> [[UInt8]]) -> [[UInt8]] {
            lock.lock()
            if let hit = entries[key] {
                if let idx = order.firstIndex(of: key), idx != order.count - 1 {
                    order.remove(at: idx)
                    order.append(key)
                }
                lock.unlock()
                return hit
            }
            lock.unlock()

            let built = build()
            lock.lock()
            if let hit = entries[key] {
                lock.unlock()
                return hit
            }
            if order.count >= capacity, let evicted = order.first {
                order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
            entries[key] = built
            order.append(key)
            lock.unlock()
            return built
        }
    }

    private static let cache = TableCache()
}
