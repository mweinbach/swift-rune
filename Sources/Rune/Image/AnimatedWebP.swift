#if canImport(CRuneDesktopImages) || (canImport(ImageIO) && canImport(CoreGraphics))
import Foundation
#if os(Linux)
import CRuneDesktopImages
#endif

/// Reassemble a single WebP ANMF payload for the native still decoder. Holding one
/// compositing canvas avoids materializing every frame through a platform animation API.
internal final class AnimatedWebP: RasterAnimationCursor {
    private let bytes: [UInt8]
    private let width: Int
    private let height: Int
    let maxDimension: Int?
    private let orientation: UInt8
    #if os(Linux)
    private let profile: UnsafeMutableRawPointer?
    #endif
    private var pos = 30
    private var canvas: Data
    private(set) var loopCount: Int = 0
    var retainedBytes: Int { bytes.count + canvas.count * 2 }

    init(_ data: Data, maxDimension: Int?, limits: ImageLimits) throws {
        let input = Array(data)
        guard input.count >= 30, input.starts(with: "RIFF".utf8), input[8..<16].elementsEqual("WEBPVP8X".utf8),
              input[16..<20].elementsEqual([10, 0, 0, 0]), input[20] & 2 != 0 else {
            throw ImageError("Invalid animated WebP header")
        }
        bytes = input
        orientation = input[20] & 0x08 == 0 ? 1 : RasterProbe(input).animatedWebPOrientation
        width = 1 + Self.u24(input, 24)
        height = 1 + Self.u24(input, 27)
        let sourceLimits = maxDimension == nil ? limits : limits.forSourceDecode
        guard sourceLimits.fits(width: UInt32(width), height: UInt32(height)),
              width <= (Int.max - bytes.count) / 8 / height else {
            throw ImageError("WebP canvas exceeds the image limit")
        }
        self.maxDimension = maxDimension
        let output = ImageThumbnail.size(width: width, height: height, maxDimension: maxDimension)
        guard limits.fits(width: UInt32(output.0), height: UInt32(output.1)) else {
            throw ImageError("WebP thumbnail exceeds the image limit")
        }
        #if os(Linux)
        let icc = input[20] & 0x20 == 0 ? nil : ImageICCTransform.extractEmbeddedProfile(input)
        profile = icc?.withUnsafeBytes {
            rune_image_rgba_profile($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        #endif
        canvas = Data(count: width * height * 4)
    }

    #if os(Linux)
    deinit { rune_image_release_rgba_profile(profile) }
    #endif

    func finish(_ raw: AnimatedImageFrame, transform: ImageICCTransform?) throws -> AnimatedImageFrame {
        try ImageThumbnail.finish(
            raw, maxPx: maxDimension.map { UInt32(clamping: $0) }, transform: transform, orientation: orientation
        ) { rgba, transform in
            #if os(Linux)
            // Preserve the system decoder’s ICC interpolation without altering
            // the animation canvas that later ANMF patches depend on.
            if let profile, rgba.withUnsafeMutableBufferPointer({
                rune_image_apply_rgba_profile(profile, $0.baseAddress, $0.count)
            }) != 0 { return }
            #endif
            transform.applyRGBA(&rgba)
        }
    }

    private static func u24(_ bytes: [UInt8], _ i: Int) -> Int {
        Int(bytes[i]) | (Int(bytes[i + 1]) << 8) | (Int(bytes[i + 2]) << 16)
    }

    func nextRawFrame() throws -> AnimatedImageFrame? {
        while let chunk = ImageHeaderValidator.readRiffChunk(bytes, start: pos, end: bytes.count) {
            let tag = bytes[pos..<(pos + 4)]
            pos = chunk.next
            let offset = chunk.payloadStart
            let size = chunk.payloadEnd - offset
            if tag.elementsEqual("ANIM".utf8) {
                guard size >= 6 else { throw ImageError("Truncated WebP playback settings") }
                loopCount = Int(bytes[offset + 4]) | Int(bytes[offset + 5]) << 8
            }
            guard tag.elementsEqual("ANMF".utf8) else { continue }
            guard size >= 24 else { throw ImageError("Truncated WebP animation frame") }
            let x = 2 * Self.u24(bytes, offset)
            let y = 2 * Self.u24(bytes, offset + 3)
            let w = 1 + Self.u24(bytes, offset + 6)
            let h = 1 + Self.u24(bytes, offset + 9)
            let duration = AnimationScanner.frameDurationSeconds(ms: Double(Self.u24(bytes, offset + 12)))
            let flags = bytes[offset + 15]
            guard x + w <= width, y + h <= height else { throw ImageError("WebP frame outside canvas") }

            // Only alpha and image chunks belong in a frame. The extended header carries
            // the new canvas bounds and alpha flag for a separate ALPH + VP8 payload.
            let payload = bytes[(offset + 16)..<chunk.payloadEnd]
            let alpha = payload.starts(with: "ALPH".utf8)
            guard alpha || payload.starts(with: "VP8 ".utf8) || payload.starts(with: "VP8L".utf8),
                  let riffSize = UInt32(exactly: 4 + (alpha ? 18 : 0) + payload.count) else {
                throw ImageError("Invalid WebP animation frame")
            }
            var encoded = Data("RIFF".utf8)
            withUnsafeBytes(of: riffSize.littleEndian) { encoded.append(contentsOf: $0) }
            encoded.append(contentsOf: "WEBP".utf8)
            if alpha {
                encoded.append(contentsOf: "VP8X".utf8)
                encoded.append(contentsOf: [10, 0, 0, 0, 16, 0, 0, 0])
                encoded.append(contentsOf: bytes[(offset + 6)..<(offset + 12)])
            }
            encoded.append(contentsOf: payload)
            let patch = try RasterAnimation.decodePatch(encoded, width: w, height: h)
            AnimatedPNG.composite(
                patch, x: x, y: y, width: w, height: h,
                blend: flags & 2 == 0, stride: width, canvas: &canvas
            )
            let frame = AnimatedImageFrame(
                decodedWidth: UInt32(width), height: UInt32(height),
                rgba: canvas,
                durationSeconds: duration
            )
            if flags & 1 != 0 {
                for row in y..<(y + h) {
                    let begin = (row * width + x) * 4
                    canvas.resetBytes(in: begin..<(begin + w * 4))
                }
            }
            return frame
        }
        return nil
    }
}
#endif
