import Foundation
import Testing
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Shared GPU test gating (`RUNE_ALLOW_NO_GPU=1`) and pixel conversion helpers for `RuneLightTests`,
/// mirroring upstream `rune::render::Gpu::test_headless()` (`crates/rune-light/tests/render/*`).
enum RuneLightTestSupport {
    static func allowNoGPU(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let raw = environment["RUNE_ALLOW_NO_GPU"] else { return false }
        switch raw {
        case "1", "true", "TRUE", "yes":
            return true
        default:
            return false
        }
    }

    #if canImport(Metal)
    static func requireMetalDevice(
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> (device: MTLDevice, queue: MTLCommandQueue)? {
        if let device = MTLCreateSystemDefaultDevice(),
           let queue = device.makeCommandQueue() {
            return (device, queue)
        }
        if allowNoGPU() {
            FileHandle.standardError.write(Data("skipped: no GPU adapter (RUNE_ALLOW_NO_GPU=1)\n".utf8))
            return nil
        }
        Issue.record(
            "No Metal GPU adapter available (set RUNE_ALLOW_NO_GPU=1 to skip)",
            sourceLocation: sourceLocation
        )
        return nil
    }
    #endif

    static func f32ToF16(_ v: Float) -> UInt16 {
        let bits = v.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int32((bits >> 23) & 0xff)
        let mant = bits & 0x007f_ffff
        if exp == 255 {
            return sign | 0x7c00 | (mant != 0 ? 1 : 0)
        }
        let e = exp - 127 + 15
        if e >= 31 {
            return sign | 0x7c00
        }
        if e <= 0 {
            if e < -10 {
                return sign
            }
            let m = (mant | 0x0080_0000) >> UInt32(1 - e + 13)
            return sign | UInt16(m)
        }
        return sign | (UInt16(e) << 10) | UInt16(mant >> 13)
    }

    static func f16ToF32(_ bits: UInt16) -> Float {
        let sign = UInt32(bits >> 15) << 31
        let exp = UInt32((bits >> 10) & 0x1f)
        let mant = UInt32(bits & 0x3ff)
        if exp == 0 {
            if mant == 0 {
                return Float(bitPattern: sign)
            }
            let v = Float(mant) * Float(0x1p-24)
            return sign != 0 ? -v : v
        }
        if exp == 31 {
            return Float(bitPattern: sign | 0x7f80_0000 | (mant << 13))
        }
        return Float(bitPattern: sign | ((exp + 112) << 23) | (mant << 13))
    }

    /// Deterministic FNV-1a 64-bit hash matching `PrecompiledMetallib.fnv64` (pure Swift, GPU-free).
    static func fnv64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }

    static func fnv64Hex(_ string: String) -> String {
        let s = String(fnv64(string), radix: 16, uppercase: false)
        return s.count < 16 ? String(repeating: "0", count: 16 - s.count) + s : s
    }
}
