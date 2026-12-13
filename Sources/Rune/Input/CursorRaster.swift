import Foundation
import RuneRef

/// Native cursor dimensions are physical pixels. The PNG assets and their hotspots
/// are authored for a 2x display, independently of a Rune view's zoom factor.
struct CursorRaster: Equatable, Sendable {
    let rgba: [UInt8]
    let width: Int
    let height: Int
    let hot: SIMD2<Int>
    let scale: Float

    static func decode(_ image: CursorImage, scale requested: Float) throws -> Self {
        guard let size = image.pngSize() else { throw CursorImageError.notPNG }
        let scale = requested.isFinite && requested > 0 ? requested : 2
        let width = (Float(size.width) * (scale / 2)).rounded()
        let height = (Float(size.height) * (scale / 2)).rounded()
        guard (1...256).contains(size.width), (1...256).contains(size.height),
              width <= 1024, height <= 1024 else {
            throw CursorImageError.invalidDimensions(width: size.width, height: size.height, maxSide: 256)
        }
        let decoded = try PortablePNG.decode(Data(image.bytes), maxDimension: 256)
        let w = max(1, Int(width)), h = max(1, Int(height))
        let resized = resample(decoded.rgba, from: (size.width, size.height), to: (w, h), crisp: image.crisp)
        return Self(rgba: resized, width: w, height: h, hot: .init(
            CursorImage.clampedHotInt(image.hot.x * scale, limit: w - 1),
            CursorImage.clampedHotInt(image.hot.y * scale, limit: h - 1)
        ), scale: scale)
    }

    private typealias Pixel = SIMD4<Float>
    private struct Tap {
        let start: Int
        let weights: [Float]
    }

    /// The triangle filter widens while downsampling so one-pixel strokes survive.
    private static func kernel(from source: Int, to target: Int) -> [Tap] {
        let ratio = Float(source) / Float(target)
        let radius = max(1, ratio)
        return (0..<target).map { index in
            let center = (Float(index) + 0.5) * ratio
            let start = max(0, Int((center - radius).rounded(.down)))
            let end = min(source, Int((center + radius).rounded(.up)))
            let raw = (start..<end).map { max(0, 1 - abs((Float($0) - (center - 0.5)) / radius)) }
            let sum = raw.reduce(0, +)
            return Tap(start: start, weights: raw.map { $0 / sum })
        }
    }

    private static func resample(
        _ source: [UInt8], from src: (w: Int, h: Int), to dst: (w: Int, h: Int), crisp: Bool
    ) -> [UInt8] {
        if src == dst { return source }
        var result = [UInt8](repeating: 0, count: dst.w * dst.h * 4)
        if crisp {
            for y in 0..<dst.h {
                let sy = (2 * y + 1) * src.h / (2 * dst.h)
                for x in 0..<dst.w {
                    let sx = (2 * x + 1) * src.w / (2 * dst.w)
                    let i = (sy * src.w + sx) * 4, j = (y * dst.w + x) * 4
                    for c in 0..<4 { result[j + c] = source[i + c] }
                }
            }
            return result
        }

        // Interpolate premultiplied colors, so RGB hidden under fully transparent
        // pixels never introduces a dark or tinted fringe around the pointer.
        let cols = kernel(from: src.w, to: dst.w)
        let rows = kernel(from: src.h, to: dst.h)
        var line = [Pixel](repeating: .zero, count: src.w)
        for (y, row) in rows.enumerated() {
            for x in 0..<src.w {
                var sum = Pixel.zero
                for (k, weight) in row.weights.enumerated() where weight > 0 {
                    let i = ((row.start + k) * src.w + x) * 4
                    let alpha = Int(source[i + 3])
                    var pixel = Pixel.zero
                    for c in 0..<3 { pixel[c] = Float((Int(source[i + c]) * alpha + 127) / 255) }
                    pixel.w = Float(alpha)
                    sum += pixel * weight
                }
                line[x] = sum
            }
            for (x, col) in cols.enumerated() {
                var pixel = Pixel.zero
                for (k, weight) in col.weights.enumerated() { pixel += line[col.start + k] * weight }
                let j = (y * dst.w + x) * 4
                let a = min(255, Int(pixel.w.rounded()))
                result[j + 3] = UInt8(a)
                guard a > 0 else { continue }
                for c in 0..<3 {
                    let channel = Int(pixel[c].rounded())
                    result[j + c] = UInt8(clamping: (channel * 255 + a / 2) / a)
                }
            }
        }
        return result
    }
}

/// Failed decodes are retained too. A malformed cursor should have a one-time
/// cost even if the host receives thousands of mouse events over that element.
// Diagnostics can query the same cache again synchronously. Use a stable
// object and publish the failure entry before calling any listeners.
final class CursorImageCache<Value> {
    private struct Entry {
        let image: CursorImage
        let scale: UInt32
        let cursor: Value?
        let cost: Int
    }

    private var entries: [Entry] = []
    private(set) var bytes = 0
    private(set) var decodes = 0
    var count: Int { entries.count }

    func get(
        _ image: CursorImage, scale: Float, make: (CursorRaster) -> Value?
    ) -> Value? {
        if let index = entries.firstIndex(where: { $0.scale == scale.bitPattern && $0.image == image }) {
            if index != entries.count - 1 {
                let entry = entries.remove(at: index)
                entries.append(entry)
            }
            return entries.last?.cursor
        }
        decodes += 1
        let decoded: CursorRaster?
        var reason: Error?
        do {
            decoded = try CursorRaster.decode(image, scale: scale)
        } catch {
            decoded = nil
            reason = error
        }
        let cursor = decoded.flatMap(make)
        let cost = cursor == nil ? 0 : (decoded?.rgba.count ?? 0)
        entries.append(Entry(image: image, scale: scale.bitPattern, cursor: cursor, cost: cost))
        bytes += cost
        while entries.count > 1 && (entries.count > 32 || bytes > 8 * 1_024 * 1_024) {
            bytes -= entries.removeFirst().cost
        }
        if cursor == nil { image.reportRejection(reason) }
        return cursor
    }
}

extension CursorImageCache where Value == CursorRaster {
    func raster(_ image: CursorImage, at scale: Float) -> CursorRaster? {
        get(image, scale: scale) { $0 }
    }
}

/// A window relinquishes its cursor exactly once. Moving into another application
/// must not repeatedly reset that application's cursor on our redraws.
struct NativeCursorState {
    private(set) var active = false
    private(set) var cursor: Cursor = .default
    private var scale: Float = 0

    var holdsImage: Bool {
        if case .image = cursor { return active }
        return false
    }

    mutating func next(_ desired: Cursor, active: Bool, scale: Float = 2) -> Cursor? {
        let old = self.active
        let value = active ? desired : .default
        let changed = old != active || cursor != value
        self.active = active
        cursor = value
        let rescaled = holdsImage && self.scale != scale
        self.scale = scale
        return changed && (active || old) || rescaled ? value : nil
    }
}
