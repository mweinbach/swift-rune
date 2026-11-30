import Foundation
import Rune
import RuneKit

/// Scaled raster decoding (`ImageCache.loadScaled`), intrinsic SVG dimensions
/// (`CachedImage.intrinsicSize`), and embedded Display P3 ICC-to-sRGB colour conversion
/// (`examples/kit-gallery/src/stories/images.rs`).
private let imageTargetPts: [Float] = [32.0, 64.0, 128.0]
private let imageTargetLabels: [String] = ["32 pt @ 2x", "64 pt @ 2x", "128 pt @ 2x"]

public let galleryBadgeSVG: Data = Data("""
<svg xmlns="http://www.w3.org/2000/svg" width="24" height="12" viewBox="0 0 24 12">
  <rect x="0.5" y="0.5" width="23" height="11" rx="2.5" fill="#1f6feb" stroke="#79c0ff" stroke-width="1"/>
  <circle cx="6.5" cy="6" r="2.5" fill="#ffffff"/>
  <rect x="11.5" y="4.5" width="8.5" height="3" rx="1.5" fill="#ffffff" fill-opacity="0.88"/>
</svg>
""".utf8)

public let galleryWideSVG: Data = Data("""
<svg xmlns="http://www.w3.org/2000/svg" width="5000" height="250" viewBox="0 0 5000 250">
  <rect width="5000" height="250" rx="24" fill="#161b22"/>
  <rect x="40" y="40" width="1560" height="170" rx="16" fill="#238636"/>
  <rect x="1720" y="40" width="1560" height="170" rx="16" fill="#1f6feb"/>
  <rect x="3400" y="40" width="1560" height="170" rx="16" fill="#8957e5"/>
</svg>
""".utf8)

public final class GalleryImageDemo: @unchecked Sendable {
    private var waker: Waker?
    private var cache: ImageCache?
    private var png: Data?
    public var targetIdx: Int = 0
    public var rasterFull: CachedImage?
    public var rasterScaled: CachedImage?
    public var iccUntagged: CachedImage?
    public var iccDisplayP3: CachedImage?
    public var svgDefault: CachedImage?
    public var svgScaled: CachedImage?
    public var svgCapped: CachedImage?

    public init() {}

    public func setWaker(_ waker: Waker) {
        self.waker = waker
    }

    public var isLoaded: Bool {
        cache != nil
    }

    public func enter(wait: Bool) {
        if cache == nil {
            let wakeClosure: @Sendable () -> Void = { [waker] in waker?.wake() }
            let c = ImageCache(wake: wakeClosure)
            let pngBytes = Self.encodeDemoPNG(width: 256, height: 128)
            let targetPt = imageTargetPts[targetIdx]
            let swatchUntagged = Self.encodeSwatchPNG(width: 160, height: 48, icc: nil)
            let swatchP3 = Self.encodeSwatchPNG(width: 160, height: 48, icc: Self.displayP3ICCProfile())
            rasterFull = c.load(pngBytes)
            rasterScaled = c.loadScaled(pngBytes, sizePt: targetPt, scale: 2.0)
            iccUntagged = c.load(swatchUntagged)
            iccDisplayP3 = c.load(swatchP3)
            svgDefault = c.load(galleryBadgeSVG)
            svgScaled = c.loadScaled(galleryBadgeSVG, sizePt: 48.0, scale: 2.0)
            svgCapped = c.load(galleryWideSVG)
            png = pngBytes
            cache = c
        }
        if wait {
            let handles: [CachedImage?] = [
                rasterFull, rasterScaled, iccUntagged, iccDisplayP3,
                svgDefault, svgScaled, svgCapped,
            ]
            for img in handles.compactMap({ $0 }) {
                _ = img.wait()
            }
        }
    }

    public func pickTarget(_ idx: Int) {
        let clamped = min(max(idx, 0), imageTargetPts.count - 1)
        targetIdx = clamped
        if let cache, let png {
            rasterScaled = cache.loadScaled(png, sizePt: imageTargetPts[clamped], scale: 2.0)
        }
    }

    /// Encodes a deterministic RGBA test pattern as an uncompressed PNG.
    public static func encodeDemoPNG(width: UInt32, height: UInt32) -> Data {
        var raw: [UInt8] = []
        raw.reserveCapacity((Int(width) * 4 + 1) * Int(height))
        for y in 0..<height {
            raw.append(0)
            for x in 0..<width {
                let cell = ((x / 16) + (y / 16)) % 2 == 0
                let stripe = ((x + y) / 8) % 4 == 0
                let r: UInt8 = x < width / 2 ? 38 : 224
                let g: UInt8 = y < height / 2 ? 132 : 96
                let b: UInt8 = cell ? 232 : 156
                let boost: UInt8 = stripe ? 32 : 0
                raw.append(UInt8(min(255, Int(r) + Int(boost))))
                raw.append(UInt8(min(255, Int(g) + Int(boost))))
                raw.append(b)
                raw.append(255)
            }
        }
        return wrapPNG(width: width, height: height, rawScanlines: raw, icc: nil)
    }

    /// Encodes a 5-band colour swatch PNG with optional embedded `iCCP` profile.
    public static func encodeSwatchPNG(width: UInt32, height: UInt32, icc: Data?) -> Data {
        let swatches: [[UInt8]] = [
            [200, 120, 60, 255],
            [0, 200, 0, 255],
            [30, 200, 220, 255],
            [200, 60, 120, 255],
            [60, 120, 200, 255],
        ]
        var scanline: [UInt8] = []
        scanline.reserveCapacity(Int(width) * 4 + 1)
        scanline.append(0)
        for x in 0..<width {
            let band = min((Int(x) * swatches.count) / max(1, Int(width)), swatches.count - 1)
            scanline.append(contentsOf: swatches[band])
        }
        var raw: [UInt8] = []
        raw.reserveCapacity(scanline.count * Int(height))
        for _ in 0..<height {
            raw.append(contentsOf: scanline)
        }
        return wrapPNG(width: width, height: height, rawScanlines: raw, icc: icc)
    }

    /// Minimal ICC v4.3 Display P3 RGB matrix-shaper profile.
    public static func displayP3ICCProfile() -> Data {
        func be32(_ v: UInt32) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func s15f16(_ v: Double) -> [UInt8] {
            be32(UInt32(bitPattern: Int32((v * 65_536.0).rounded())))
        }
        func xyzTag(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
            var t = [UInt8](repeating: 0, count: 20)
            t.replaceSubrange(0..<4, with: [UInt8]("XYZ ".utf8))
            t.replaceSubrange(8..<12, with: s15f16(x))
            t.replaceSubrange(12..<16, with: s15f16(y))
            t.replaceSubrange(16..<20, with: s15f16(z))
            return t
        }

        var trc = [UInt8](repeating: 0, count: 32)
        trc.replaceSubrange(0..<4, with: [UInt8]("para".utf8))
        trc[8] = 0
        trc[9] = 3
        let params: [Double] = [2.4, 1.0 / 1.055, 0.055 / 1.055, 1.0 / 12.92, 0.04045]
        for (i, v) in params.enumerated() {
            trc.replaceSubrange((12 + i * 4)..<(16 + i * 4), with: s15f16(v))
        }

        let rXYZ = xyzTag(0.515_121, 0.241_196, -0.001_053)
        let gXYZ = xyzTag(0.291_977, 0.692_245, 0.041_885)
        let bXYZ = xyzTag(0.157_104, 0.066_574, 0.784_073)
        let wtpt = xyzTag(0.964_203, 1.0, 0.824_905)

        let dataOff: UInt32 = 128 + 4 + 7 * 12
        let totalSize: UInt32 = dataOff + 4 * 20 + 32
        var icc = [UInt8](repeating: 0, count: Int(totalSize))
        icc.replaceSubrange(0..<4, with: be32(totalSize))
        icc.replaceSubrange(8..<12, with: be32(0x0430_0000))
        icc.replaceSubrange(12..<16, with: [UInt8]("mntr".utf8))
        icc.replaceSubrange(16..<20, with: [UInt8]("RGB ".utf8))
        icc.replaceSubrange(20..<24, with: [UInt8]("XYZ ".utf8))
        icc.replaceSubrange(36..<40, with: [UInt8]("acsp".utf8))
        icc.replaceSubrange(64..<68, with: be32(1))
        icc.replaceSubrange(68..<72, with: s15f16(0.964_203))
        icc.replaceSubrange(72..<76, with: s15f16(1.0))
        icc.replaceSubrange(76..<80, with: s15f16(0.824_905))

        let trcOff = dataOff + 80
        let tags: [(String, UInt32, UInt32)] = [
            ("rXYZ", dataOff, 20),
            ("gXYZ", dataOff + 20, 20),
            ("bXYZ", dataOff + 40, 20),
            ("wtpt", dataOff + 60, 20),
            ("rTRC", trcOff, 32),
            ("gTRC", trcOff, 32),
            ("bTRC", trcOff, 32),
        ]
        icc.replaceSubrange(128..<132, with: be32(UInt32(tags.count)))
        for (i, tag) in tags.enumerated() {
            let p = 132 + i * 12
            icc.replaceSubrange(p..<(p + 4), with: [UInt8](tag.0.utf8))
            icc.replaceSubrange((p + 4)..<(p + 8), with: be32(tag.1))
            icc.replaceSubrange((p + 8)..<(p + 12), with: be32(tag.2))
        }
        let d = Int(dataOff)
        icc.replaceSubrange(d..<(d + 20), with: rXYZ)
        icc.replaceSubrange((d + 20)..<(d + 40), with: gXYZ)
        icc.replaceSubrange((d + 40)..<(d + 60), with: bXYZ)
        icc.replaceSubrange((d + 60)..<(d + 80), with: wtpt)
        icc.replaceSubrange(Int(trcOff)..<(Int(trcOff) + 32), with: trc)
        return Data(icc)
    }

    private static func zlibStored(_ data: [UInt8]) -> [UInt8] {
        var z: [UInt8] = [0x78, 0x01]
        z.reserveCapacity(data.count + 32)
        var offset = 0
        while offset < data.count {
            let chunkLen = min(data.count - offset, 65_535)
            let isFinal = (offset + chunkLen == data.count)
            z.append(isFinal ? 1 : 0)
            let len16 = UInt16(chunkLen)
            let nlen16 = ~len16
            z.append(UInt8(len16 & 0xFF))
            z.append(UInt8((len16 >> 8) & 0xFF))
            z.append(UInt8(nlen16 & 0xFF))
            z.append(UInt8((nlen16 >> 8) & 0xFF))
            z.append(contentsOf: data[offset..<(offset + chunkLen)])
            offset += chunkLen
        }
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for b in data {
            s1 = (s1 + UInt32(b)) % 65_521
            s2 = (s2 + s1) % 65_521
        }
        let adler = (s2 << 16) | s1
        z.append(UInt8((adler >> 24) & 0xFF))
        z.append(UInt8((adler >> 16) & 0xFF))
        z.append(UInt8((adler >> 8) & 0xFF))
        z.append(UInt8(adler & 0xFF))
        return z
    }

    private static func wrapPNG(width: UInt32, height: UInt32, rawScanlines: [UInt8], icc: Data?) -> Data {
        func appendBE32(_ out: inout [UInt8], _ v: UInt32) {
            out.append(UInt8((v >> 24) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8(v & 0xFF))
        }
        func pushChunk(_ out: inout [UInt8], _ kind: [UInt8], _ body: [UInt8]) {
            appendBE32(&out, UInt32(body.count))
            out.append(contentsOf: kind)
            out.append(contentsOf: body)
            var c: UInt32 = 0xFFFF_FFFF
            for b in kind {
                c ^= UInt32(b)
                for _ in 0..<8 {
                    c = (c >> 1) ^ (0xEDB8_8320 & (0 &- (c & 1)))
                }
            }
            for b in body {
                c ^= UInt32(b)
                for _ in 0..<8 {
                    c = (c >> 1) ^ (0xEDB8_8320 & (0 &- (c & 1)))
                }
            }
            appendBE32(&out, ~c)
        }

        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr: [UInt8] = []
        appendBE32(&ihdr, width)
        appendBE32(&ihdr, height)
        ihdr.append(8)
        ihdr.append(6)
        ihdr.append(0)
        ihdr.append(0)
        ihdr.append(0)
        pushChunk(&png, [UInt8]("IHDR".utf8), ihdr)
        if let icc {
            var iccp = [UInt8]("Display P3".utf8)
            iccp.append(0) // null terminator
            iccp.append(0) // deflate compression method
            iccp.append(contentsOf: zlibStored(Array(icc)))
            pushChunk(&png, [UInt8]("iCCP".utf8), iccp)
        }
        pushChunk(&png, [UInt8]("IDAT".utf8), zlibStored(rawScanlines))
        pushChunk(&png, [UInt8]("IEND".utf8), [])
        return Data(png)
    }
}

private func approxMipKiB(_ w: UInt32, _ h: UInt32) -> Double {
    let mip0 = Double(w) * Double(h) * 4.0
    return (mip0 * 4.0 / 3.0) / 1024.0
}

private func galleryImageCard(
    _ k: Kit,
    title: String,
    tag: String,
    image: CachedImage?,
    label: String,
    boxW: Float,
    boxH: Float
) -> El<GalleryState> {
    let c = k.c
    let sizeText: String
    if let s = image?.size {
        sizeText = String(format: "size(): %ux%u px (~%.1f KiB)", s.width, s.height, approxMipKiB(s.width, s.height))
    } else {
        sizeText = "size(): pending"
    }
    let intrinsicText: String
    if let i = image?.intrinsicSize {
        intrinsicText = String(format: "intrinsic_size(): %.0fx%.0f", i.width, i.height)
    } else {
        intrinsicText = "intrinsic_size(): pending"
    }
    var preview: El<GalleryState> = el()
        .w(boxW)
        .h(boxH)
        .rounded(k.radius.sm)
        .clipRounded(k.radius.sm)
        .bg(c.layer02)
        .border(1.0, c.borderWeak)
        .role(.image)
        .label(label)
    if let img = image {
        preview = preview.pixelsFit(img.pixels, .fit)
    }
    return col()
        .grow(1.0)
        .p(12.0)
        .gap(8.0)
        .rounded(k.radius.md)
        .bg(c.surfaceBase)
        .border(1.0, c.borderWeak)
        .child(
            row()
                .justifyBetween()
                .itemsCenter()
                .gap(8.0)
                .child(text(title).font(k.ty.smallMedium).color(c.textStrong))
                .child(Badge(tag).variant(.subtle).build(k))
        )
        .child(preview)
        .child(text(sizeText).font(k.ty.mono).color(c.textBase))
        .child(text(intrinsicText).font(k.ty.mono).color(c.textWeak))
}

public func imagesDecode(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let demo = s.images

    let rasterFullCard = galleryImageCard(
        k, title: "ImageCache::load", tag: "Full source decode",
        image: demo.rasterFull, label: "Full-resolution raster image", boxW: 128.0, boxH: 64.0
    )
    let rasterScaledCard = galleryImageCard(
        k, title: "ImageCache::load_scaled", tag: imageTargetLabels[demo.targetIdx],
        image: demo.rasterScaled, label: "Scaled thumbnail raster image", boxW: 128.0, boxH: 64.0
    )
    let svgRow: El<GalleryState> = row()
        .gap(12.0)
        .child(galleryImageCard(
            k, title: "SVG load (24x12)", tag: "2x default raster",
            image: demo.svgDefault, label: "Default 2x SVG badge", boxW: 96.0, boxH: 48.0
        ))
        .child(galleryImageCard(
            k, title: "SVG load_scaled (48 pt @ 2x)", tag: "Custom raster size",
            image: demo.svgScaled, label: "Scaled SVG badge", boxW: 96.0, boxH: 48.0
        ))
        .child(galleryImageCard(
            k, title: "SVG load (5000x250)", tag: "4096 px capped raster",
            image: demo.svgCapped, label: "Wide capped SVG banner", boxW: 144.0, boxH: 24.0
        ))

    let badgeImg = demo.svgDefault
    let badgeBytes = galleryBadgeSVG

    return col()
        .key("image-decode-story")
        .w(672.0)
        .gap(16.0)
        .child(
            row()
                .justifyBetween()
                .itemsCenter()
                .child(
                    col()
                        .gap(2.0)
                        .child(text("Scaled raster decode & SVG intrinsic size").font(k.ty.uiMedium).color(c.textStrong))
                        .child(
                            text("Compare full decode against load_scaled, and inspect SVG intrinsic_size independent of raster resolution.")
                                .font(k.ty.small)
                                .color(c.textWeak)
                        )
                )
                .child(
                    SegmentedControl<GalleryState>(labels: imageTargetLabels, selected: demo.targetIdx)
                        .onPick { state, i, _ in state.images.pickTarget(i) }
                        .build(k)
                        .key("scaled-target")
                )
        )
        .child(row().gap(12.0).child(rasterFullCard).child(rasterScaledCard))
        .child(
            row()
                .gap(12.0)
                .child(galleryImageCard(
                    k, title: "Untagged PNG swatches", tag: "Raw sRGB bytes",
                    image: demo.iccUntagged, label: "Untagged PNG colour swatches", boxW: 160.0, boxH: 48.0
                ))
                .child(galleryImageCard(
                    k, title: "Display P3 PNG (iCCP)", tag: "Converted to sRGB",
                    image: demo.iccDisplayP3, label: "Display P3 PNG colour swatches converted to sRGB", boxW: 160.0, boxH: 48.0
                ))
        )
        .child(svgRow)
        .child(
            col()
                .p(12.0)
                .gap(6.0)
                .rounded(k.radius.md)
                .bg(c.surfaceBase)
                .border(1.0, c.borderWeak)
                .child(text("Opt-in image context menu (Markdown::image_frame + El::image_menu)").font(k.ty.uiMedium).color(c.textStrong))
                .child(
                    text("Right-click the Markdown image below for Save Image As… (verbatim SVG), Copy Image, and Copy Image Address.")
                        .font(k.ty.small)
                        .color(c.textWeak)
                )
                .child(
                    MarkdownView<GalleryState>("![Demo SVG badge](https://rune.dev/assets/badge.svg)")
                        .imageFrame { element, frame in
                            element.imageMenu(
                                ImageMenu(pixels: badgeImg?.pixels)
                                    .saveBytes(badgeBytes)
                                    .address(frame.src)
                            )
                        }
                        .build(k)
                )
        )
}
