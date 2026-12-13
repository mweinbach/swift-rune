import Foundation

/// Convert premultiplied surface readbacks to straight RGBA in place.
/// Swizzle before division. An sRGB attachment stores an encoded linear
/// product, while a plain UNORM target stores a byte-space product.
public enum SurfaceAlpha {
    private static let decode = (0..<256).map { FrameCapture.srgbDecode(Float($0) / 255) }

    public static func straightAlpha(_ pixels: inout [UInt8]) {
        premulToStraightRGBA(&pixels, bgra: false, srgbTarget: true)
    }

    public static func premulToStraightRGBA(_ pixels: inout [UInt8], bgra: Bool, srgbTarget: Bool) {
        pixels.withUnsafeMutableBufferPointer { buffer in
            let end = buffer.count & ~3
            var index = 0
            while index < end {
                if bgra { buffer.swapAt(index, index + 2) }
                let alpha = buffer[index + 3]
                if alpha == 0 {
                    buffer[index] = 0
                    buffer[index + 1] = 0
                    buffer[index + 2] = 0
                } else if alpha < 255 {
                    if srgbTarget {
                        let fraction = Float(alpha) / 255
                        for c in index..<(index + 3) {
                            let value = decode[Int(buffer[c])] / fraction
                            buffer[c] = UInt8((FrameCapture.srgbEncode(min(1, value)) * 255).rounded())
                        }
                    } else {
                        let divisor = UInt32(alpha)
                        for c in index..<(index + 3) {
                            buffer[c] = UInt8(clamping: (UInt32(buffer[c]) * 255 + divisor / 2) / divisor)
                        }
                    }
                }
                index += 4
            }
        }
    }
}

/// Reusable premultiplied composition target. Its Metal or OpenGL
/// conversion pass reads exact texels and writes straight alpha without
/// a CPU round trip. A resize retains the existing shader and pipeline.
public final class AlphaSurface {
    public private(set) var texture: GpuFrameTexture
    public var device: GpuFrameDevice { texture.device }
    public var format: GpuTextureFormat { texture.format }
    private var pass: GpuFrameConversion?

    public init(device: GpuFrameDevice, format: GpuTextureFormat, size: (Int, Int)) throws {
        texture = try Self.target(device, format: format, size: size)
    }

    private static func target(
        _ device: GpuFrameDevice, format: GpuTextureFormat, size: (Int, Int)
    ) throws -> GpuFrameTexture {
        try device.makeTexture(width: max(1, size.0), height: max(1, size.1), format: format,
                               usage: [.renderAttachment, .textureBinding, .copySrc, .copyDst])
    }

    public func resize(_ size: (Int, Int)) throws {
        guard texture.width != max(1, size.0) || texture.height != max(1, size.1) else { return }
        texture = try Self.target(device, format: format, size: size)
    }

    public func draw(_ commands: GpuFrameCommands, into destination: GpuFrameTexture? = nil) throws {
        let target = destination ?? commands.target
        guard !commands.committed, commands.device === device, target.usage.contains(.renderAttachment),
              target.format == format, target !== texture, target.device === device, target.size == texture.size else {
            throw OffscreenRenderError.capture("Incompatible straight-alpha destination or command buffer")
        }
        let pipeline = try pass ?? GpuFrameConversion(device: device, format: format)
        pass = pipeline
        try pipeline.encode(commands, from: texture, into: target, encode: .native, straight: true)
    }
}
