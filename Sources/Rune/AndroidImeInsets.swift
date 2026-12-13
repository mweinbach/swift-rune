import Foundation

/// Android 11+ moves WindowInsets to their final value before dispatching
/// animation progress. Keep bar and cutout updates independent of this sequence.
public enum AndroidImeAnimationEvent: Equatable, Sendable {
    case prepare
    case cancelPrepare
    case start
    case progress(keyboardPx: Int32, scale: Float)
    case end(settledKeyboardPx: Int32?, scale: Float)
}

public struct AndroidImeInsetAnimation: Equatable, Sendable {
    public private(set) var isPrepared = false
    public private(set) var activeCount: UInt32 = 0
    public private(set) var pendingSettledKeyboard: Float?
    public var isActive: Bool { activeCount != 0 }

    public init() {}

    public mutating func reset() { self = Self() }

    /// A prepared animation can disappear without onStart. Suppress only
    /// one apply-insets event for each pending preparation.
    mutating func windowInsets(keyboard: Float) -> Float? {
        if isActive || isPrepared {
            if !isActive { isPrepared = false }
            pendingSettledKeyboard = keyboard
            return nil
        }
        pendingSettledKeyboard = nil
        return keyboard
    }

    mutating func step(_ event: AndroidImeAnimationEvent) -> Float? {
        switch event {
        case .prepare:
            isPrepared = true
            return nil
        case .cancelPrepare:
            isPrepared = false
            if isActive { return nil }
            defer { pendingSettledKeyboard = nil }
            return pendingSettledKeyboard
        case .start:
            isPrepared = false
            if activeCount < .max { activeCount += 1 }
            return nil
        case .progress(let pixels, let scale):
            isPrepared = false
            return AndroidMachine.pxToDp(pixels, scale: AndroidMachine.sanitizeScale(scale))
        case .end(let pixels, let scale):
            if isActive { activeCount -= 1 }
            let settled = pixels.map { AndroidMachine.pxToDp($0, scale: AndroidMachine.sanitizeScale(scale)) }
            if isActive || isPrepared {
                if let settled { pendingSettledKeyboard = settled }
                return nil
            }
            defer { pendingSettledKeyboard = nil }
            return settled ?? pendingSettledKeyboard
        }
    }
}

/// Java sends density and bottom pixels as one little-endian pair on progress
/// and end. Other phases do not allocate a packet.
final class AndroidImeInsetSession {
    var animation = AndroidImeInsetAnimation()

    func decode(_ operation: String, data: Data) -> AndroidImeAnimationEvent? {
        switch operation {
        case "imeAnimationPrepare": return .prepare
        case "imeAnimationCancelPrepare": return .cancelPrepare
        case "imeAnimationStart": return .start
        case "imeAnimationProgress", "imeAnimationEnd":
            guard data.count == 8 else { return nil }
            return data.withUnsafeBytes { buffer in
                let pixels = Int32(littleEndian: buffer.loadUnaligned(as: Int32.self))
                let scale = Float(bitPattern: UInt32(littleEndian: buffer.loadUnaligned(
                    fromByteOffset: 4, as: UInt32.self)))
                if operation == "imeAnimationProgress" { return .progress(keyboardPx: pixels, scale: scale) }
                return .end(settledKeyboardPx: pixels < 0 ? nil : pixels, scale: scale)
            }
        default: return nil
        }
    }
}
