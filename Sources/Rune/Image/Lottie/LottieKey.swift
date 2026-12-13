// rune-image/src/lottie/key.rs
import RuneRef

/// Use Rust's byte layout, including little-endian 64-bit counts on wasm32.
func lottieCacheId(_ kind: String, key: [UInt8] = [], animationId: String?,
                   limits: DotLottieLimits, imageLimits: ImageLimits, bytes: [UInt8] = []) -> LottieId {
    var prefix = Array("rune-lottie-\(kind)\0".utf8)
    func add<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { prefix.append(contentsOf: $0) }
    }
    prefix += key
    if let animationId {
        prefix.append(1)
        add(UInt64(animationId.utf8.count))
        prefix += animationId.utf8
    } else { prefix.append(0) }

    let l = limits.lottie
    for count in [l.maxBytes, l.maxJsonDepth, l.maxJsonValues] {
        add(UInt64(truncatingIfNeeded: count))
    }
    add(l.maxDimension.bitPattern)
    for count in [l.maxLayers, l.maxShapes, l.maxKeyframes, l.maxTotalKeyframes, l.maxVertices,
                  l.maxTotalVertices, l.maxPrecompDepth, l.maxRepeaterCopies, l.maxMarkers,
                  limits.maxArchiveBytes, limits.maxEntries, limits.maxEntryBytes,
                  limits.maxTotalDecompressedBytes, limits.maxCompressionRatio,
                  limits.maxManifestBytes, limits.maxImageAssets, limits.maxImageBytes] {
        add(UInt64(truncatingIfNeeded: count))
    }
    add(imageLimits.maxSide)
    add(imageLimits.maxPixels)
    add(imageLimits.maxAlloc)
    add(imageLimits.maxSourceSide)
    add(imageLimits.maxSourcePixels)
    add(imageLimits.maxSourceAlloc)
    if let size = imageLimits.streamAnimationsOver {
        prefix.append(1)
        add(size)
    } else { prefix.append(0) }
    prefix.append(imageLimits.firstFrameOnly ? 1 : 0)
    prefix.append(imageLimits.mips ? 1 : 0)
    prefix.append(imageLimits.gpuOnly ? 1 : 0)
    return LottieId(bytes: Blake3.hash(chunks: [prefix, bytes]))
}
