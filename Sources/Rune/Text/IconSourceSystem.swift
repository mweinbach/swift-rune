extension TextSystem {
    public func registerDynamicIconSVG(
        _ name: String, _ raw: String, limits: SVGLimits = .defaultIcon
    ) throws -> DynamicIconID {
        try dynamicIcons.registerSVG(name, raw, limits: limits)
    }

    public func registerDynamicIcon(_ icon: OwnedIcon) throws -> DynamicIconID {
        try dynamicIcons.registerOwned(icon)
    }

    public func setDynamicIconLimits(_ limits: DynamicIconLimits) {
        dynamicIcons.setLimits(limits)
    }

    public func dynamicIcon(_ id: DynamicIconID) -> OwnedIcon? { dynamicIcons.get(id) }

    @discardableResult public func removeDynamicIcon(_ id: DynamicIconID) -> OwnedIcon? {
        dynamicIcons.remove(id)
    }

    public func retainDynamicIcons(_ keep: (DynamicIconID, OwnedIcon) throws -> Bool) rethrows {
        try dynamicIcons.retain(keep)
    }

    public func clearDynamicIcons() { dynamicIcons.clear() }

    public func evictDynamicIconCaches(_ id: UInt64) {
        glyphAtlas.removeDynamicIcon(id)
        colorIcons.evictDynamic(id)
        animatedIcons.evictDynamic(id)
    }

    public func iconKind(_ source: IconSource) -> SVGIconKind { iconKind(source.icon) }
    public func isColorIcon(_ source: IconSource) -> Bool { isColorIcon(source.icon) }
    public func iconAnimIsFinite(_ source: IconSource) -> Bool { iconAnimIsFinite(source.icon) }

    public func iconAnimClipInfo(_ source: IconSource) -> (duration: Double, isIndefinite: Bool)? {
        iconAnimClipInfo(source.icon)
    }

    public func iconAnimLive(_ source: IconSource, at t: Double, mountTime: Double = 0) -> Bool {
        iconAnimLive(source.icon, at: t, mountTime: mountTime)
    }

    public func iconAnimLive(_ source: IconSource, at t: Double, playback: IconPlaybackInput) -> Bool {
        iconAnimLive(source.icon, at: t, playback: playback)
    }

    public func iconQuad(
        _ source: IconSource, pixelSize: Int, origin: SIMD2<Float> = .zero,
        mirrored: Bool = false, strokeScale: Float = 1
    ) -> PositionedGlyph? {
        iconQuadSized(source.icon, pixelSize: pixelSize, drawnSize: Float(pixelSize),
                      origin: origin, mirrored: mirrored, strokeScale: strokeScale)
    }

    public func iconQuadSized(
        _ source: IconSource, pixelSize: Int, drawnSize: Float, origin: SIMD2<Float> = .zero,
        mirrored: Bool = false, strokeScale: Float = 1
    ) -> PositionedGlyph? {
        iconQuadSized(source.icon, pixelSize: pixelSize, drawnSize: drawnSize,
                      origin: origin, mirrored: mirrored, strokeScale: strokeScale)
    }

    public func colorIcon(
        _ source: IconSource, pixelSize: Int, currentColor: Color = .white,
        oneColor: Color? = nil, mirrored: Bool = false, strokeScale: Float = 1
    ) -> DecodedImage? {
        colorIcon(source.icon, pixelSize: pixelSize, currentColor: currentColor,
                  oneColor: oneColor, mirrored: mirrored, strokeScale: strokeScale)
    }

    public func iconAnimSlotsReady(
        _ source: IconSource, pixelSize: Int, drawnSize: Float? = nil,
        mirrored: Bool = false, strokeScale: Float = 1, rate: AnimRate = .iconDefault, playback: AnimPlayback = .auto,
        scopeID: UInt64 = 0
    ) -> Bool {
        iconAnimSlotsReady(source.icon, pixelSize: pixelSize, drawnSize: drawnSize,
                           mirrored: mirrored, strokeScale: strokeScale, rate: rate, playback: playback, scopeID: scopeID)
    }

    public func animatedIconQuad(
        _ source: IconSource, pixelSize: Int, drawnSize: Float? = nil, origin: SIMD2<Float> = .zero,
        mirrored: Bool = false, strokeScale: Float = 1, rate: AnimRate = .iconDefault, at t: Double,
        mountTime: Double = 0, playback: IconPlaybackInput = .auto, scopeID: UInt64 = 0
    ) -> AnimatedIconQuad? {
        animatedIconQuad(source.icon, pixelSize: pixelSize, drawnSize: drawnSize,
                         origin: origin, mirrored: mirrored, strokeScale: strokeScale, rate: rate, at: t,
                         mountTime: mountTime, playback: playback, scopeID: scopeID)
    }

    public func animatedIconQuadInPlace(
        _ source: IconSource, pixelSize: Int, drawnSize: Float? = nil, origin: SIMD2<Float> = .zero,
        mirrored: Bool = false, strokeScale: Float = 1, rate: AnimRate = .iconDefault, at t: Double,
        mountTime: Double = 0, playback: IconPlaybackInput = .auto, scopeID: UInt64 = 0
    ) -> AnimatedIconQuad? {
        animatedIconQuadInPlace(source.icon, pixelSize: pixelSize, drawnSize: drawnSize,
                                origin: origin, mirrored: mirrored, strokeScale: strokeScale, rate: rate, at: t,
                                mountTime: mountTime, playback: playback, scopeID: scopeID)
    }
}

public func iconCoverage(_ source: IconSource, pixelSize: Int, strokeScale: Float = 1) -> [UInt8] {
    let (icon, _) = IconSwapRegistry.resolvedIcon(for: source.icon)
    let (_, scale) = SVGStrokeScale.quantize(strokeScale)
    return GlyphAtlas.rasterizeIconBitmap(icon, pixelSize: pixelSize, strokeScale: scale)
}

public func iconCoverage(_ icon: SVGIcon, pixelSize: Int, strokeScale: Float = 1) -> [UInt8] {
    iconCoverage(IconSource(icon), pixelSize: pixelSize, strokeScale: strokeScale)
}
