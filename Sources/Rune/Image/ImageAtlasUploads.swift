extension ImageAtlas {
    public func pageGpuHandle(_ index: Int, deviceKey: UInt64) -> GpuImageHandle? {
        guard pages.indices.contains(index) else { return nil }
        return pages[index].imageTextureSource?.gpuHandle(deviceKey: deviceKey)
    }

    public func takeStandaloneUpload(_ index: Int) -> StandaloneUpload? {
        guard pages.indices.contains(index) else { return nil }
        return pages[index].imageTextureSource?.takeStandaloneUpload()
    }

    public func takeBlockUpload(_ index: Int) -> BlockUpload? {
        guard pages.indices.contains(index) else { return nil }
        return pages[index].imageTextureSource?.takeBlockUpload()
    }

    public mutating func finishStandaloneUpload(_ index: Int, upload: StandaloneUpload) {
        guard pages.indices.contains(index), let source = pages[index].imageTextureSource,
              source.standaloneMeta != nil else { return }
        pages[index].clearUploadState()
        source.finishStandaloneUpload(upload)
        recordStorage(page: index)
    }

    public mutating func finishBlockUpload(_ index: Int, upload: BlockUpload) {
        guard pages.indices.contains(index), let source = pages[index].imageTextureSource,
              source.blockMeta != nil else { return }
        pages[index].clearUploadState()
        source.finishBlockUpload(upload)
        recordStorage(page: index)
    }

    public mutating func markStandalonePageUploaded(_ index: Int) {
        guard pages.indices.contains(index), let source = pages[index].imageTextureSource,
              source.standaloneMeta != nil else { return }
        pages[index].clearUploadState()
        source.markUploaded()
        recordStorage(page: index)
    }

    public mutating func markBlockPageUploaded(_ index: Int) {
        guard pages.indices.contains(index), let source = pages[index].imageTextureSource,
              source.blockMeta != nil else { return }
        pages[index].clearUploadState()
        source.markUploaded()
        recordStorage(page: index)
    }

    public mutating func requestStandaloneReload(_ index: Int) {
        guard pages.indices.contains(index), pages[index].standaloneMeta != nil else { return }
        requestTextureReload(index)
    }

    public mutating func requestBlockReload(_ index: Int) {
        guard pages.indices.contains(index), pages[index].blockMeta != nil else { return }
        requestTextureReload(index)
    }
}
