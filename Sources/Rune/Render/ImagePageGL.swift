#if canImport(CRuneGL)
import CRuneGL

/// Owns driver calls only for the duration of the current-context operation.
/// No pixel pointer survives its call to GL.
final class ImagePageGL {
    let handle: OpaquePointer
    var changed = false
    private var message = [CChar](repeating: 0, count: 2048)

    init(_ handle: OpaquePointer) { self.handle = handle }

    private func checked(_ code: Int32) throws {
        guard code != 0 else {
            throw PortableGLRenderer.RenderError(String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)),
                                                       as: UTF8.self))
        }
    }

    func resize(_ count: Int) throws {
        let n = message.count
        let ok = rune_gl_atlas_page_count(handle, 4, count, &message, n)
        try checked(ok)
    }

    func discard(_ page: Int) throws {
        let n = message.count
        let ok: Int32
        if page == 0 {
            // Slot zero is also the missing-image fallback binding.
            ok = rune_gl_reset_image_page(handle, 0, 1, 1, 0, &message, n)
        } else {
            ok = rune_gl_upload_atlas_page(handle, 4, page, 1, 1, 1, nil, nil, &message, n)
        }
        changed = true
        try checked(ok)
    }

    func prepare(_ page: Int, _ size: SIMD2<Int>?, _ action: ImagePageUploads.Preparation) throws -> Bool {
        guard let size else { try discard(page); return false }
        if action == .keep { return true }
        let copy: Int32
        if case .grow = action { copy = 1 } else { copy = 0 }
        let n = message.count
        let code = rune_gl_reset_image_page(handle, page, Int32(size.x), Int32(size.y), copy, &message, n)
        changed = true
        try checked(code)
        return code == 2
    }

    func write(_ page: Int, _ rect: SIMD4<Int>, _ bytes: [UInt8]) throws {
        let n = message.count
        let ok = bytes.withUnsafeBufferPointer { pixels in
            rune_gl_upload_image_slot(handle, page, Int32(rect.x), Int32(rect.y), Int32(rect.z), Int32(rect.w),
                                      pixels.baseAddress, pixels.count, &message, n)
        }
        changed = true
        try checked(ok)
    }

    /// A runtime frame owns immutable slot sources. Replaying one on a
    /// different device cannot use the producer's pending patches alone.
    func upload(_ source: SparseImageSnapshot, page: Int, incremental: Bool) throws {
        let update = incremental && !source.pending.isEmpty
        _ = try prepare(page, SIMD2(source.width, source.height), update ? .keep : .replace)
        try source.uploads(incremental: update) { try write(page, $0, $1) }
    }
}

extension PortableGLRenderer {
    @discardableResult
    func uploadImages(_ images: inout ImageAtlas, retainingCPU: Bool = false) throws -> UploadedImages {
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        guard !imageUploads.binding else { throw ImageUploadError.activeDraw }
        if gpuPose.armed != nil || gpuPose.staged != nil { disarmPose() }
        let oldCount = imageUploads.pages.count
        let device = ImagePageGL(handle)
        defer { refreshNativeImageViews(incremental: oldCount != 0 && imageUploads.current != nil) }
        defer {
            publishImagePages(handle, changed: device.changed || !imageUploads.changedPages.isEmpty || oldCount != imageUploads.pages.count ||
                              imageUploads.current == nil, resetting: oldCount == 0 || imageUploads.current == nil)
        }
        return try imageUploads.upload(&images, limit: Int(clamping: adapterLimits.maxTextureDimension2D),
                                       retainingCPU: retainingCPU || retainCPUForHandover, native: nativeImageBindings, resize: device.resize,
                                       prepare: device.prepare, write: device.write)
    }

    @discardableResult
    func pruneImages(_ atlas: ImageAtlas) throws -> Bool {
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        guard !imageUploads.binding else { throw ImageUploadError.activeDraw }
        guard imageUploads.populated else { return false }
        let device = ImagePageGL(handle)
        defer { refreshNativeImageViews() }
        let previousCount = imageUploads.pages.count
        defer {
            publishImagePages(handle, changed: device.changed || previousCount != imageUploads.pages.count)
        }
        return try imageUploads.prune(atlas, native: nativeImageBindings, resize: device.resize, discard: device.discard)
    }
}
#endif
