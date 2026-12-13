import Foundation

/// Android reports physical pixels, while Rune's predictive navigation callbacks use window dp.
public enum AndroidRawBackGesture: Sendable, Equatable {
    case started(touchYPx: Float, swipeEdge: Int32)
    case progressed(progress: Float, touchYPx: Float, swipeEdge: Int32)
    case cancelled
    case committed

    static func fromView(_ operation: String, edge: Int32, data: Data) -> Self? {
        if operation == "back" { return .committed }
        if operation == "backCancelled" { return .cancelled }
        guard operation == "backStarted" || operation == "backProgressed" else { return nil }
        struct Sample: Decodable { let touchY: Float; let progress: Float? }
        guard let sample = try? JSONDecoder().decode(Sample.self, from: data) else { return nil }
        if operation == "backStarted" { return .started(touchYPx: sample.touchY, swipeEdge: edge) }
        guard let progress = sample.progress else { return nil }
        return .progressed(progress: progress, touchYPx: sample.touchY, swipeEdge: edge)
    }
}

public extension AndroidMachine {
    static func translateRawBackGesture(_ raw: AndroidRawBackGesture, scale: Float) -> BackGestureEvent? {
        let scale = scale.isFinite && scale > 0 ? scale : 1
        func y(_ px: Float) -> Float { px.isFinite ? px / scale : 0 }
        switch raw {
        case .started(let px, let edge):
            return BackGestureEvent.started(touchY: y(px), edge: .fromAndroidEdge(edge)).sanitized()
        case .progressed(let progress, let px, let edge):
            return BackGestureEvent.progressed(progress: progress, touchY: y(px),
                                               edge: .fromAndroidEdge(edge)).sanitized()
        case .cancelled: return .cancelled
        case .committed: return .committed
        }
    }
}

/// Wire values are shared by the Java system callbacks and the Kotlin-compatible JNI surface.
enum AndroidNetwork {
    static func status(_ kind: Int32, online: Bool, expensive: Bool, constrained: Bool) -> NetworkStatus {
        let transport: NetworkKind = switch kind {
        case 1: .offline
        case 2: .wifi
        case 3: .cellular
        case 4: .wired
        case 5: .other
        default: .unknown
        }
        return NetworkStatus(online: online, expensive: expensive, constrained: constrained, kind: transport).sanitized()
    }

    static func fromView(kind: Int32, data: Data) -> NetworkStatus? {
        struct Flags: Decodable { let online: Bool; let expensive: Bool; let constrained: Bool }
        guard let flags = try? JSONDecoder().decode(Flags.self, from: data) else { return nil }
        return status(kind, online: flags.online, expensive: flags.expensive, constrained: flags.constrained)
    }
}
