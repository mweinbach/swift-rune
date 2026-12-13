import Foundation
#if os(Linux)
import CRuneLinux
#endif
#if canImport(CRuneGL)
import CRuneGL
#endif

/// Bottom of a Wayland client-side frame. The header owns the top corners
/// and window zoom does not change either arc.
enum WindowCornerMask {
    static func deviceRadius(_ logical: Float, scale: Float) -> Float {
        guard logical > 0, logical.isFinite, scale > 0, scale.isFinite else { return 0 }
        return logical * scale
    }

    /// Apply the same one-device-pixel falloff to all four premultiplied
    /// channels of the CPU presentation copy. Never touch row padding.
    static func apply(_ target: inout CpuBootTarget, radius: Float, rects: [[UInt32]]) {
        let width = target.width, height = target.height, stride = target.stride
        guard radius > 0, radius.isFinite, width > 1, height > 0,
              target.pixels.count / stride >= height else { return }
        let r = min(radius, Float(width / 2), Float(height))
        let extent = Int(r.rounded(.up))
        target.pixels.withUnsafeMutableBufferPointer { bytes in
            for dy in 0..<extent {
                let y = height - 1 - dy
                let py = Float(dy) + 0.5
                if py >= r { break }
                for dx in 0..<extent {
                    let px = Float(dx) + 0.5
                    if px >= r { break }
                    let xOffset = px - r, yOffset = py - r
                    let distance = (xOffset * xOffset + yOffset * yOffset).squareRoot()
                    let edge = min(1, distance - r + 0.5)
                    if edge <= 0 { break }
                    let coverage = 1 - edge * edge * (3 - 2 * edge)
                    for x in [dx, width - 1 - dx] {
                        if !rects.isEmpty && !rects.contains(where: {
                            $0.count >= 4 && x >= $0[0] && x < $0[2] && y >= $0[1] && y < $0[3]
                        }) { continue }
                        let offset = y * stride + x * 4
                        for channel in offset..<(offset + 4) {
                            bytes[channel] = UInt8((Float(bytes[channel]) * coverage).rounded())
                        }
                    }
                }
            }
        }
    }
}

#if os(Linux)
extension LinuxWindowSession {
    var contentCornerRadiusPx: Float {
        guard renderer != nil || rune_linux_cpu_has_alpha(window) else { return 0 }
        return WindowCornerMask.deviceRadius(rune_linux_content_corner_radius(window), scale: runtime.windowScale())
    }

    func maskCpuCorners(_ target: inout CpuBootTarget, rects: [[UInt32]]) {
        WindowCornerMask.apply(&target, radius: contentCornerRadiusPx, rects: rects)
    }
}
#endif

#if canImport(CRuneGL)
extension PortableGLRenderer {
    func maskBottomCorners(width: Int, height: Int, radius: Float, srgbBlend: Bool) throws {
        guard radius > 0, radius.isFinite else { return }
        var message = [CChar](repeating: 0, count: 512)
        let ok = message.withUnsafeMutableBufferPointer { buffer in
            rune_gl_mask_bottom_corners(handle, Int32(clamping: width), Int32(clamping: height),
                                        radius, srgbBlend ? 1 : 0, buffer.baseAddress, buffer.count)
        }
        guard ok != 0 else {
            let description = message.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            throw RenderError(description)
        }
    }
}
#endif
