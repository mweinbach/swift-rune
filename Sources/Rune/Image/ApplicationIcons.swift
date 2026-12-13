import Foundation
#if (os(macOS) || os(Windows)) && canImport(CRuneDesktopImages)
import CRuneDesktopImages
#endif

extension ImageCache {
    /// Decode an application's icon on an image worker at twice the point size.
    public func appIcon(_ path: URL, sizePt: Float) -> CachedImage {
        appIconScaled(path, sizePt: sizePt, scale: 2)
    }

    /// Preserve the requested point size and scale in the identity. Icon themes
    /// may choose different artwork for 16pt @2x and 32pt @1x.
    public func appIconScaled(_ path: URL, sizePt: Float, scale: Float) -> CachedImage {
        var bytes = Data("rune-app-icon\0".utf8)
        bytes.append(contentsOf: path.path.utf8)
        bytes.append(0)
        withUnsafeBytes(of: sizePt.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: scale.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        let dimensions = FreedesktopIconTheme.dims(sizePt: sizePt, scale: scale)
        return request(id: .contentHash(bytes), input: .appIcon(
            path, nominalPx: dimensions.nominalPx, scale: dimensions.scaleInt, rasterPx: dimensions.rasterPx
        ))
    }

    /// Synchronous straight-alpha application icon pixels. Prefer the cached
    /// worker APIs above when painting an icon in a view.
    public static func appIconRGBA(_ path: URL, px: UInt32) throws(ImageLoadError)
        -> (width: UInt32, height: UInt32, rgba: [UInt8]) {
        do {
            let icon = try ApplicationIcon.read(path, nominalPx: px, scale: 1, rasterPx: px)
            return (icon.width, icon.height, icon.rgba)
        } catch {
            throw error.error
        }
    }
}

enum ApplicationIcon {
    typealias Raster = (width: UInt32, height: UInt32, intrinsic: (Float, Float)?, rgba: [UInt8])

    static func decode(_ path: URL, nominalPx: UInt32, scale: UInt32, rasterPx: UInt32)
        -> Result<DecodedImage, DecodeFailure> {
        do {
            let raster = try read(path, nominalPx: nominalPx, scale: scale, rasterPx: rasterPx)
            return try .success(ImageCache.buildMipDecoded(
                id: path.path, width: raster.width, height: raster.height, data: Data(raster.rgba),
                intrinsicSize: raster.intrinsic
            ))
        } catch let failure as DecodeFailure {
            return .failure(failure)
        } catch {
            return .failure(DecodeFailure(String(describing: error)))
        }
    }

    static func read(_ path: URL, nominalPx: UInt32, scale: UInt32, rasterPx: UInt32) throws(DecodeFailure) -> Raster {
        guard (1...1024).contains(rasterPx) else { throw DecodeFailure("app icon size must be 1..=1024 pixels") }
        guard path.isFileURL, !path.path.isEmpty, !ImageCache.isUNCOrDevicePath(path.path) else {
            throw DecodeFailure("invalid local application path")
        }
        #if os(Linux)
        var file = path
        if path.pathExtension == "desktop" {
            let home = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            guard let icon = FreedesktopIconTheme.iconFileScaled(
                path, nominalPx: nominalPx, scale: scale, theme: nil,
                dataDirs: FreedesktopIconTheme.dataDirs(), home: home
            ) else { throw .notFound("no icon for \(path.path)") }
            file = icon
        }
        do {
            return try FreedesktopIconTheme.decodeIconFile(file, rasterPx: rasterPx)
        } catch let failure as DecodeFailure {
            throw failure
        } catch {
            throw DecodeFailure("\(file.path): \(error)")
        }
        #elseif (os(macOS) || os(Windows)) && canImport(CRuneDesktopImages)
        let name = Array(path.path.utf16)
        #if os(Windows)
        guard name.count < 260 else { throw DecodeFailure("icon path is longer than MAX_PATH: \(path.path)") }
        #endif
        let buffer = IconBuffer()
        let result = name.withUnsafeBufferPointer { pointer in
            rune_image_app_icon(pointer.baseAddress, pointer.count, rasterPx, { ctx, w, h, pixels, stride, _ in
                guard let ctx, let pixels, w > 0, h > 0, w <= 1024, h <= 1024,
                      stride >= Int(w) * 4, stride <= Int.max / Int(h) else { return 0 }
                var rgba = [UInt8]()
                let rowBytes = Int(w) * 4
                rgba.reserveCapacity(rowBytes * Int(h))
                for y in 0..<Int(h) {
                    rgba.append(contentsOf: UnsafeBufferPointer(start: pixels + y * stride, count: rowBytes))
                }
                Unmanaged<IconBuffer>.fromOpaque(ctx).takeUnretainedValue().image = (w, h, nil, rgba)
                return 1
            }, Unmanaged.passUnretained(buffer).toOpaque())
        }
        if result < 0 { throw .notFound("no icon for \(path.path)") }
        guard result > 0, let image = buffer.image else { throw DecodeFailure("unreadable icon: \(path.path)") }
        return image
        #else
        throw DecodeFailure("application icons are unsupported on this platform")
        #endif
    }

    #if os(macOS) || os(Windows)
    private final class IconBuffer {
        var image: Raster?
    }
    #endif
}
