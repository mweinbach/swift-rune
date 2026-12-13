import Foundation

/// Integer premultiplied filtering for app and tray icons. Keep the extra eight
/// bits of precision until the end so transparent borders do not darken edges.
enum IconResize {
    private typealias Pixel = SIMD4<UInt16>
    private typealias Accumulator = SIMD4<UInt64>

    static func rgba(_ source: Data, width: Int, height: Int, toWidth w: Int, height h: Int) -> Data {
        guard valid(w, h) else { return Data() }
        guard valid(width, height), source.count >= width * height * 4 else {
            return Data(count: w * h * 4)
        }
        if w == width, h == height { return Data(source.prefix(w * h * 4)) }
        return start(source, width, height, w, h).finish(w, h)
    }

    /// The large and small Win32 strikes share their exact 2×2 reductions.
    static func pair(_ source: Data, width: Int, height: Int, small: Int, big: Int) -> (Data, Data) {
        if valid(width, height), valid(big, big), small > 0, small < big,
           width >= big * 2, height >= big * 2, width.isMultiple(of: 2), height.isMultiple(of: 2),
           source.count >= width * height * 4 {
            let common = start(source, width, height, big, big)
            return (common.halved(towards: small, small).finish(small, small), common.finish(big, big))
        }
        return (rgba(source, width: width, height: height, toWidth: small, height: small),
                rgba(source, width: width, height: height, toWidth: big, height: big))
    }

    private static func valid(_ width: Int, _ height: Int) -> Bool {
        (1...8192).contains(width) && (1...8192).contains(height)
    }

    private static func start(_ source: Data, _ width: Int, _ height: Int, _ w: Int, _ h: Int) -> Image {
        source.withUnsafeBytes { raw -> Image in
            let bytes = raw.bindMemory(to: UInt8.self)
            func pixel(_ index: Int) -> Pixel {
                let i = index * 4
                let alpha = UInt16(bytes[i + 3])
                return .init(UInt16(bytes[i]) * alpha, UInt16(bytes[i + 1]) * alpha,
                             UInt16(bytes[i + 2]) * alpha, alpha * 255)
            }
            if width >= w * 2, height >= h * 2, width.isMultiple(of: 2), height.isMultiple(of: 2) {
                // Avoid allocating a full 16-bit intermediate for large source art.
                return halve(width, height, pixel).halved(towards: w, h)
            }
            return Image(width: width, height: height, pixels: (0..<(width * height)).map(pixel))
        }
    }

    private static func halve(_ width: Int, _ height: Int, _ pixel: (Int) -> Pixel) -> Image {
        var dst = [Pixel]()
        dst.reserveCapacity(width * height / 4)
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                let i = y * width + x
                let top = SIMD4<UInt32>(truncatingIfNeeded: pixel(i)) &+ SIMD4<UInt32>(truncatingIfNeeded: pixel(i + 1))
                let bottom = SIMD4<UInt32>(truncatingIfNeeded: pixel(i + width)) &+ SIMD4<UInt32>(truncatingIfNeeded: pixel(i + width + 1))
                dst.append(Pixel(truncatingIfNeeded: (top &+ bottom &+ 2) &>> 2))
            }
        }
        return Image(width: width / 2, height: height / 2, pixels: dst)
    }

    private struct Image {
        var width, height: Int
        var pixels: [Pixel]

        func halved(towards w: Int, _ h: Int) -> Self {
            var image = self
            while image.width >= w * 2, image.height >= h * 2,
                  image.width.isMultiple(of: 2), image.height.isMultiple(of: 2) {
                image = halve(image.width, image.height) { image.pixels[$0] }
            }
            return image
        }

        /// Downsample by box area or bilinearly interpolate pixel centres.
        /// Weights are rational to make every platform round the same way.
        func resample(to count: Int, horizontal: Bool) -> Self {
            let n = horizontal ? width : height
            guard count != n else { return self }
            let lanes = horizontal ? height : width
            let divisor = UInt64(n > count ? n : count * 2)
            var dst = [Pixel](repeating: .zero, count: count * lanes)
            for i in 0..<count {
                let start = i * n
                let end = start + n
                let centre = max(0, (2 * i + 1) * n - count)
                let linear = min(n - 1, centre / (count * 2))
                let remainder = UInt64(centre % (count * 2))
                for lane in 0..<lanes {
                    func sample(_ j: Int) -> Accumulator {
                        Accumulator(truncatingIfNeeded: pixels[horizontal ? lane * n + j : j * lanes + lane])
                    }
                    var sum = Accumulator.zero
                    if n > count {
                        for j in (start / count)...((end - 1) / count) {
                            let weight = min(end, (j + 1) * count) - max(start, j * count)
                            sum &+= sample(j) &* UInt64(weight)
                        }
                    } else {
                        sum = sample(linear) &* (divisor - remainder)
                        sum &+= sample(min(linear + 1, n - 1)) &* remainder
                    }
                    let rounded = (sum &+ divisor / 2) / divisor
                    dst[horizontal ? lane * count + i : i * lanes + lane] = Pixel(truncatingIfNeeded: rounded)
                }
            }
            return .init(width: horizontal ? count : width, height: horizontal ? height : count, pixels: dst)
        }

        func finish(_ w: Int, _ h: Int) -> Data {
            let output = resample(to: w, horizontal: true).resample(to: h, horizontal: false)
            var bytes = Data(count: output.pixels.count * 4)
            bytes.withUnsafeMutableBytes { raw in
                let dst = raw.bindMemory(to: UInt8.self)
                for (index, p) in output.pixels.enumerated() {
                    let alpha = UInt32(p.w)
                    let a = UInt8((alpha + 127) / 255)
                    guard a > 0 else { continue }
                    let i = index * 4
                    for c in 0..<3 {
                        dst[i + c] = UInt8(clamping: (UInt32(p[c]) * 255 + alpha / 2) / alpha)
                    }
                    dst[i + 3] = a
                }
            }
            return bytes
        }
    }
}

extension AppIcon {
    public func resized(width: Int, height: Int) -> AppIcon? {
        guard (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        return AppIcon(width: width, height: height,
                       rgba: IconResize.rgba(rgba, width: self.width, height: self.height,
                                             toWidth: width, height: height))
    }
}
