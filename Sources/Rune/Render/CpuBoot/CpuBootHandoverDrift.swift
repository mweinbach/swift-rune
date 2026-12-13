import Foundation
#if os(Linux) || os(Windows)
import CRuneGL
#endif

extension CpuBootDriftMeter {
    static func wantsDrift(_ value: String?) -> Bool {
        value.map { $0 != "0" } ?? false
    }

    public static var isEnabled: Bool {
        wantsDrift(ProcessInfo.processInfo.environment["RUNE_CPU_BOOT_DRIFT"])
    }

    /// Native GL presents straight sRGB. Compare the device bytes in the
    /// original blend space, including translucent pixels in linear roots.
    static func premultiplyPresented(_ rgba: inout [UInt8], srgbBlend: Bool) {
        for start in stride(from: 0, to: rgba.count - 3, by: 4) {
            let alpha = rgba[start + 3]
            if alpha == 255 { continue }
            for channel in start..<(start + 3) {
                let v = rgba[channel]
                if srgbBlend {
                    rgba[channel] = UInt8((UInt32(v) * UInt32(alpha) + 127) / 255)
                } else {
                    let linear = CpuBootBlend.srgbToLinear(v)
                    rgba[channel] = CpuBootBlend.linearToSrgbByte(linear * (Float(alpha) / 255))
                }
            }
        }
    }

    #if os(Linux) || os(Windows)
    /// Read the currently bound presentation buffer after drawing, before
    /// swap. This path runs only during an explicitly requested handover check.
    @discardableResult
    static func sampleGL(_ target: CpuBootTarget, frame: RenderFrame, resolve: RuneGLResolve) -> CpuBootDrift? {
        guard target.width == frame.width, target.height == frame.height,
              let width = Int32(exactly: frame.width), let height = Int32(exactly: frame.height),
              width > 0, height > 0,
              let count = pixelsRGBAByteLen(UInt32(width), UInt32(height)) else { return nil }
        var rgba = [UInt8](repeating: 0, count: count)
        let read = rgba.withUnsafeMutableBufferPointer {
            rune_gl_window_snapshot(resolve, 0, 0, width, height, height, $0.baseAddress, $0.count)
        }
        guard read != 0 else { return nil }
        premultiplyPresented(&rgba, srgbBlend: frame.srgbBlend)
        let result = drift(.bgra(target.pixels, width: target.width, height: target.height, stride: target.stride),
                           .rgba(rgba, width: frame.width, height: frame.height))
        RuneStandardIO.error("rune: cpu boot drift: \(result.differ) of \(result.pixels) px differ from the GPU's first frame, \(result.overTwo) by more than 2 (max \(result.max))\n")
        return result
    }
    #endif
}
