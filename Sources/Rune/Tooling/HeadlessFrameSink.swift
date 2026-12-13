import Foundation
import RuneRef

/// One captured frame, numbered from zero at the start of the selected range.
public struct CapturedFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let scale: Float
    public let index: Int
    public let timeS: Double
    public let rgba: [UInt8]
    public var size: (Int, Int) { (width, height) }

    public init(width: Int, height: Int, scale: Float, index: Int, timeS: Double, rgba: [UInt8]) {
        self.width = width
        self.height = height
        self.scale = scale
        self.index = index
        self.timeS = timeS
        self.rgba = rgba
    }
}

/// Receives straight, top-down sRGB RGBA8 frames in order. Throwing aborts capture.
/// A successful nonempty run calls `finish` once, after the final frame.
public protocol FrameSink: Sendable {
    func frame(_ frame: CapturedFrame) throws
    func finish() throws
}

extension FrameSink {
    public func finish() throws {}
}

public struct FnFrameSink: FrameSink {
    let receive: @Sendable (CapturedFrame) throws -> Void

    public func frame(_ frame: CapturedFrame) throws { try receive(frame) }
}

public func frameSinkFn(_ receive: @escaping @Sendable (CapturedFrame) throws -> Void) -> FnFrameSink {
    FnFrameSink(receive: receive)
}

extension App {
    /// Capture an in-process stream alongside or in place of PNG or video files.
    /// A HeadlessStepper delivers the requested frames synchronously, once
    /// per completed output including an averaged shutter exposure.
    public func frameSink(_ sink: any FrameSink) -> Self {
        var copy = self
        copy.frameSinkHook = sink
        return copy
    }

    public func onCapturedFrame(_ receive: @escaping @Sendable (CapturedFrame) throws -> Void) -> Self {
        frameSink(frameSinkFn(receive))
    }
}

/// Every successful delivery and the final callback run on a single
/// dedicated worker. Aborting a capture drains pending frames without
/// invoking the consumer's finish callback.
final class HeadlessFrameWriter {
    private var sink: (any FrameSink)?
    private var queue: HeadlessWriteQueue?

    init(_ sink: any FrameSink) { self.sink = sink }

    func write(_ frame: Frame, scale: Float, index: Int, timeS: Double) throws {
        guard let sink else { throw ToolingError.invalidArgument("Frame sink is closed") }
        let captured = CapturedFrame(width: frame.width, height: frame.height, scale: scale,
                                     index: index, timeS: timeS, rgba: frame.rgba)
        let worker = queue ?? HeadlessWriteQueue(name: "rune-frame-sink")
        queue = worker
        do {
            try worker.submit { try sink.frame(captured) }
        } catch {
            try? worker.finish()
            queue = nil
            self.sink = nil
            throw error
        }
    }

    func finish() throws {
        defer { queue = nil; sink = nil }
        guard let queue, let sink else { return }
        try queue.submit { try sink.finish() }
        try queue.finish()
    }
}
