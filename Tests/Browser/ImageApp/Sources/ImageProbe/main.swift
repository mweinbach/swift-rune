import Foundation
import Rune

#if os(WASI)
func logImage(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

// The WASI reactor delivers all three completion callbacks on its single thread.
final class ImageFixtures: @unchecked Sendable {
    var images: [CachedImage] = []
    var wakes = 0

    func completed() {
        wakes += 1
        logImage("image-wake \(wakes)")
        for (index, image) in images.enumerated() where image.isReady {
            switch image.wait(timeout: 0) {
            case .success(let size): logImage("image-ready \(index) \(size.0)x\(size.1)")
            case .failure(let error): logImage("image-failed \(index) \(error)")
            }
        }
    }
}

// A local use, a nested clip and mask, gradient stops and a device-width
// stroke require a synchronous color-icon draw before the first frame.
func colorIconPixels() -> Bool {
    let icon = SVGIcon(viewBox: 16, body: """
        <defs>
          <linearGradient id="g">
            <stop offset="0" stop-color="red"/><stop offset="1" stop-color="#0000ff"/>
          </linearGradient>
          <rect id="tile" width="16" height="12" fill="url(#g)"/>
          <clipPath id="c"><rect width="12" height="12"/></clipPath>
          <mask id="m"><rect y="1" width="16" height="10" fill="white"/></mask>
        </defs>
        <g clip-path="url(#c)"><use href="#tile" mask="url(#m)"/></g>
        <path d="M0 14H16" fill="none" stroke="currentColor" stroke-width="2" vector-effect="non-scaling-stroke"/>
        """)
    let raster = ColorIconRasterizer()
    guard let pixels = raster.rasterize(icon, pixelSize: 32, currentColor: .rgba8(0, 255, 0))?.mips.first?.rgba
    else { return false }
    func rgba(_ x: Int, _ y: Int) -> [UInt8] {
        let start = 4 * (y * 32 + x)
        return Array(pixels[start..<(start + 4)])
    }
    let left = rgba(6, 10)
    let right = rgba(20, 10)
    return left[0] > 180 && left[2] > 20 && left[3] == 255
        && right[0] > 50 && right[2] > 135 && right[3] == 255
        && rgba(26, 10)[3] == 0 && rgba(4, 1)[3] == 0 && rgba(5, 26)[3] == 0
        && rgba(5, 27) == [0, 255, 0, 255] && rgba(5, 28) == [0, 255, 0, 255]
}
logImage("image-color-icon \(colorIconPixels())")

let fixtures = ImageFixtures()
let cache = ImageCache(wake: { fixtures.completed() })
// A solid 8×4 JPEG and a 5×3 GIF with partial frames and three additional plays.
let jpegData = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgEBAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBD/wAARCAAEAAgDAREAAhEBAxEB/8QAFAABAAAAAAAAAAAAAAAAAAAABv/EABQQAQAAAAAAAAAAAAAAAAAAAAD/xAAVAQEBAAAAAAAAAAAAAAAAAAAHCP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AAgPXA//2Q==")!
let jpeg = cache.load(jpegData)
let gif = cache.load(Data(base64Encoded: "R0lGODlhBQADAIEAAAAAAP8AAAAAAAAAACH/C05FVFNDQVBFMi4wAwEDAAAh+QQFBgAAACwAAAAABQADAAAICwABCBQYYKBBgQEBACH5BA0NAAAALAMAAQABAAEAgQAAAP8AAAD/AAAAAAgEAAUEBAAh+QQFFQAAACwDAAEAAgABAIEAAAD/AAAAAP8AAAAIBQABCAgIADs=")!)
let remote = cache.url("/Tests/Browser/ImageApp/remote.webp", sizePt: 5, scale: 1)
fixtures.images = [jpeg, gif, remote]
logImage("image-initial \(jpeg.isReady) \(gif.isReady) \(remote.isReady) shared=\(jpeg === cache.load(jpegData))")
if case .failure(let pending) = gif.wait(timeout: 0) { logImage("image-pending \(pending)") }

Task {
    let pool = ImageDecodePool()
    do {
        let thumbnail = try await pool.decode(data: jpegData, key: "jpeg-thumbnail", maxDimension: 4)
        logImage("image-async-encoded \(thumbnail.width)x\(thumbnail.height)")
        let url = URL(string: "/Tests/Browser/ImageApp/remote.webp")!
        let remoteThumb = try await pool.loadURL(url, maxDimension: 2)
        logImage("image-async-url \(remoteThumb.width)x\(remoteThumb.height)")
        let reused = try await pool.loadURL(url, maxDimension: 2)
        logImage("image-async-cache \(reused.width)x\(reused.height) entries=\(pool.cachedCount) hits=\(pool.hitCount)")

        let animation = try await pool.loadURL(URL(string: "/Tests/Browser/ImageApp/remote.apng")!, maxDimension: 3)
        // The four APNG canvases have also been verified with FFmpeg.
        let red: [UInt8] = [255, 0, 0, 255], green: [UInt8] = [0, 255, 0, 255]
        let purple: [UInt8] = [127, 0, 128, 255], clear: [UInt8] = [0, 0, 0, 0]
        let yellow: [UInt8] = [255, 255, 0, 128]
        let expected = [red + red + red, red + purple + red, red + red + green, yellow + red + clear]
        let rgba = animation.frames.map { Array($0.rgba) }
        let delays = animation.frames.map { Int(($0.durationSeconds * 1000).rounded()) }
        logImage("image-async-apng \(animation.width)x\(animation.height) frames=\(rgba.count) plays=\(animation.loopCount) rgba=\(rgba == expected) timing=\(delays == [80, 120, 170, 250])")
        // Relative lengths refer to the provisional 50×40 viewport.
        // Content bounds then restore a 50×20 image before the resize.
        let svg = Data("""
        <svg width="50%" height="40%"><rect x="50%" width="50%" height="50%" fill="red"/></svg>
        """.utf8)
        let icon = try await pool.decode(data: svg, key: "svg-viewport", maxDimension: 20)
        let pixels = icon.frames.first.map { Array($0.rgba) } ?? []
        let exact = pixels.count == 20 * 8 * 4 && (0..<160).allSatisfy { index in
            let offset = index * 4
            return Array(pixels[offset..<offset + 4]) == (index % 20 < 10 ? clear : red)
        }
        logImage("image-async-svg \(icon.width)x\(icon.height) viewport=\(exact)")

        // One ASTC 4×4 solid-color block inside a checksummed Zstandard frame.
        // Both fetched and in-memory sources must bypass the browser bitmap codec.
        let texture = "q0tUWCAyMLsNChoKngAAAAEAAAAEAAAABAAAAAAAAAAAAAAAAQAAAAEAAAACAAAAaAAAABwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACQAAAAAAAAAB0AAAAAAAAAEAAAAAAAAAAcAAAAAAAAAAIAGACiAQIAAwMAABAAAAAAAAAAAAAAAAAAAAAAAAAAKLUv/SQQgQAA/P3///////8oKIKC0tL//9JdXr8="
        let blocks = try await pool.decode(data: Data(base64Encoded: texture)!, key: "compressed")
        let fetched = try await pool.loadURL(URL(string: "data:image/ktx2;base64," + texture)!)
        let same = blocks.blockLevel(0)?.bytes == fetched.blockLevel(0)?.bytes
        let pixelsOK = blocks.toRGBA()?.rgba.prefix(4) == [40, 130, 210, 255]
        logImage("image-async-ktx2 \(blocks.width)x\(blocks.height) bytes=\(fetched.decodedBytes) blocks=\(blocks.isBlocks && fetched.isBlocks && same) rgba=\(pixelsOK)")
    } catch { logImage("image-async-error \(error)") }
}

let spec = AppSpec<ImageFixtures>(title: "Browser images", size: Vec2(24, 8), state: fixtures) { state, _ in
    let jpegTile: El<ImageFixtures> = el().size(8, 4).absolute(x: 0, y: 0).pixels(state.images[0].pixels)
    let gifTile: El<ImageFixtures> = el().size(5, 3).absolute(x: 8, y: 0).pixels(state.images[1].pixels)
    let urlTile: El<ImageFixtures> = el().size(5, 3).absolute(x: 16, y: 0).pixels(state.images[2].pixels)
    return el().sizeFull().bg(.black).child(jpegTile).child(gifTile).child(urlTile)
}
try RuneApp.run(spec)

#else
print("Build rune-image-probe for WASI and open the image-wasi browser fixture.")
#endif
