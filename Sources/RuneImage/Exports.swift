// Keep type identity across the standalone import and existing Rune clients.
@_exported import Rune

/// Decoded images and imported frames use the same color metadata.
public typealias ColorInfo = Rune.SurfaceColorInfo
public typealias Matrix = Rune.SurfaceMatrix
public typealias Transfer = Rune.SurfaceTransfer

public let SDR_REFERENCE_WHITE_NITS = Rune.SurfaceHDR.sdrReferenceWhiteNits
public let PQ_PEAK_NITS = Rune.SurfaceHDR.pqPeakNits
public let DEFAULT_HDR_PEAK_NITS = Rune.SurfaceHDR.defaultHDRPeakNits

/// Decode a normalized SMPTE ST 2084 signal to a fraction of 10,000 cd/m².
public func pqEOTF(_ signal: Float) -> Float { Rune.SurfaceHDR.pqEOTF(signal) }

/// Encode a fraction of 10,000 cd/m² as a normalized SMPTE ST 2084 signal.
public func pqInvEOTF(_ luminance: Float) -> Float { Rune.SurfaceHDR.pqInvEOTF(luminance) }
