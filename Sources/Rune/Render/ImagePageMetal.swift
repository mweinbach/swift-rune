#if canImport(Metal)
import Metal
import RuneRef
import RuneStaging

extension MetalRenderer {
    /// Publishes an atlas on this device. An in-flight Metal reader keeps
    /// its own texture when a page needs to be rewritten.
    @discardableResult
    public func uploadImages(_ images: inout ImageAtlas, retainingCPU: Bool = false) throws -> UploadedImages {
        guard !uploader.directImages.binding else { throw ImageUploadError.activeDraw }
        if usesSharedTextures(device), uploader.frameWritePool == nil {
            let pool = Staging(backend: MetalStagingBackend(device: device, queue: commandQueue),
                               direct: { _, _, _ in false })
            uploader.frameWritePool = (commandQueue, pool)
        }
        let previous = uploader.directImages.pages
        defer {
            if !uploader.directImages.changedPages.isEmpty || previous != uploader.directImages.pages {
                let reset = previous.isEmpty || uploader.directImages.current == nil
                invalidateImageTargets(reset ? nil : uploader.directImages.changedPages)
            }
        }
        return try uploader.uploadDirect(device: device, images: &images, retainingCPU: retainingCPU || retainCPUForHandover)
    }

    @discardableResult
    public func uploadImagesRetainingCPU(_ images: inout ImageAtlas) throws -> UploadedImages {
        try uploadImages(&images, retainingCPU: true)
    }

    public func renderOffscreen(_ frame: RenderFrame, images: UploadedImages) throws -> Frame {
        try uploader.directImages.withBinding(images) {
            let bound = uploader.directImages.bindingFrame(frame)
            return try renderEngine.renderOffscreen(bound, commandQueue: commandQueue) { target, commands in
                try encodeUI(frame: bound, into: target, commandBuffer: commands, automaticDamage: true).get()
            }
        }
    }

    @discardableResult
    public func pruneImages(_ images: ImageAtlas) throws -> Bool {
        let previous = uploader.directImages.pages.count
        let changed = try uploader.pruneDirect(device: device, atlas: images)
        if changed || previous != uploader.directImages.pages.count {
            invalidateImageTargets(uploader.directImages.changedPages)
        }
        return changed
    }

    @discardableResult
    public func clearImages() throws -> Bool {
        let hadImages = try pruneImages(ImageAtlas())
        disarmPose()
        renderEngine.resetDrawnFrameBuffersForGiveBack()
        renderEngine.invalidateDamage()
        return hadImages
    }

    public var imageTextureCount: Int { uploader.directImages.textureCount + uploader.imageSpareUsage.count }
    public var imageTextureBytes: UInt64 { uploader.directImages.textureBytes + uploader.imageSpareUsage.bytes }
    public var hasImages: Bool { imageTextureCount > 0 }

    private func invalidateImageTargets(_ pages: Set<Int>?) {
        disarmPose()
        layersPool.invalidateImages(pages)
        if pages == nil || !uploader.directImages.mayRetainTarget { releaseDamageRetained() }
    }
}
#endif
